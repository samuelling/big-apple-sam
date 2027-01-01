// A pair of hands for the tests: finds things on the screen by what they say, and presses them.
//   ax trusted | windows | tree <bundle id> [depth] | press <bundle id> <text> [role] | where <bundle id> <text> [role]
//   ax click <x> <y> | scroll <x> <y> <lines> | key <code>
import AppKit
import ApplicationServices

func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil
}
func str(_ e: AXUIElement, _ n: String) -> String {
    guard let v = attr(e, n) else { return "" }
    return v as? String ?? (v as? NSNumber)?.stringValue ?? ""
}
func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
func says(_ e: AXUIElement) -> String {
    [str(e, kAXTitleAttribute), str(e, kAXDescriptionAttribute), str(e, kAXValueAttribute), str(e, "AXIdentifier"), str(e, kAXHelpAttribute)].filter { !$0.isEmpty }.joined(separator: " | ")
}
func app(_ id: String) -> AXUIElement? {
    if let pid = pid_t(id) { return AXUIElementCreateApplication(pid) }
    guard let a = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return nil }
    return AXUIElementCreateApplication(a.processIdentifier)
}
func walk(_ e: AXUIElement, _ depth: Int, _ limit: Int, _ f: (AXUIElement, Int) -> Bool) -> Bool {
    if f(e, depth) { return true }
    if depth < limit { for k in kids(e) where walk(k, depth + 1, limit, f) { return true } }
    return false
}
func find(_ id: String, _ text: String, _ role: String?) -> AXUIElement? {
    guard let a = app(id) else { return nil }
    var hit: AXUIElement?
    _ = walk(a, 0, 40) { e, _ in
        let r = str(e, kAXRoleAttribute)
        if role == nil || r == role, says(e).range(of: text, options: .regularExpression) != nil, frame(e).width > 0 { hit = e; return true }
        return false
    }
    return hit
}
func mouse(_ t: CGEventType, _ p: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(60000) }
func click(_ p: CGPoint) { mouse(.mouseMoved, p); mouse(.leftMouseDown, p); mouse(.leftMouseUp, p) }

let a = CommandLine.arguments
switch a.count > 1 ? a[1] : "" {
case "trusted": print(AXIsProcessTrusted())
case "windows":
    for w in (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? [] {
        let owner = w[kCGWindowOwnerName as String] as? String ?? "", b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        guard a.count < 3 || owner.range(of: a[2], options: .regularExpression) != nil else { continue }
        print(owner, "pid", w[kCGWindowOwnerPID as String] ?? 0, "window", w[kCGWindowNumber as String] ?? 0, "layer", w[kCGWindowLayer as String] ?? 0,
              "at", Int(b["X"] ?? 0), Int(b["Y"] ?? 0), "size", Int(b["Width"] ?? 0), Int(b["Height"] ?? 0),
              (w[kCGWindowIsOnscreen as String] as? Bool ?? false) ? "ON SCREEN" : "off", "alpha", w[kCGWindowAlpha as String] ?? 1, w[kCGWindowName as String] ?? "")
    }
case "tree":
    guard let t = app(a[2]) else { print("not running"); exit(1) }
    _ = walk(t, 0, a.count > 3 ? Int(a[3])! : 30) { e, d in
        let f = frame(e), s = says(e)
        print(String(repeating: "  ", count: d) + str(e, kAXRoleAttribute), s.isEmpty ? "" : "\"\(s.prefix(140))\"", "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
        return false
    }
case "press", "where", "hit":
    guard let e = find(a[2], a[3], a.count > 4 ? a[4] : nil) else { print("nothing says \(a[3])"); exit(1) }
    let f = frame(e), c = CGPoint(x: f.midX, y: f.midY)
    print(str(e, kAXRoleAttribute), "\"\(says(e).prefix(100))\"", Int(c.x), Int(c.y), "enabled:", str(e, kAXEnabledAttribute))
    if a[1] == "press" { let r = AXUIElementPerformAction(e, kAXPressAction as CFString); print("pressed:", r == .success ? "ok" : "error \(r.rawValue)") }
    if a[1] == "hit" { click(c); print("clicked") }
case "click": click(CGPoint(x: Double(a[2])!, y: Double(a[3])!))
case "scroll":
    mouse(.mouseMoved, CGPoint(x: Double(a[2])!, y: Double(a[3])!))
    CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(a[4])!, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
case "key":
    for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(a[2])!, keyDown: down)?.post(tap: .cghidEventTap); usleep(40000) }
default: print("?"); exit(2)
}
