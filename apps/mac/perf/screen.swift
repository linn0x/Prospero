import ApplicationServices
// screen <pid>: text of the element that has the keyboard, as VoiceOver reads it
let app = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!)
var focused: CFTypeRef?, value: CFTypeRef?
let found = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
guard found == .success, let focused else { print("no focus \(found.rawValue)"); exit(1) }
AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXValueAttribute as CFString, &value)
print(value as? String ?? "no text")
