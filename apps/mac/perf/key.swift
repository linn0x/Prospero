import CoreGraphics
import Foundation
let a = CommandLine.arguments; let pid = pid_t(a[1])!; let code = CGKeyCode(a[2])!; var f = CGEventFlags()
for c in a[3] { if c=="c" {f.insert(.maskCommand)}; if c=="s" {f.insert(.maskShift)}; if c=="t" {f.insert(.maskControl)}; if c=="o" {f.insert(.maskAlternate)} }
let src = CGEventSource(stateID: .privateState)
for d in [true,false] { let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: d)!; e.flags = f; e.postToPid(pid); usleep(20000) }
