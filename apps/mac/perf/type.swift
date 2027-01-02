import CoreGraphics
import Foundation
// type <pid> <text> [-]: types the text into a program that need not be in front, then Return; with "-", no Return.
let pid = pid_t(CommandLine.arguments[1])!, source = CGEventSource(stateID: .privateState)
func press(_ code: CGKeyCode, _ text: String?) {
  for down in [true, false] {
    let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!
    if let text { let units = Array(text.utf16); e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
    e.flags = []
    e.postToPid(pid)
    usleep(4000)
  }
}
for letter in CommandLine.arguments[2] { press(0, String(letter)) }
if CommandLine.arguments.count < 4 { press(36, nil) }
