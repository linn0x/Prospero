import CoreGraphics
import Foundation
// typist <pid> <key code>: types steadily until its input closes, then prints how many keys it sent.
let pid = pid_t(CommandLine.arguments[1])!, code = CGKeyCode(CommandLine.arguments[2])!, source = CGEventSource(stateID: .privateState)
nonisolated(unsafe) var stop = false
Thread.detachNewThread { _ = readLine(); stop = true }
var sent = 0
while !stop {
  for down in [true, false] { let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)!; e.flags = []; e.postToPid(pid); usleep(8000) }
  sent += 1
}
print(sent)
