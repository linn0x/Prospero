import Foundation

/// Binary terminal stream v1. See docs/terminal-stream-v1.md.
public struct TerminalFrame: Equatable, Sendable {
  public enum Kind: UInt8, Sendable {
    case hello = 1, snapshot, output, resize, state, error, exit, ready
    case input = 16, applied, resizeRequest, acquire, result, release
    case attach = 32

    var isServer: Bool { rawValue <= Kind.ready.rawValue || self == .result }
  }

  public struct Invalid: Error, Equatable { public let reason: String }

  public static let headerBytes = 16
  public static let maxPayload = 1024 * 1024
  public static let maxInput = 8192

  public var kind: Kind
  public var sequence: UInt64
  public var payload: Data

  public init(_ kind: Kind, _ sequence: UInt64 = 0, _ payload: Data = Data()) {
    self.kind = kind
    self.sequence = sequence
    self.payload = payload
  }

  public func encoded() -> Data {
    var out = Data(capacity: Self.headerBytes + payload.count)
    out.append(contentsOf: [1, kind.rawValue, 0, 0])
    withUnsafeBytes(of: sequence.bigEndian) { out.append(contentsOf: $0) }
    withUnsafeBytes(of: UInt32(payload.count).bigEndian) { out.append(contentsOf: $0) }
    out.append(payload)
    return out
  }

  /// Decodes a server frame. The payload shares storage with `data`.
  public init(server data: Data) throws {
    guard data.count >= Self.headerBytes else { throw Invalid(reason: "truncated") }
    let (version, rawKind, reserved, sequence, length) = data.withUnsafeBytes { raw in
      (raw[0], raw[1], raw.loadUnaligned(fromByteOffset: 2, as: UInt16.self),
       UInt64(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt64.self)),
       Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))))
    }
    guard version == 1, reserved == 0 else { throw Invalid(reason: "version") }
    guard let kind = Kind(rawValue: rawKind), kind.isServer else { throw Invalid(reason: "kind") }
    guard length <= Self.maxPayload, data.count == Self.headerBytes + length else { throw Invalid(reason: "length") }
    if kind == .resize, length != 4 { throw Invalid(reason: "resize") }
    if kind == .ready, length != 0 { throw Invalid(reason: "ready") }
    self.init(kind, sequence, data.dropFirst(Self.headerBytes))
  }

  public static func resizeRequest(_ operation: UInt64, _ size: TerminalSize) -> TerminalFrame {
    TerminalFrame(.resizeRequest, operation, Data([
      UInt8(size.cols >> 8), UInt8(size.cols & 255), UInt8(size.rows >> 8), UInt8(size.rows & 255),
    ]))
  }
}

public struct TerminalSize: Equatable, Sendable {
  public var cols: UInt16
  public var rows: UInt16
  public init(cols: UInt16, rows: UInt16) { self.cols = cols; self.rows = rows }

  init?(_ data: Data) {
    guard data.count == 4 else { return nil }
    let b = [UInt8](data)
    self.init(cols: UInt16(b[0]) << 8 | UInt16(b[1]), rows: UInt16(b[2]) << 8 | UInt16(b[3]))
  }

  /// The daemon accepts only this range.
  public var isAcceptable: Bool { (20...500).contains(cols) && (5...300).contains(rows) }
}
