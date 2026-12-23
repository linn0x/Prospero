import AppKit
// board <name> [text]: puts the text, or a small picture, on the named pasteboard, never on the user's
// board <name> -: prints the text on it
let board = NSPasteboard(name: .init(CommandLine.arguments[1]))
if CommandLine.arguments.count > 2, CommandLine.arguments[2] == "-" { print(board.string(forType: .string) ?? "", terminator: ""); exit(0) }
board.clearContents()
if CommandLine.arguments.count > 2 { board.setString(CommandLine.arguments[2], forType: .string) } else {
  let image = NSImage(size: NSSize(width: 4, height: 4))
  image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
  board.setData(image.tiffRepresentation!, forType: .tiff)
}
