import AppKit
// press <pid> <title>: presses a button or menu item through accessibility.
// "-" lists the buttons, "=" the texts on screen, "@text" says how far down the first text with it is,
// "+text" selects all of it.
let app = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!), wanted = CommandLine.arguments[2]
func get(_ e: AXUIElement, _ key: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, key as CFString, &v); return v }
func walk(_ e: AXUIElement, _ depth: Int = 0) -> Bool {
  let role = get(e, kAXRoleAttribute) as? String
  if role == "AXWebArea" { return false }
  if role == kAXButtonRole || role == kAXCheckBoxRole {
    let title = (get(e, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? get(e, kAXDescriptionAttribute) as? String ?? ""
    if wanted == "-" { print(title) }
    if title == wanted { return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success }
  }
  if role == kAXTextAreaRole || role == kAXTextFieldRole, wanted == "=" { print(get(e, kAXValueAttribute) as? String ?? "") }
  if wanted.hasPrefix("@"), role == kAXTextAreaRole || role == kAXStaticTextRole, (get(e, kAXValueAttribute) as? String ?? "").contains(wanted.dropFirst()), let v = get(e, kAXPositionAttribute) {
    var point = CGPoint.zero; AXValueGetValue(v as! AXValue, .cgPoint, &point); print(point.y); return true
  }
  if wanted.hasPrefix("+"), role == kAXTextAreaRole, let text = get(e, kAXValueAttribute) as? String, text.contains(wanted.dropFirst()) {
    var all = CFRange(location: 0, length: (text as NSString).length)
    AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    return AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &all)!) == .success
  }
  if role == kAXStaticTextRole, wanted == "=" { print(get(e, kAXValueAttribute) as? String ?? "") }
  if role == kAXMenuItemRole, get(e, kAXTitleAttribute) as? String == wanted { return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success }
  return depth < 24 && (get(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).contains { walk($0, depth + 1) }
}
exit(walk(app) || ["-", "="].contains(wanted) ? 0 : 1)
