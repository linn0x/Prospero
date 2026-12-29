import Foundation
import Testing
@testable import ProsperoKit

private func filtered(_ chunks: [Data]) -> String {
  var filter = TerminalQueryFilter()
  var out = Data()
  for chunk in chunks { filter.push(chunk) { out.append(contentsOf: $0) } }
  return String(decoding: out, as: UTF8.self)
}

@Test func removesDaemonReportsAtEveryBoundary() {
  let source = Data(
    "中文\u{1b}[31mred\u{1b}[0m\u{1b}[c\u{1b}[0c\u{1b}[>c\u{1b}[>0c\u{1b}[6n\u{1b}[?6n\u{1b}[>q\u{1b}[?u\u{1b}[?2026$p\u{1b}[?2027$p\u{1b}]10;?\u{7}\u{1b}]11;?\u{1b}\\\u{1b}]12;?\u{7}\u{1b}]0;title\u{7}end".utf8)
  let expected = "中文\u{1b}[31mred\u{1b}[0m\u{1b}]0;title\u{7}end"
  for split in 0...source.count {
    #expect(filtered([source.prefix(split), source.dropFirst(split)]) == expected)
  }
  #expect(filtered(source.map { Data([$0]) }) == expected)
}

@Test func keepsSequencesThatOnlyResembleQueries() {
  for text in ["\u{1b}[1;2n", "\u{1b}[>1u", "\u{1b}[?1$q", "\u{1b}[2 q", "\u{1b}]11;#ffffff\u{7}", "\u{1b}]112\u{7}", "\u{1b}[!p", "\u{1b}[16n"] {
    #expect(filtered([Data(text.utf8)]) == text)
    #expect(filtered(text.utf8.map { Data([$0]) }) == text)
  }
}

@Test func doesNotHoldAnUnterminatedSequenceForever() {
  let long = Data(("\u{1b}[" + String(repeating: "1;", count: 4000)).utf8)
  #expect(filtered([long]).utf8.count == long.count)
}

@Test func framesRoundTripAndRejectMalformedInput() throws {
  let frame = TerminalFrame(.output, 1 << 40, Data("hi".utf8))
  let decoded = try TerminalFrame(server: frame.encoded())
  #expect(decoded.sequence == 1 << 40 && decoded.payload.elementsEqual("hi".utf8))
  // A slice does not start at index zero.
  #expect(try TerminalFrame(server: (Data([9]) + frame.encoded()).dropFirst()).sequence == 1 << 40)
  #expect(throws: TerminalFrame.Invalid.self) { try TerminalFrame(server: Data([1, 3])) }
  #expect(throws: TerminalFrame.Invalid.self) { try TerminalFrame(server: frame.encoded() + [0]) }
  #expect(throws: TerminalFrame.Invalid.self) { try TerminalFrame(server: TerminalFrame(.input, 1, Data([65])).encoded()) }
  #expect(throws: TerminalFrame.Invalid.self) { try TerminalFrame(server: TerminalFrame(.resize, 1, Data([0])).encoded()) }
  #expect([UInt8](TerminalFrame.resizeRequest(7, TerminalSize(cols: 300, rows: 40)).encoded().suffix(4)) == [1, 44, 0, 40])
}

@Test func phoneKeysFollowTerminalModes() {
  func key(_ text: String, ctrl: Bool = false, opt: Bool = false, app: Bool = false, kitty: Int = 0) -> String {
    TerminalKey.encode(text, control: ctrl, option: opt, application: app, kitty: kitty)
  }
  let esc = "\u{1b}"
  for letter in "ABCDHF" {
    let plain = esc + "[\(letter)"
    #expect(key(plain, app: true) == esc + "O\(letter)")
    #expect(key(plain, ctrl: true, opt: true, app: true) == esc + "[1;7\(letter)")
    #expect(key(plain, app: true, kitty: 1) == plain)
  }
  let functions = ["OP", "OQ", "OR", "OS", "[15~", "[17~", "[18~", "[19~", "[20~", "[21~", "[23~", "[24~"]
  #expect((1...12).map(TerminalKey.function) == functions.map { esc + $0 })
  #expect(key(TerminalKey.function(3), ctrl: true) == esc + "[13;5~")
  #expect(key(TerminalKey.function(10), opt: true) == esc + "[21;3~")
  #expect(key(esc, kitty: 1) == esc + "[27u")
  #expect(key("\t", ctrl: true) == esc + "[27;5;9~")
  #expect(key("\r", ctrl: true, kitty: 1) == esc + "[13;5u")
  #expect(key("\u{7f}", ctrl: true) == "\u{8}")
  #expect(key("C", ctrl: true) == "\u{3}")
  #expect(key("C", ctrl: true, kitty: 1) == esc + "[99;5u")
  #expect(key("中文👩‍💻", ctrl: true) == "中文👩‍💻")
}

@Test func replayDoesNotAskTheViewerForReports() {
  let keep = "中文\u{1b}]0;title\u{7}\u{1b}]7;file:///work\u{1b}\\\u{1b}[2 q\u{1b}[?1h\u{1b}[>1u\u{1b}[31mred\u{1b}[0m"
  let queries = "\u{5}\u{7}\u{1b}Z\u{1b}[5n\u{1b}[6n\u{1b}[14t\u{1b}[?u\u{1b}[>q\u{1b}[?1$p\u{1b}P$qm\u{1b}\\\u{1b}]4;1;?\u{7}\u{1b}]52;c;?\u{7}\u{1b}_Gi=1\u{1b}\\"
  let source = Data((keep + queries + "done").utf8)
  for split in 0...source.count {
    var filter = TerminalQueryFilter(), out = Data()
    for part in [source.prefix(split), source.dropFirst(split)] {
      filter.push(part, replay: true) { out.append(contentsOf: $0) }
    }
    #expect(String(decoding: out, as: UTF8.self) == keep + "done")
  }
}

@Test func snapshotCancelsOldEscapeAndCompletesAsOneFeed() {
  var filter = TerminalQueryFilter(), frames: [String] = []
  func record(_ bytes: UnsafeBufferPointer<UInt8>) { frames.append(String(decoding: bytes, as: UTF8.self)) }
  filter.push(Data("\u{1b}[".utf8), emit: record)
  filter.snapshot(Data("before\u{1b}[6nafter\u{1b}[1".utf8), emit: record)
  #expect(frames == ["\u{18}\u{1b}cbeforeafter"])
  // Only the query that started in history is suppressed.
  filter.push(Data("4t\u{1b}[14tlive".utf8), emit: record)
  #expect(frames.last == "\u{1b}[14tlive")
}
