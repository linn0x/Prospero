import Foundation
import NaClC

/// NaCl's box: X25519, XSalsa20 and Poly1305.
enum NaClBox {
  struct Keys: Codable, Equatable, Sendable { var publicKey, secretKey: Data }
  struct SharedKey: Sendable { fileprivate var bytes: [UInt8] }

  static func keys() -> Keys {
    var open = [UInt8](repeating: 0, count: 32), secret = open
    _ = nacl_keypair(&open, &secret)
    return Keys(publicKey: Data(open), secretKey: Data(secret))
  }
  static func keys(secret: Data) -> Keys {
    var open = [UInt8](repeating: 0, count: 32)
    _ = nacl_public_key(&open, [UInt8](secret))
    return Keys(publicKey: Data(open), secretKey: secret)
  }
  static func shared(with key: Data, secret: Data) -> SharedKey? {
    guard key.count == 32, secret.count == 32 else { return nil }
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = nacl_shared(&bytes, [UInt8](key), [UInt8](secret))
    return SharedKey(bytes: bytes)
  }
  static func seal(_ text: Data, nonce: [UInt8], _ key: SharedKey) -> Data {
    let padded = [UInt8](repeating: 0, count: 32) + text
    var out = [UInt8](repeating: 0, count: padded.count)
    _ = nacl_seal(&out, padded, UInt64(padded.count), nonce, key.bytes)
    return Data(out[16...])
  }
  static func open(_ box: Data, nonce: [UInt8], _ key: SharedKey) -> Data? {
    guard box.count >= 16 else { return nil }
    let padded = [UInt8](repeating: 0, count: 16) + box
    var out = [UInt8](repeating: 0, count: padded.count)
    guard nacl_open(&out, padded, UInt64(padded.count), nonce, key.bytes) == 0 else { return nil }
    return Data(out[32...])
  }
}

/// The encrypted messages between two computers, as in packages/protocol's
/// crypto.ts. The session key comes from keys made for this connection alone;
/// the daemon's lasting key only proves who it is.
struct SecureChannel {
  enum Failure: Error { case format, version, untrusted, damaged }
  private struct Box: Codable { var c: Data }
  private let key: NaClBox.SharedKey
  private let direction: UInt8
  private var sent: UInt64 = 0, received: UInt64 = 0
  // Both hellos use the original envelope. Only the wrapper changes after agreement.
  var binary = false
  var lanes = false
  private(set) var bulkReceived: UInt64 = 0
  private var bulkSent: UInt64 = 0

  init(key: NaClBox.SharedKey, client: Bool) { self.key = key; direction = client ? 1 : 2 }

  private static func nonce(_ direction: UInt8, _ count: UInt64) -> [UInt8] {
    [direction] + (0..<8).map { UInt8(truncatingIfNeeded: count >> (56 - 8 * $0)) } + [UInt8](repeating: 0, count: 15)
  }
  mutating func seal(_ message: Data, bulk: Bool = false) -> Data {
    // One command sequence, two independent reply sequences. Nonce
    // prefixes 1 and 2 keep counting from hello, 3 is server bulk only.
    if lanes && direction == 2 && bulk {
      let box = NaClBox.seal(message, nonce: Self.nonce(3, bulkSent), key)
      bulkSent += 1
      return Data([1]) + box
    }
    let box = NaClBox.seal(message, nonce: Self.nonce(direction, sent), key)
    sent += 1
    if lanes { return Data([0]) + box }
    if binary { return box }
    return Data("{\"c\":\"".utf8) + box.base64EncodedData() + Data("\"}".utf8)
  }
  mutating func open(_ frame: Data) throws -> Data {
    let box: Data
    if lanes {
      guard let tag = frame.first, tag == 0 || (tag == 1 && direction == 1) else { throw Failure.format }
      box = frame.dropFirst()
      if tag == 1 {
        guard let text = NaClBox.open(box, nonce: Self.nonce(3, bulkReceived), key) else { throw Failure.damaged }
        bulkReceived += 1
        return text
      }
    } else if binary { box = frame }
    else if let decoded = try? JSONDecoder().decode(Box.self, from: frame) { box = decoded.c }
    else { throw Failure.format }
    guard let text = NaClBox.open(box, nonce: Self.nonce(3 - direction, received), key) else { throw Failure.damaged }
    received += 1
    return text
  }

  /// The client's side of the greeting.
  struct Greeting {
    static let version = 16, oldest = 5, crypto = 1
    private struct Proof: Decodable { var seph, p: Data; var v, cv: Int? }
    let keys: NaClBox.Keys
    init(keys: NaClBox.Keys = NaClBox.keys()) { self.keys = keys }

    var frame: Data {
      Data(#"{"v":\#(Self.version),"eph":"\#(keys.publicKey.base64EncodedString())","cv":\#(Self.crypto),"minV":\#(Self.oldest),"maxV":\#(Self.version)}"#.utf8)
    }
    /// Checks that the answer comes from the computer that was paired.
    func finish(_ answer: Data, daemon: Data) throws -> SecureChannel {
      guard let proof = try? JSONDecoder().decode(Proof.self, from: answer), proof.seph.count == 32 else { throw Failure.format }
      guard proof.v == Self.version, proof.cv == Self.crypto else { throw Failure.version }
      let expected = Data("PRSP".utf8) + [UInt8(Self.crypto), UInt8(Self.version)] + proof.seph + keys.publicKey
      guard let lasting = NaClBox.shared(with: daemon, secret: keys.secretKey),
        NaClBox.open(proof.p, nonce: [UInt8](repeating: 0, count: 24), lasting) == expected,
        let session = NaClBox.shared(with: proof.seph, secret: keys.secretKey) else { throw Failure.untrusted }
      return SecureChannel(key: session, client: true)
    }
  }
}
