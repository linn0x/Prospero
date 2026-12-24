import AppKit
// press <pid> <title>: presses a button, tab or menu item through accessibility.
// "-" lists the buttons, "=" the texts on screen, "@text" says how far down the first text with it is,
// "^label" moves the splitter with that label a step; "+text" selects all of it, ":label=text" fills in the field with that label.
let app = AXUIElementCreateApplication(pid_t(CommandLine.arguments[1])!), wanted = CommandLine.arguments[2]
func get(_ e: AXUIElement, _ key: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, key as CFString, &v); return v }
func walk(_ e: AXUIElement, _ depth: Int = 0) -> Bool {
  let role = get(e, kAXRoleAttribute) as? String
  if role == "AXWebArea" { return false }
  if role == kAXButtonRole || role == kAXCheckBoxRole || role == kAXRadioButtonRole || role == kAXPopUpButtonRole || role == kAXMenuButtonRole {
    let title = (get(e, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? get(e, kAXDescriptionAttribute) as? String ?? ""
    if wanted == "-" { print(title) }
    if title == wanted {
      let enabled = get(e, kAXEnabledAttribute) as? Bool ?? true, result = AXUIElementPerformAction(e, kAXPressAction as CFString)
      if result != .success { FileHandle.standardError.write(Data("press \(title): error \(result.rawValue), enabled \(enabled)\n".utf8)) }
      return result == .success
    }
  }
  if wanted.hasPrefix("!"), role == kAXButtonRole || role == kAXStaticTextRole || role == kAXCellRole {
    let pick = wanted.dropFirst().split(separator: "|").map(String.init)
    let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute].compactMap { get(e, $0) as? String }
    if label.contains(where: { $0.hasPrefix(pick[0]) }) {
      var names: CFArray?; AXUIElementCopyActionNames(e, &names)
      for name in names as? [String] ?? [] where name.contains("Name:" + pick[1]) { return AXUIElementPerformAction(e, name as CFString) == .success }
    }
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
  if wanted.hasPrefix(":"), [kAXTextFieldRole, kAXTextAreaRole, kAXSliderRole].contains(role ?? ""), let cut = wanted.firstIndex(of: "="),
    [kAXDescriptionAttribute, kAXTitleAttribute].contains(where: { get(e, $0) as? String == String(wanted[wanted.index(after: wanted.startIndex)..<cut]) }) {
    let text = String(wanted[wanted.index(after: cut)...])
    let result = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, role == kAXSliderRole ? Double(text)! as CFNumber : text as CFString)
    if result != .success { FileHandle.standardError.write(Data("fill: error \(result.rawValue)\n".utf8)) }
    return result == .success
  }
  // "~label" focuses a text with that label; "!row|action" runs another action of the row whose label starts so.
  if wanted.hasPrefix("~"), role == kAXTextAreaRole || role == kAXTextFieldRole, [kAXDescriptionAttribute, kAXTitleAttribute].contains(where: { get(e, $0) as? String == String(wanted.dropFirst()) }) { return AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success }
  // "^label" moves a splitter or slider one step on, "^-label" one back.
  if wanted.hasPrefix("^"), role == kAXSplitterRole || role == kAXSliderRole, [kAXDescriptionAttribute, kAXTitleAttribute].contains(where: { get(e, $0) as? String == wanted.dropFirst().trimmingCharacters(in: ["-"]) }) {
    return AXUIElementPerformAction(e, (wanted.hasPrefix("^-") ? kAXDecrementAction : kAXIncrementAction) as CFString) == .success
  }
  if role == kAXStaticTextRole || role == kAXSliderRole, wanted == "=" { print(get(e, kAXValueAttribute) as? String ?? "") }
  // "%item" is an item of an open menu and nothing else.
  if role == kAXMenuItemRole, get(e, kAXEnabledAttribute) as? Bool != false, let title = get(e, kAXTitleAttribute) as? String, title == wanted || "%" + title == wanted { return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success }
  return depth < 40 && (get(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).contains { walk($0, depth + 1) }
}
exit(walk(app) || ["-", "="].contains(wanted) ? 0 : 1)
