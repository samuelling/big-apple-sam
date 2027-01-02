// Opens the options window of the built screen saver and takes a picture of it.
// Usage: sheet_test <path to .saver> <out.png>
import AppKit
import ScreenSaver

let args = CommandLine.arguments
guard args.count >= 3, let bundle = Bundle(path: args[1]), bundle.load(),
      let cls = bundle.principalClass as? ScreenSaverView.Type,
      let view = cls.init(frame: NSRect(x: 0, y: 0, width: 300, height: 190), isPreview: true) else { print("could not load"); exit(2) }
let app = NSApplication.shared
app.setActivationPolicy(.regular)
guard view.hasConfigureSheet, let w = view.configureSheet else { print("no options window"); exit(3) }
w.center()
w.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
p.arguments = ["-x", "-o", "-l", String(w.windowNumber), args[2]]
try? p.run(); p.waitUntilExit()
if !FileManager.default.fileExists(atPath: args[2]), let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2]))
}
// Choose a few things, press OK, and see that they are kept.
for case let m as NSPopUpButton in w.contentView?.subviews ?? [] {
    for t in ["Real time (a year takes a year)", "City", "EGA (16 colors)"] where m.itemTitles.contains(t) { m.selectItem(withTitle: t) }
}
for case let b as NSButton in w.contentView?.subviews ?? [] where b.title.hasPrefix("Always night") { b.state = .on }
for case let b as NSButton in w.contentView?.subviews ?? [] where b.title == "OK" { b.performClick(nil) }
let kept = ScreenSaverDefaults(forModuleWithName: bundle.bundleIdentifier ?? "")
let speed = kept?.object(forKey: "speed") as? Double ?? -1, go = kept?.object(forKey: "go") as? Int ?? -1, word = kept?.string(forKey: "goto") ?? ""
let well = speed == 0 && go == 4 && !word.isEmpty && kept?.string(forKey: "card") == "ega" && kept?.bool(forKey: "night") == true
print("options window: \(Int(w.frame.width))x\(Int(w.frame.height)), closed after OK: \(!w.isVisible), kept: speed \(speed), go to \(go), card \(kept?.string(forKey: "card") ?? "-"), night \(kept?.bool(forKey: "night") ?? false)")
exit(w.isVisible || !well ? 1 : 0)
