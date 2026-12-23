import Foundation

/// Removes the reports the daemon already answers, so the local terminal does
/// not answer them a second time. Sequences may straddle chunks.
public struct TerminalQueryFilter {
  private var pending: [UInt8] = []
  public init() {}

  public mutating func reset() { pending.removeAll() }

  /// Calls `emit` with the runs to draw. The pointers are valid only during the call.
  public mutating func push(_ data: Data, emit: (UnsafeBufferPointer<UInt8>) -> Void) {
    if pending.isEmpty {
      data.withUnsafeBytes { raw in scan(raw.bindMemory(to: UInt8.self), emit) }
    } else {
      let joined = pending + data
      pending.removeAll()
      joined.withUnsafeBufferPointer { scan($0, emit) }
    }
  }

  private mutating func scan(_ input: UnsafeBufferPointer<UInt8>, _ emit: (UnsafeBufferPointer<UInt8>) -> Void) {
    guard let base = input.baseAddress else { return }
    let count = input.count
    var start = 0, i = 0
    func flush(_ end: Int) {
      if end > start { emit(UnsafeBufferPointer(start: base + start, count: end - start)) }
    }
    while i < count {
      guard let hit = memchr(base + i, 27, count - i) else { break }
      let escape = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
      guard escape + 1 < count else { return hold(input, escape, flush) }
      let kind = input[escape + 1]
      i = escape + 2
      if kind == UInt8(ascii: "[") {
        while i < count, !(0x40...0x7e).contains(input[i]) { i += 1 }
        guard i < count else { return hold(input, escape, flush) }
        i += 1
        guard Self.isQuery(csi: UnsafeBufferPointer(rebasing: input[(escape + 2)..<i])) else { continue }
      } else if kind == UInt8(ascii: "]") {
        // Only OSC 10-12 can be queries. Let everything else stream through,
        // since a title or a file transfer may be long.
        guard let end = Self.colorQueryEnd(input, i) else { continue }
        guard end <= count else { return hold(input, escape, flush) }
        i = end
      } else { continue }
      flush(escape)
      start = i
    }
    flush(count)
  }

  private mutating func hold(_ input: UnsafeBufferPointer<UInt8>, _ from: Int, _ flush: (Int) -> Void) {
    flush(from)
    // No real sequence is this long; stop buffering and let the parser decide.
    if input.count - from > 4096 { flush(input.count) } else { pending = Array(input[from...]) }
  }

  /// `body` is everything after CSI, including the final byte.
  static func isQuery(csi body: UnsafeBufferPointer<UInt8>) -> Bool {
    let final = body[body.count - 1]
    guard "cnqup".utf8.contains(final) else { return false }
    var params = Substring(decoding: body.dropLast(), as: UTF8.self)
    func dropZeros(_ s: Substring) -> Substring { s.drop { $0 == "0" } }
    switch final {
    case UInt8(ascii: "c"):
      if params.first == ">" { params.removeFirst() }
      return dropZeros(params).isEmpty
    case UInt8(ascii: "n"):
      if params.first == "?" { params.removeFirst() }
      return dropZeros(params) == "6"
    case UInt8(ascii: "q"): return params.first == ">" && dropZeros(params.dropFirst()).isEmpty
    case UInt8(ascii: "u"): return params == "?"
    default: return params.first == "?" && params.last == "$" && params.count > 2
      && params.dropFirst().dropLast().allSatisfy(\.isNumber)
    }
  }

  /// Nil: not a color query. Past the end: may still become one.
  private static func colorQueryEnd(_ input: UnsafeBufferPointer<UInt8>, _ from: Int) -> Int? {
    let more = input.count + 1
    var i = from
    while i < input.count, input[i] == UInt8(ascii: "0") { i += 1 }
    guard i < input.count else { return more }
    guard input[i] == UInt8(ascii: "1") else { return nil }
    guard i + 1 < input.count else { return more }
    guard (UInt8(ascii: "0")...UInt8(ascii: "2")).contains(input[i + 1]) else { return nil }
    guard i + 2 < input.count else { return more }
    guard input[i + 2] == UInt8(ascii: ";") else { return nil }
    guard i + 3 < input.count else { return more }
    guard input[i + 3] == UInt8(ascii: "?") else { return nil }
    guard i + 4 < input.count else { return more }
    if input[i + 4] == 7 { return i + 5 }
    guard input[i + 4] == 27 else { return nil }
    guard i + 5 < input.count else { return more }
    return input[i + 5] == 92 ? i + 6 : nil
  }
}
