// Loads the built "Big Apple Sam 2.saver" and runs it over the whole screen the way the screen saver host does
// (a borderless window, startAnimation, then animateOneFrame on a timer). Says when something can first be seen, whether it is
// still there and moving at the end, and takes pictures.
// Usage: saver_test <path to .saver> <out.png> [seconds]
// BAS2_RENDER=direct|snapshot|direct-watch picks the way it draws (default: whatever this macOS gets).
import AppKit
import ScreenSaver
import WebKit

let args = CommandLine.arguments
guard args.count >= 3, let bundle = Bundle(path: args[1]), bundle.load(),
      let cls = bundle.principalClass as? ScreenSaverView.Type else {
    FileHandle.standardError.write("could not load the screen saver bundle\n".data(using: .utf8)!)
    exit(2)
}
let out = args[2]
let seconds = args.count > 3 ? Double(args[3]) ?? 12 : 12
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let rect = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
let win = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
win.level = .screenSaver
guard let view = cls.init(frame: NSRect(origin: .zero, size: rect.size), isPreview: false) else { exit(3) }
win.contentView = view
win.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
let t0 = CACurrentMediaTime(), wall = Date().timeIntervalSince1970 * 1000
view.startAnimation()
let tick = Timer.scheduledTimer(withTimeInterval: view.animationTimeInterval, repeats: true) { _ in view.animateOneFrame() }
func since() -> Double { CACurrentMediaTime() - t0 }

