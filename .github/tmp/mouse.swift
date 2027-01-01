
import AppKit
let a = CommandLine.arguments
func post(_ t: CGEventType, _ p: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
if a[1] == "win" {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
  for w in list where (w[kCGWindowOwnerName as String] as? String) == "Perspace" {
    let b = w[kCGWindowBounds as String] as! [String: Double]
    if b["Height"]! > 200 { print(Int(b["X"]!), Int(b["Y"]!), Int(b["Width"]!), Int(b["Height"]!)); break }
  }
} else {
  let p = a[2...].map { CGFloat(Double($0)!) }
  let s = CGPoint(x: p[0], y: p[1])
  if a[1] == "rclick" {
    for t in [CGEventType.mouseMoved, .rightMouseDown, .rightMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: s, mouseButton: .right)?.post(tap: .cghidEventTap); usleep(150_000) }
    exit(0)
  }
  post(.mouseMoved, s); usleep(200_000); if a[1] == "move" { exit(0) }; post(.leftMouseDown, s); usleep(150_000)
  if a[1] == "drag" {
    let e = CGPoint(x: p[2], y: p[3])
    for i in 1...40 { let t = CGFloat(i)/40; post(.leftMouseDragged, CGPoint(x: s.x+(e.x-s.x)*t, y: s.y+(e.y-s.y)*t)); usleep(30_000) }
    for i in 0..<Int(p.count > 4 ? p[4]*10 : 10) { post(.leftMouseDragged, CGPoint(x: e.x+CGFloat(i%2), y: e.y)); usleep(100_000) }
    post(.leftMouseUp, e)
  } else { post(.leftMouseUp, s) }
}
