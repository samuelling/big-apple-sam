import ScreenSaver
import WebKit

/// A web view that never takes mouse or keyboard input, so every event reaches the
/// screen saver host and dismisses the screen saver as usual.
final class PassiveWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}

/// Big Apple Sam 2 as a macOS screen saver: hosts the bundled index.html, which knows it is one from window.BAS2_SAVER.
///
/// It goes on each time from the year it had got to. The page says where that is (BAS2_STATE) every few seconds, and the
/// answer is kept in the screen saver's own defaults, one for each display.
///
/// The rest is the first Big Apple Sam's screen saver, with what was learned there:
///
/// Two ways to show the page:
/// - Direct: the web view sits inside the screen saver view. Smooth, and what macOS 12-15 always use.
/// - Snapshot: the web view lives in an off-screen window and the screen saver shows snapshots of it. Slower.
/// Since macOS 26.4 a web view inside a screen saver goes blank a few seconds after it appears, because WebKit
/// decides the window is covered up. On macOS 26 the saver turns WebKit's occlusion detection off and stays
/// direct, while a watchdog compares what the view shows with a snapshot of the page every few seconds; if the
/// view has gone black while the page hasn't, it moves to snapshot mode for the rest of that showing. Once can be bad luck
/// (a busy Mac, one that has just woken up), so next time it starts out direct again; after three times in a row it stays
/// with snapshots for as long as this macOS version is there. Three good minutes wipe the slate clean.
/// Either way the screen saver host can treat the page as hidden and stop its animation frames, so the page is
/// told it is visible, and animateOneFrame drives it through window.BAS2_TICK.
@objc(BigAppleSam2View)
final class BigAppleSam2View: ScreenSaverView {
    private var webView: PassiveWebView?
    private var hostWindow: NSWindow?
    private var frameImage: CGImage?
    private var snapping = false
    private var asking = false
    private var askedAt = 0.0
    private var due = false
    private var lastSnapFrame = -1
    private var latestFrame = -1
    /// Fraction of full resolution snapshots are taken at. Drops to 1x pixels on a Retina screen if
    /// full-resolution snapshots turn out too slow to keep up.
    private var snapScale: CGFloat = 1
    private var timedSnaps = 0
    /// Snapshots are shown on this layer, so the GPU puts them on screen instead of draw() copying every pixel.
    private let imageLayer: CALayer = {
        let l = CALayer()
        l.contentsGravity = .resize
        l.magnificationFilter = .nearest
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        return l
    }()
    /// For the test harness: how many new pictures were shown, the average time a snapshot took, and whether
    /// the watchdog moved a direct web view to snapshot mode.
    @objc private(set) var framesShown = 0
    @objc private(set) var snapMillis = 0.0
    @objc private(set) var fellBack = false
    private var watching = false
    private var checking = false
    private var strikes = 0
    private var startedAt = 0.0
    private var lastCheck = 0.0
    private static let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

