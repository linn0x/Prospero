import CoreGraphics
import Foundation
let a = CommandLine.arguments; let pid = pid_t(a[1])!; let code = CGKeyCode(a[2])!; var f = CGEventFlags(); let n = Int(a[4])!
for c in a[3] { if c=="c" {f.insert(.maskCommand)}; if c=="s" {f.insert(.maskShift)}; if c=="o" {f.insert(.maskAlternate)} }
let src = CGEventSource(stateID: .privateState)
func post(_ d: Bool, _ r: Bool) { let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: d)!; e.flags = f; if r { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }; e.postToPid(pid) }
post(true,false); usleep(250000); for _ in 0..<n { post(true,true); usleep(40000) }; post(false,false); usleep(50000)
