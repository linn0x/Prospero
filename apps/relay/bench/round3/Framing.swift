// Compile alongside the shipping RemoteCrypto.swift. Never print keys or frames.
import Foundation

@main struct Framing {
  static func main() throws {
    let a = NaClBox.keys()
    for (size, count) in [(83, 10_000), (65_536, 160), (638_905, 16)] {
      let input = Data(repeating: 65, count: size)
      for round in 0..<4 {
        for binary in [round.isMultiple(of: 2), !round.isMultiple(of: 2)] {
          // New key for every channel pair, including the warmup.
          let ephemeral = NaClBox.keys()
          let key = NaClBox.shared(with: a.publicKey, secret: ephemeral.secretKey)!
          var sender = SecureChannel(key: key, client: true)
          var receiver = SecureChannel(key: key, client: false)
          sender.binary = binary
          receiver.binary = binary
          let warm = try receiver.open(sender.seal(input))
          precondition(warm == input)
          let start = DispatchTime.now().uptimeNanoseconds
          var bytes = 0
          for _ in 0..<count {
            let frame = sender.seal(input)
            let opened = try receiver.open(frame)
            precondition(opened == input)
            bytes += frame.count
          }
          let us = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e3 / Double(count)
          print("bytes=\(size) binary=\(binary) n=\(count) wire=\(bytes/count) roundtripUs=\(us)")
        }
      }
    }
  }
}
