import AppKit
// board <name>: puts a small picture on the named pasteboard, never on the user's
let board = NSPasteboard(name: .init(CommandLine.arguments[1])), image = NSImage(size: NSSize(width: 4, height: 4))
image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
board.clearContents(); board.setData(image.tiffRepresentation!, forType: .tiff)