/// A picture of the window as it is on the screen, as a person would see it.
func shot(_ path: String) -> NSBitmapImageRep? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l", String(win.windowNumber), path]
    try? p.run(); p.waitUntilExit()
    return (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { NSBitmapImageRep(data: $0) }
}
/// Fraction of sampled pixels that aren't (nearly) black.
func lit(_ rep: NSBitmapImageRep?) -> Double {
    guard let rep = rep else { return -1 }
    var on = 0, n = 0
    for y in stride(from: 5, to: rep.pixelsHigh, by: 17) {
        for x in stride(from: 3, to: rep.pixelsWide, by: 17) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            n += 1
            if c.redComponent + c.greenComponent + c.blueComponent > 0.15 { on += 1 }
        }
    }
    return n > 0 ? Double(on) / Double(n) : -1
}
func changed(_ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?) -> Double {
    guard let a = a, let b = b else { return -1 }
    var d = 0, n = 0
    for y in stride(from: 0, to: min(a.pixelsHigh, b.pixelsHigh), by: 5) {
        for x in stride(from: 0, to: min(a.pixelsWide, b.pixelsWide), by: 5) {
            guard let c = a.colorAt(x: x, y: y), let e = b.colorAt(x: x, y: y) else { continue }
            n += 1
            if c != e { d += 1 }
        }
    }
    return n > 0 ? Double(d) / Double(n) : -1
}
let tmp = NSTemporaryDirectory() + "probe.png"
// A picture can take seconds on a busy virtual Mac, so what counts is when the screen was last seen dark, not when it was first seen lit.
var first = -1.0, moving = -1.0, dark = 0.0, slowest = 0.0, last: NSBitmapImageRep?, report: [String] = ["\(Int(rect.width))x\(Int(rect.height))"]
while since() < 25 && moving < 0 {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    let at = since(), now = shot(tmp)
    slowest = max(slowest, since() - at)
    if first < 0, lit(now) <= 0.03 { dark = at }
    if first < 0, lit(now) > 0.03 {
        first = at
        try? FileManager.default.removeItem(atPath: out.replacingOccurrences(of: ".png", with: "-first.png"))
        try? FileManager.default.copyItem(atPath: tmp, toPath: out.replacingOccurrences(of: ".png", with: "-first.png"))
    } else if first >= 0, changed(last, now) > 0 { moving = at }
    last = now
}
// Where the time went, as the page tells it.
if let wv = view.subviews.compactMap({ $0 as? WKWebView }).first {
    var said = "", done = false
    wv.evaluateJavaScript("JSON.stringify([performance.timeOrigin, BAS2_TIMES.start, BAS2_TIMES.ready])") { r, _ in said = r as? String ?? ""; done = true }
    let until = since() + 3
    while !done && since() < until { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    if let d = said.data(using: .utf8), let v = (try? JSONSerialization.jsonObject(with: d)) as? [Double], v.count == 3 {
        report.append(String(format: "page opened at %.1f s, read by %.1f s, valley grown by %.1f s", (v[0] - wall) / 1000, (v[0] + v[1] - wall) / 1000, (v[0] + v[2] - wall) / 1000))
    }
}
report.append(String(format: "something to see after %.1f s, last dark at %.1f s, moving by %.1f s (taking a picture took up to %.1f s)", first, dark, moving, slowest))
/// Runs a line of JavaScript in the page, which may be in the view or, for snapshots, in a window of its own.
func ask(_ js: String) -> String {
    let web = view.subviews.compactMap({ $0 as? WKWebView }).first
        ?? app.windows.compactMap({ w in (w.contentView as? WKWebView) ?? w.contentView?.subviews.compactMap({ $0 as? WKWebView }).first }).first
    var said = "", done = false
    web?.evaluateJavaScript(js) { r, _ in said = r as? String ?? ""; done = true }
    let until = since() + 3
    while web != nil && !done && since() < until { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    return said
}
_ = ask("(BAS2_TIMES.run.f=BAS2_TIMES.run.s=BAS2_TIMES.run.w=0)+''")
// how long the page itself works on a frame while the camera moves, and how often it is asked for one then
_ = ask("(() => { const f = frame_; window.JT = [0, 0, 0, 0, 0]; frame_ = ms => { const a = performance.now(), m = moving(), n = FRAMES; f(ms); const d = performance.now() - a; if (FRAMES > n) { if (m) { JT[0] += d; JT[1]++ } else { JT[3] += d; JT[4]++ } } else if (m) JT[2]++ }; return '' })()")
if since() < seconds { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds - since())) }
let a = shot(out), l = lit(a)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
let moved = changed(a, shot(tmp))
report.append(String(format: "at %.0f s: %.0f%% of the screen lit, %.2f%% of it changed in the next moment", seconds, l * 100, moved * 100))
// How smooth the camera was: taking pictures of the screen gets in the way, so this leaves out the start.
if let d = ask("JSON.stringify(BAS2_TIMES.run)").data(using: .utf8), let v = (try? JSONSerialization.jsonObject(with: d)) as? [String: Double],
   let f = v["f"], let s = v["s"], let w = v["w"], let own = v["own"], let asked = v["asked"] {
    report.append(s > 0 ? String(format: "%.0f frames a second while the camera moved (%.0f of them, the longest wait %.0f ms)", f / s, f, w * 1000) : "the camera didn't move")
    report.append(String(format: "WebKit gave it %.0f frames, and %.0f had to be asked for", own, asked))
    if ask("reduce ? 'yes' : 'no'") == "yes" { report.append("this Mac asks for less movement") }
}
if let d = ask("JSON.stringify(JT)").data(using: .utf8), let v = (try? JSONSerialization.jsonObject(with: d)) as? [Double], v.count == 5, v[4] > 0 {
    report.append(String(format: "each took the page %.1f ms (%.1f at rest), and %.0f more were asked for too soon", v[0] / max(1, v[1]), v[3] / v[4], v[2]))
}
if view.responds(to: NSSelectorFromString("fellBack")), view.value(forKey: "fellBack") as? Bool == true { report.append("the watchdog moved it to snapshots") }
if let n = view.value(forKey: "framesShown") as? Int, n > 0, let ms = view.value(forKey: "snapMillis") as? Double {
    report.append(String(format: "%d snapshots shown, %.0f ms each", n, ms))
}
tick.invalidate()
view.stopAnimation()
print(report.joined(separator: " | "))
exit(first >= 0 && l > 0.03 && moved > 0 ? 0 : 1)