    /// How to show the page: (snapshot, occlusion detection off, watchdog). BAS2_RENDER (snapshot, direct,
    /// direct-noocc, direct-watch) forces one for testing.
    private var renderPlan: (snapshot: Bool, noOcclusion: Bool, watch: Bool) {
        switch ProcessInfo.processInfo.environment["BAS2_RENDER"] {
        case "snapshot": return (true, false, false)
        case "direct": return (false, false, false)
        case "direct-noocc": return (false, true, false)
        case "direct-watch": return (false, false, true)
        default: break
        }
        if #available(macOS 26.0, *) {
            if timesBlack >= BigAppleSam2View.blackLimit { return (true, false, false) }
            return (false, true, true)
        }
        return (false, false, false)
    }
    /// How many times in a row the web view has gone black on this macOS version.
    private var timesBlack: Int {
        get {
            guard let d = defaults, d.string(forKey: "snapshotFallbackOS") == BigAppleSam2View.osVersion else { return 0 }
            return max(1, d.integer(forKey: "snapshotFallbackCount")) // the first version of this only noted that it had happened
        }
        set {
            if newValue > 0 {
                defaults?.set(BigAppleSam2View.osVersion, forKey: "snapshotFallbackOS")
                defaults?.set(newValue, forKey: "snapshotFallbackCount")
            } else {
                defaults?.removeObject(forKey: "snapshotFallbackOS")
                defaults?.removeObject(forKey: "snapshotFallbackCount")
            }
            defaults?.synchronize()
        }
    }
    private static let blackLimit = 3
    private static var stopObserver: NSObjectProtocol?
    private static let seeThroughScript = """
    (function () {
      var s = document.createElement('style');
      s.textContent = 'html,body{background:transparent!important}';
      document.documentElement.appendChild(s);
    })();
    """
    private static let visibleScript = """
    try {
      Object.defineProperty(Document.prototype, 'hidden', { configurable: true, get: function () { return false; } });
      Object.defineProperty(Document.prototype, 'visibilityState', { configurable: true, get: function () { return 'visible'; } });
    } catch (e) {}
    """

    /// Which screen this is: each has a valley of its own.
    private var display = 0
    private var lastAsked = 0.0
    private var lastSaved = 0.0
    private var unsaved = false
    private var stillUp = false
    private var liveAt = 0.0

    // Options sheet controls
    private var sheet: NSWindow?
    private var valleyField: NSTextField!
    private var futurePopup: NSPopUpButton!
    private var goPopup: NSPopUpButton!
    private var speedPopup: NSPopUpButton!
    private var cardPopup: NSPopUpButton!
    private var peopleBox: NSButton!
    private var captionBox: NSButton!
    private var yearBox: NSButton!
    private var nightBox: NSButton!
    private var overBox: NSButton!
    private var drawLabel: NSTextField!
    private var retryButton: NSButton!
    private static let futures = ["", "neon", "garden", "ash", "tide", "clockwork", "enough"]
    /// Years a second; 0 is real time, a year a year, with the hour and the daylight of wherever this Mac is.
    private static let speeds = [0.0, 0.04, 0.3, 1.5, 8.0]
    private static let cards = ["cga", "ega", "vga", "svga"]

    private lazy var defaults: ScreenSaverDefaults? = {
        let id = Bundle(for: BigAppleSam2View.self).bundleIdentifier ?? "com.samuelling.BigAppleSam2"
        let d = ScreenSaverDefaults(forModuleWithName: id)
        d?.register(defaults: ["valley": "", "future": "", "speed": 0.3, "card": "vga", "people": true, "captions": true, "year": true, "night": false])
        return d
    }()

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        // The page draws 30 frames a second by itself, and 60 while the camera moves, so a zoom is smooth even when
        // WebKit gives it no frames of its own and every one has to be asked for from here.
        animationTimeInterval = 1.0 / 60.0
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(imageLayer)
        // Since Sonoma, legacyScreenSaver can keep running a saver after it is dismissed.
        // Quit the host process shortly after the system says the screen saver is stopping.
        if !isPreview && BigAppleSam2View.stopObserver == nil {
            BigAppleSam2View.stopObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screensaver.willstop"), object: nil, queue: .main
            ) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { exit(0) }
            }
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func draw(_ rect: NSRect) {
        NSColor.black.setFill()
        rect.fill()
        if let img = frameImage, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .none
            ctx.draw(img, in: bounds)
        }
    }

    override func startAnimation() {
        super.startAnimation()
        if webView == nil { loadPage() } else { sizeWebView() }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        sizeWebView()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !stillUp { imageLayer.frame = bounds }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sizeWebView()
    }

    /// The host sometimes hands over a 0x0 frame, or one in backing pixels; trust the screen instead.
    private func targetSize() -> NSSize {
        if isPreview, bounds.width > 1, bounds.height > 1 { return bounds.size }
        let screen = window?.screen?.frame.size ?? NSScreen.main?.frame.size ?? .zero
        if screen.width > 1, screen.height > 1 {
            if bounds.width > 1, bounds.height > 1 {
                return NSSize(width: min(bounds.width, screen.width), height: min(bounds.height, screen.height))
            }
            return screen
        }
        return bounds.width > 1 ? bounds.size : NSSize(width: 1440, height: 900)
    }

    private func sizeWebView() {
        guard let wv = webView else { return }
        let size = targetSize()
        if let hw = hostWindow {
            if hw.frame.size != size { hw.setContentSize(size) }
            wv.frame = NSRect(origin: .zero, size: size)
        } else {
            wv.frame = NSRect(origin: .zero, size: size)
        }
    }

    override func stopAnimation() {
        super.stopAnimation()
        if unsaved { defaults?.synchronize(); unsaved = false }
        if !isPreview { teardown() }
    }

    override func animateOneFrame() {
        guard let wv = webView else { return }
        rememberYear(wv)
        guard hostWindow != nil else {
            wv.evaluateJavaScript("window.BAS2_TICK && window.BAS2_TICK()", completionHandler: nil)
            if watching {
                // Every 3 seconds for the first half minute (when the blanking shows up), then every 15.
                let t = CACurrentMediaTime()
                if t - lastCheck >= (t - startedAt < 30 ? 3 : 15) { lastCheck = t; checkDirect() }
            }
            return
        }
        // Snapshot mode: see nextFrame().
        due = true
        if CACurrentMediaTime() - askedAt > 4 { asking = false; snapping = false } // an answer that never came
        nextFrame()
    }

    /// Snapshot mode, one thing at a time: ask the page for a frame, photograph it if it is a new one, and only then ask for
    /// the next. The page can't draw while it is being photographed, and asking for both at once made each wait for the other.
    private func nextFrame() {
        guard let wv = webView, hostWindow != nil, due, !asking, !snapping else { return }
        due = false
        asking = true
        askedAt = CACurrentMediaTime()
        wv.evaluateJavaScript("window.BAS2_TICK ? window.BAS2_TICK() : -1") { [weak self] result, _ in
            guard let self = self else { return }
            self.asking = false
            self.latestFrame = (result as? NSNumber)?.intValue ?? -1 // how many frames the page has drawn
            self.snapIfNeeded()
            self.nextFrame()
        }
    }

    /// Every four seconds, ask the page where it has got to, so that next time it can go on from there.
    private func rememberYear(_ wv: WKWebView) {
        let t = CACurrentMediaTime()
        guard !isPreview, t - lastAsked >= 4 else { return }
        lastAsked = t
        wv.evaluateJavaScript("window.BAS2_STATE ? window.BAS2_STATE() : ''") { [weak self] result, _ in
            guard let self = self, let state = result as? String, !state.isEmpty else { return }
            if self.stillUp, self.hostWindow == nil { // covered by now, or in a moment
                if self.liveAt == 0 { self.liveAt = t } else { self.stillUp = false; self.imageLayer.contents = nil }
            }
            self.defaults?.set(state, forKey: "state\(self.display)")
            self.unsaved = true
            if t - self.lastSaved >= 12 { self.lastSaved = t; self.unsaved = false; self.defaults?.synchronize() }
        }
    }

    private func snapIfNeeded() {
        guard let wv = webView, !snapping else { return }
        let n = latestFrame
        if n == 0 || n == lastSnapFrame { return } // 0: nothing to see yet
        snapping = true
        let cfg = WKSnapshotConfiguration()
        cfg.rect = wv.bounds
        cfg.afterScreenUpdates = false
        if snapScale < 1 { cfg.snapshotWidth = NSNumber(value: Double(wv.bounds.width * snapScale)) }
        let t0 = CACurrentMediaTime()
        wv.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let self = self else { return }
            self.snapping = false
            guard self.webView != nil, let image = image,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            self.lastSnapFrame = n
            self.timed((CACurrentMediaTime() - t0) * 1000)
            self.framesShown += 1
            self.frameImage = cg
            self.stillUp = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.imageLayer.frame = self.bounds
            self.imageLayer.contents = cg
            CATransaction.commit()
            self.nextFrame()
        }
    }

    /// Keeps a running average of snapshot times; if full-resolution snapshots on a Retina screen average
    /// more than about a frame, switch to 1x pixels, which takes a quarter of the work.
    private func timed(_ ms: Double) {
        timedSnaps += 1
        snapMillis += (ms - snapMillis) / Double(min(timedSnaps, 30))
        let scale = hostWindow?.backingScaleFactor ?? 1
        if snapScale == 1, scale > 1, timedSnaps >= 20, snapMillis > 28 {
            snapScale = 1 / scale
            timedSnaps = 0
        }
    }

    /// Fraction of sampled pixels that aren't (nearly) black.
    private static func lit(_ rep: NSBitmapImageRep) -> Double {
        let w = rep.pixelsWide, h = rep.pixelsHigh
        guard w > 0, h > 0 else { return 0 }
        let step = max(1, Int((Double(w * h) / 4000).squareRoot()))
        var on = 0, n = 0
        if rep.bitsPerSample == 8, !rep.isPlanar, rep.samplesPerPixel >= 3, let d = rep.bitmapData {
            let bpr = rep.bytesPerRow, spp = rep.samplesPerPixel
            let alphaFirst = rep.bitmapFormat.contains(.alphaFirst) && rep.hasAlpha
            let o = alphaFirst ? 1 : 0
            for y in stride(from: 0, to: h, by: step) {
                for x in stride(from: 0, to: w, by: step) {
                    let p = d + y * bpr + x * spp + o
                    n += 1
                    if Int(p[0]) + Int(p[1]) + Int(p[2]) > 40 { on += 1 }
                }
            }
        } else {
            for y in stride(from: 0, to: h, by: step * 2) {
                for x in stride(from: 0, to: w, by: step * 2) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    n += 1
                    if c.redComponent + c.greenComponent + c.blueComponent > 0.15 { on += 1 }
                }
            }
        }
        return n > 0 ? Double(on) / Double(n) : 0
    }

    /// Watchdog for direct mode: compares a band along the bottom of what the view shows with a small snapshot
    /// of the same band of the page. Twice in a row black on screen while the page isn't means WebKit has blanked
    /// the view, so switch to snapshots.
    private func checkDirect() {
        guard let wv = webView, hostWindow == nil, !checking, bounds.width > 10, bounds.height > 10 else { return }
        // The street and the lowest windows: there is always something lit there, which can't be said of the sky.
        let band = NSRect(x: bounds.width * 0.3, y: bounds.height * 0.01, width: bounds.width * 0.4, height: bounds.height * 0.16)
        guard let rep = bitmapImageRepForCachingDisplay(in: band) else { return }
        cacheDisplay(in: band, to: rep)
        let shown = BigAppleSam2View.lit(rep)
        checking = true
        let cfg = WKSnapshotConfiguration()
        cfg.rect = wv.convert(band, from: self)
        cfg.afterScreenUpdates = false
        cfg.snapshotWidth = 240
        wv.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let self = self else { return }
            self.checking = false
            guard self.webView != nil, self.hostWindow == nil,
                  let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let truth = BigAppleSam2View.lit(NSBitmapImageRep(cgImage: cg))
            self.strikes = (truth > 0.02 && shown < 0.002) ? self.strikes + 1 : 0
            if self.strikes >= 2 { self.switchToSnapshots(); return }
            if self.strikes == 0, CACurrentMediaTime() - self.startedAt > 180, self.timesBlack > 0 { self.timesBlack = 0 }
        }
    }

    private func switchToSnapshots() {
        guard let wv = webView, hostWindow == nil else { return }
        watching = false
        fellBack = true
        if !isPreview { timesBlack += 1 }
        wv.removeFromSuperview()
        hostWindow = makeHostWindow(wv, size: targetSize())
        sizeWebView()
    }

    /// Off-screen, never ordered in: the page renders here and the screen saver shows snapshots of it.
    private func makeHostWindow(_ wv: WKWebView, size: NSSize) -> NSWindow {
        let hw = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                          styleMask: .borderless, backing: .buffered, defer: false)
        hw.isReleasedWhenClosed = false
        hw.contentView = wv
        return hw
    }

    private func teardown() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        hostWindow?.contentView = nil
        hostWindow?.close()
        hostWindow = nil
        frameImage = nil
        imageLayer.contents = nil
        stillUp = false
        liveAt = 0
        snapping = false
        asking = false
        due = false
        lastSnapFrame = -1
        latestFrame = -1
        snapScale = 1
        timedSnaps = 0
        watching = false
        checking = false
        strikes = 0
    }

    /// The page takes a few seconds to start. Until then, show the picture it left off with (the page keeps one in its state,
    /// when it imitates an old graphics card), if it is going to go on from there. The page is see-through until it has
    /// something to draw, and then draws the very same thing over it. True if there is such a picture.
    private func showStill(_ cfg: [String: Any]) -> Bool {
        guard !isPreview, let text = cfg["state"] as? String, let data = text.data(using: .utf8),
              let st = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (st["v"] as? String ?? "") == (cfg["valley"] as? String ?? ""), st["g"] as? String == cfg["gfx"] as? String,
              ["", st["u"] as? String ?? ""].contains(cfg["future"] as? String ?? ""),
              let uri = st["i"] as? String, let comma = uri.firstIndex(of: ","),
              let png = Data(base64Encoded: String(uri[uri.index(after: comma)...])),
              let image = NSBitmapImageRep(data: png)?.cgImage,
              let dot = (st["e"] as? NSNumber)?.doubleValue else { return false }
        let size = targetSize(), w = Double(image.width) * dot, h = Double(image.height) * dot
        // The dots start at the top left, and may run over the right and bottom edges by less than one.
        guard w >= size.width - 0.5, w < size.width + dot, h >= size.height - 0.5, h < size.height + dot else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = NSRect(x: 0, y: bounds.height - h, width: w, height: h)
        imageLayer.contents = image
        CATransaction.commit()
        stillUp = true
        return true
    }

    /// The very first time there is no such picture. But every valley starts as a forest at night, so show one of those, and the
    /// real one comes up through it dot by dot.
    private func showForest() {
        guard let url = Bundle(for: BigAppleSam2View.self).url(forResource: "first", withExtension: "png"),
              let data = try? Data(contentsOf: url), let image = NSBitmapImageRep(data: data)?.cgImage else { return }
        let size = targetSize(), k = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
        let w = CGFloat(image.width) * k, h = CGFloat(image.height) * k
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = NSRect(x: (size.width - w) / 2, y: 0, width: w, height: h) // from the ground up
        imageLayer.contents = image
        CATransaction.commit()
        stillUp = true
    }

    private func loadPage() {
        display = {
            guard let screen = window?.screen else { return 0 }
            return NSScreen.screens.firstIndex(of: screen) ?? 0
        }()
        var cfg: [String: Any] = [
            "valley": defaults?.string(forKey: "valley") ?? "",
            "future": defaults?.string(forKey: "future") ?? "",
            "speed": defaults?.double(forKey: "speed") ?? 0.3,
            "gfx": defaults?.string(forKey: "card") ?? "vga",
            "people": defaults?.bool(forKey: "people") ?? true,
            "captions": isPreview ? false : (defaults?.bool(forKey: "captions") ?? true),
            "year": isPreview ? false : (defaults?.bool(forKey: "year") ?? true),
            "display": display,
            "preview": isPreview,
            "state": defaults?.string(forKey: "state\(display)") ?? "",
            "night": defaults?.bool(forKey: "night") ?? false,
            // An age somebody asked to see. The word is new each time they ask, so every valley goes there once.
            "go": defaults?.integer(forKey: "go") ?? 0,
            "goto": defaults?.string(forKey: "goto") ?? "",
        ]
        // For the test harness: any of these, as JSON.
        if let extra = ProcessInfo.processInfo.environment["BAS2_OPTIONS"]?.data(using: .utf8),
           let o = (try? JSONSerialization.jsonObject(with: extra)) as? [String: Any] {
            cfg.merge(o) { $1 }
        }
        cfg["still"] = showStill(cfg)
        if !stillUp, !isPreview, cfg["gfx"] as? String == "vga",
           ["state", "valley"].allSatisfy({ (cfg[$0] as? String ?? "").isEmpty }) { showForest() }
        let json = (try? JSONSerialization.data(withJSONObject: cfg))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent() // what matters is kept in the defaults
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.addUserScript(
            WKUserScript(source: "window.BAS2_SAVER=\(json);" + BigAppleSam2View.seeThroughScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.addUserScript(
            WKUserScript(source: BigAppleSam2View.visibleScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))

        let size = targetSize()
        let wv = PassiveWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        if #available(macOS 13.3, *) { wv.isInspectable = true }
        let plan = renderPlan
        if plan.noOcclusion {
            // Keep WebKit from deciding the screen saver's window is covered up and blanking the page.
            let sel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if wv.responds(to: sel) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(wv.method(for: sel), to: Setter.self)(wv, sel, false)
            }
        }
        if plan.snapshot {
            hostWindow = makeHostWindow(wv, size: size)
        } else {
            addSubview(wv)
            watching = plan.watch
            startedAt = CACurrentMediaTime()
            lastCheck = startedAt
        }
        webView = wv

        if let url = Bundle(for: BigAppleSam2View.self).url(forResource: "index", withExtension: "html") {
            wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    // MARK: - Options sheet

    override var hasConfigureSheet: Bool { true }

    override var configureSheet: NSWindow? {
        if sheet == nil { buildSheet() }
        valleyField.stringValue = defaults?.string(forKey: "valley") ?? ""
        futurePopup.selectItem(at: BigAppleSam2View.futures.firstIndex(of: defaults?.string(forKey: "future") ?? "") ?? 0)
        let speed = defaults?.double(forKey: "speed") ?? 0.3
        speedPopup.selectItem(at: BigAppleSam2View.speeds.firstIndex { abs($0 - speed) < 0.001 } ?? 2)
        goPopup.selectItem(at: 0) // it is something to do, not something that stays
        cardPopup.selectItem(at: BigAppleSam2View.cards.firstIndex(of: defaults?.string(forKey: "card") ?? "vga") ?? 2)
        peopleBox.state = (defaults?.bool(forKey: "people") ?? true) ? .on : .off
        captionBox.state = (defaults?.bool(forKey: "captions") ?? true) ? .on : .off
        yearBox.state = (defaults?.bool(forKey: "year") ?? true) ? .on : .off
        nightBox.state = (defaults?.bool(forKey: "night") ?? false) ? .on : .off
        overBox.state = .off
        let fell = timesBlack >= BigAppleSam2View.blackLimit
        var newOS = false
        if #available(macOS 26.0, *) { newOS = true }
        drawLabel.isHidden = !newOS
        drawLabel.stringValue = fell ? "Drawing: snapshots" : "Drawing: smooth"
        retryButton.isHidden = !(newOS && fell)
        return sheet
    }

    private func buildSheet() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 428),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "Big Apple Sam 2"
        guard let v = w.contentView else { return }

        func label(_ text: String, _ y: CGFloat) {
            let l = NSTextField(labelWithString: text)
            l.alignment = .right
            l.frame = NSRect(x: 16, y: y, width: 104, height: 18)
            v.addSubview(l)
        }
        func popup(_ titles: [String], _ y: CGFloat) -> NSPopUpButton {
            let p = NSPopUpButton(frame: NSRect(x: 124, y: y - 5, width: 300, height: 26), pullsDown: false)
            p.addItems(withTitles: titles)
            v.addSubview(p)
            return p
        }
        func box(_ title: String, _ y: CGFloat) -> NSButton {
            let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            b.frame = NSRect(x: 126, y: y, width: 298, height: 20)
            v.addSubview(b)
            return b
        }

        label("Valley:", 388)
        valleyField = NSTextField(frame: NSRect(x: 127, y: 386, width: 293, height: 22))
        valleyField.placeholderString = "one of its own"
        v.addSubview(valleyField)
        let help = NSTextField(wrappingLabelWithString:
            "Leave it blank and the screen saver keeps a valley of its own, and goes on each time from where it stopped. Or paste a link from the web version to watch that one.")
        help.frame = NSRect(x: 127, y: 334, width: 293, height: 46)
        help.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        help.textColor = .secondaryLabelColor
        v.addSubview(help)

        label("Future:", 302)
        futurePopup = popup(["Let it choose", "Neon", "Garden", "Ash", "Tide", "Clockwork", "Enough"], 302)
        label("Go to:", 270)
        goPopup = popup(["Stay where it is", "Forest", "Village", "Town", "Small city", "City", "Megacity", "The future", "When it ends", "The forest again"], 270)
        label("Speed:", 238)
        speedPopup = popup(["Real time (a year takes a year)", "Slow (a year in 25 seconds)", "Steady (a year in 3 seconds)", "Fast (three years in 2 seconds)", "Centuries (eight years a second)"], 238)
        label("Graphics card:", 206)
        cardPopup = popup(["CGA (4 colors)", "EGA (16 colors)", "VGA (256 colors)", "SVGA (every dot your screen has)"], 206)

        peopleBox = box("Go in to see people", 174)
        captionBox = box("Captions", 150)
        yearBox = box("Show the year", 126)
        nightBox = box("Always night, in real time too", 102)
        overBox = box("Start over with a new valley", 78)

        // macOS 26: says whether the screen saver had to fall back to snapshots, and lets you try smooth again.
        drawLabel = NSTextField(labelWithString: "")
        drawLabel.frame = NSRect(x: 20, y: 21, width: 112, height: 16)
        drawLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        drawLabel.textColor = .secondaryLabelColor
        v.addSubview(drawLabel)
        retryButton = NSButton(title: "Try smooth", target: self, action: #selector(retrySmooth))
        retryButton.controlSize = .small
        retryButton.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        retryButton.frame = NSRect(x: 130, y: 15, width: 92, height: 28)
        v.addSubview(retryButton)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelSheet))
        cancel.frame = NSRect(x: 254, y: 14, width: 84, height: 32)
        cancel.keyEquivalent = "\u{1b}"
        v.addSubview(cancel)
        let ok = NSButton(title: "OK", target: self, action: #selector(saveSheet))
        ok.frame = NSRect(x: 340, y: 14, width: 84, height: 32)
        ok.keyEquivalent = "\r"
        v.addSubview(ok)

        sheet = w
    }

    @objc private func cancelSheet() { closeSheet() }

    @objc private func retrySmooth() {
        timesBlack = 0
        drawLabel.stringValue = "Drawing: smooth"
        retryButton.isHidden = true
        if isPreview { teardown(); loadPage() }
    }

    @objc private func saveSheet() {
        defaults?.set(valleyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "valley")
        defaults?.set(BigAppleSam2View.futures[max(0, futurePopup.indexOfSelectedItem)], forKey: "future")
        defaults?.set(BigAppleSam2View.speeds[max(0, speedPopup.indexOfSelectedItem)], forKey: "speed")
        defaults?.set(BigAppleSam2View.cards[max(0, cardPopup.indexOfSelectedItem)], forKey: "card")
        defaults?.set(peopleBox.state == .on, forKey: "people")
        defaults?.set(captionBox.state == .on, forKey: "captions")
        defaults?.set(yearBox.state == .on, forKey: "year")
        defaults?.set(nightBox.state == .on, forKey: "night")
        if goPopup.indexOfSelectedItem > 0 {
            defaults?.set(goPopup.indexOfSelectedItem - 1, forKey: "go")
            defaults?.set(UUID().uuidString, forKey: "goto")
        } else if overBox.state == .on { // a new valley, from its beginning
            defaults?.removeObject(forKey: "go")
            defaults?.removeObject(forKey: "goto")
        }
        if overBox.state == .on { for k in 0..<16 { defaults?.removeObject(forKey: "state\(k)") } }
        defaults?.synchronize()
        closeSheet()
        if isPreview { teardown(); loadPage() }
    }

    private func closeSheet() {
        guard let w = sheet else { return }
        if let parent = w.sheetParent { parent.endSheet(w) } else { w.orderOut(nil) }
    }
}
