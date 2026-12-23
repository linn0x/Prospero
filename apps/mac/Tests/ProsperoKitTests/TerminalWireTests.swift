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
