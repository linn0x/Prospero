import AppKit
// pointer <pid> windows: number x y w h of each normal window, front first
// pointer <pid> move|click|right x y: in points from the front window's top left; sent to the app only
let a = CommandLine.arguments, pid = pid_t(a[1])!
let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as! [[String: Any]]).filter { $0["kCGWindowOwnerPID"] as? pid_t == pid && $0["kCGWindowLayer"] as? Int == 0 }
func box(_ w: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: w["kCGWindowBounds"] as! CFDictionary)! }
let main = windows.max { box($0).width * box($0).height < box($1).width * box($1).height }
if a[2] == "windows" {
  for w in (main.map { m in [m] + windows.filter { $0["kCGWindowNumber"] as! Int != m["kCGWindowNumber"] as! Int } } ?? []) { let b = box(w); print(w["kCGWindowNumber"]!, Int(b.minX), Int(b.minY), Int(b.width), Int(b.height)) }
} else if let main {
  let b = box(main), point = CGPoint(x: b.minX + Double(a[3])!, y: b.minY + Double(a[4])!)
  func send(_ type: CGEventType, _ button: CGMouseButton = .left) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)!.postToPid(pid); usleep(30000) }
  send(.mouseMoved)
  if a[2] == "click" { send(.leftMouseDown); send(.leftMouseUp) }
  if a[2] == "right" { send(.rightMouseDown, .right); send(.rightMouseUp, .right) }
}
