import Foundation

/// Removes the reports the daemon already answers, so the local terminal does
/// not answer them a second time. Sequences may straddle chunks.
public struct TerminalQueryFilter {
  private var pending: [UInt8] = []
  private var replaying = false
  public init() {}

  public mutating func reset() { pending.removeAll(); replaying = false }

  /// Replace the screen in one feed, cancelling an incomplete escape from the
  /// previous connection before RIS. Never display a blank intermediate frame.
  public mutating func snapshot(_ data: Data, emit: (UnsafeBufferPointer<UInt8>) -> Void) {
    reset()
    var bytes: [UInt8] = [0x18, 27, 99]
    bytes.reserveCapacity(data.count + 3)
    push(data, replay: true) { bytes.append(contentsOf: $0) }
    bytes.withUnsafeBufferPointer(emit)
  }

  /// Calls `emit` with the runs to draw. The pointers are valid only during the call.
  public mutating func push(_ data: Data, replay: Bool = false, emit: (UnsafeBufferPointer<UInt8>) -> Void) {
    // A query can begin in history and end in the first live frame.
    let wasReplay = replaying
    replaying = replay
    if pending.isEmpty {
      data.withUnsafeBytes { raw in scan(raw.bindMemory(to: UInt8.self), replay: replay, emit) }
    } else {
      let joined = pending + data
      pending.removeAll()
      joined.withUnsafeBufferPointer { scan($0, replay: replay, firstReplay: wasReplay, emit) }
    }
  }

  private mutating func scan(_ input: UnsafeBufferPointer<UInt8>, replay all: Bool, firstReplay: Bool = false, _ emit: (UnsafeBufferPointer<UInt8>) -> Void) {
    guard let base = input.baseAddress else { return }
    let count = input.count
    var start = 0, i = 0
    func flush(_ end: Int) {
      if end > start { emit(UnsafeBufferPointer(start: base + start, count: end - start)) }
    }
    while i < count {
      let replay = all || (firstReplay && i == 0)
      // Only live programs may ring the bell, access a clipboard or ask
      // the viewer for reports. The daemon may fall back to historical bytes
      // for programs whose terminal state cannot be checkpointed.
      if replay {
        while i < count, input[i] != 27 {
          if input[i] == 7 || input[i] == 5 { flush(i); start = i + 1 }
          i += 1
        }
      }
      guard i < count, let hit = memchr(base + i, 27, count - i) else { break }
      let escape = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
      guard escape + 1 < count else { return hold(input, escape, flush, replay: replay) }
      let kind = input[escape + 1]
      i = escape + 2
      if kind == 27 { flush(escape); i -= 1; start = i; continue }
      if replay, [0x5d, 0x50, 0x5f, 0x58, 0x5e].contains(kind) {
        let osc = kind == 0x5d
        while i < count, input[i] != 27, !(osc && input[i] == 7) { i += 1 }
        guard i < count else { return hold(input, escape, flush, replay: true) }
        if input[i] == 27 {
          guard i + 1 < count else { return hold(input, escape, flush, replay: true) }
          if input[i + 1] != 92 { flush(escape); start = i; continue }
          i += 2
        } else { i += 1 }
        // Keep title, cwd, links and prompt markers, never OSC queries,
        // notifications, device control strings or graphics handshakes.
        if osc {
          let code = input[(escape + 2)..<i].prefix { $0 >= 48 && $0 <= 57 }
          switch String(decoding: code, as: UTF8.self) {
          case "0", "1", "2", "7", "8", "22", "110", "111", "112", "133", "633": continue
          case "4", "10", "11", "12":
            if !input[(escape + 2)..<i].contains(UInt8(ascii: "?")) { continue }
          default: break
          }
        }
      } else if replay, kind == 0x5a {
        // DECID
      } else if kind == UInt8(ascii: "[") {
        while i < count, input[i] != 27, !(0x40...0x7e).contains(input[i]) { i += 1 }
        if i < count, input[i] == 27 { flush(escape); start = i; continue }
        guard i < count else { return hold(input, escape, flush, replay: replay) }
        i += 1
        let body = UnsafeBufferPointer(rebasing: input[(escape + 2)..<i])
        if replay {
          // Status, attributes, window reports, DECRQM and the keyboard
          // protocol may have reply forms the daemon does not handle.
          switch body[body.count - 1] {
          case UInt8(ascii: "q"): if body.dropLast().last == UInt8(ascii: " ") { continue } // cursor style
          case UInt8(ascii: "p"): if body.dropLast().last != UInt8(ascii: "$") { continue }
          case UInt8(ascii: "u"), UInt8(ascii: "m"): if body.first != UInt8(ascii: "?") { continue }
          case let final where "cntxyi".utf8.contains(final): break
          default: continue
          }
        } else if !Self.isQuery(csi: body) { continue }
      } else if kind == UInt8(ascii: "]") {
        // Only OSC 10-12 can be queries. Let everything else stream through,
        // since a title or a file transfer may be long.
        guard let end = Self.colorQueryEnd(input, i) else { continue }
        guard end <= count else { return hold(input, escape, flush, replay: replay) }
        i = end
      } else { continue }
      flush(escape)
      start = i
    }
    flush(count)
  }

  private mutating func hold(_ input: UnsafeBufferPointer<UInt8>, _ from: Int, _ flush: (Int) -> Void, replay: Bool) {
    flush(from)
    // No real sequence is this long; stop buffering and let the parser decide.
    if input.count - from > (replay ? 65536 : 4096) {
      if !replay { flush(input.count) }
    } else {
      replaying = replay
      pending = Array(input[from...])
    }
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
