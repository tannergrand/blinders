import AppKit

enum Strength: String, CaseIterable {
    case light, medium, heavy, blackout

    var title: String { rawValue.capitalized }
    var blurRadius: Int {
        switch self { case .light: 12; case .medium: 30; case .heavy: 60; case .blackout: 0 }
    }
    /// Blackout is solid black: nothing behind the front window shows at all.
    var tint: CGFloat {
        switch self { case .light: 0.08; case .medium: 0.16; case .heavy: 0.26; case .blackout: 1 }
    }
    var allowsGrain: Bool { self != .blackout }
}

enum Grain: String, CaseIterable {
    case off, subtle, strong

    var title: String { rawValue.capitalized }
    var opacity: CGFloat {
        switch self { case .off: 0; case .subtle: 0.10; case .strong: 0.20 }
    }
}

/// A tile of random grey pixels. 256 px drawn at 128 pt, so each speck is one
/// device pixel on a Retina screen, which is what reads as film grain.
enum GrainTexture {
    static let image: NSImage = make(pixels: 256)

    static func make(pixels: Int) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 2, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceWhite, bytesPerRow: pixels * 2, bitsPerPixel: 16
        )!
        let data = rep.bitmapData!
        for i in 0..<(pixels * pixels) {
            data[i * 2] = UInt8.random(in: 0...255)
            data[i * 2 + 1] = 255
        }
        let image = NSImage(size: NSSize(width: pixels / 2, height: pixels / 2))
        image.addRepresentation(rep)
        return image
    }
}

/// Fills itself with the grain tile. Drawn once per resize, then cached by its layer.
final class GrainView: NSView {
    // Opacity is applied while drawing, not through alphaValue, so the overlay
    // and the --render-sample snapshot composite it the same way.
    var grain: Grain = .subtle {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard grain != .off, let ctx = NSGraphicsContext.current?.cgContext else { return }
        // dirtyRect can extend past this view in snapshot renders; never paint outside bounds.
        let clip = bounds.intersection(dirtyRect)
        ctx.saveGState()
        ctx.clip(to: clip)
        // Tiles sit on a grid fixed to the screen, not to this view, so the speckle
        // lines up across screens.
        let image = GrainTexture.image
        let tile = image.size
        let origin = window.map { $0.convertPoint(toScreen: convert(NSPoint.zero, to: nil)) } ?? .zero
        var y = floor((origin.y + clip.minY) / tile.height) * tile.height - origin.y
        while y < clip.maxY {
            var x = floor((origin.x + clip.minX) / tile.width) * tile.width - origin.x
            while x < clip.maxX {
                // NSImage.draw ignores the context alpha, so pass the opacity here.
                image.draw(in: NSRect(x: x, y: y, width: tile.width, height: tile.height),
                           from: .zero, operation: .sourceOver, fraction: grain.opacity)
                x += tile.width
            }
            y += tile.height
        }
        ctx.restoreGState()
    }
}

/// Window background blur through SkyLight (private). Looked up at runtime so a
/// missing symbol degrades to the public NSVisualEffectView fallback, not a crash.
enum Blur {
    typealias ConnFn = @convention(c) () -> Int32
    typealias RadiusFn = @convention(c) (Int32, Int32, Int32) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    static let connection: ConnFn? = symbol("SLSMainConnectionID") ?? symbol("CGSMainConnectionID")
    private static let setRadius: RadiusFn? = symbol("SLSSetWindowBackgroundBlurRadius") ?? symbol("CGSSetWindowBackgroundBlurRadius")

    static func symbol<T>(_ name: String) -> T? {
        guard let handle, let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: T.self)
    }

    static var isAvailable: Bool { connection != nil && setRadius != nil }

    @discardableResult
    static func apply(to window: NSWindow, radius: Int) -> Bool {
        guard let connection, let setRadius, window.windowNumber > 0 else { return false }
        return setRadius(connection(), Int32(window.windowNumber), Int32(radius)) == 0
    }
}

/// Groups several window-server changes into one on-screen frame (SkyLight, private),
/// so each fade step's opacity and blur radius always change together.
enum ScreenUpdates {
    typealias Fn = @convention(c) (Int32) -> Int32
    private static let disable: Fn? = Blur.symbol("SLSDisableUpdate") ?? Blur.symbol("CGSDisableUpdate")
    private static let reenable: Fn? = Blur.symbol("SLSReenableUpdate") ?? Blur.symbol("CGSReenableUpdate")

    static var isAvailable: Bool { disable != nil && reenable != nil && Blur.connection != nil }

    static func atomically(_ body: () -> Void) {
        guard let disable, let reenable, let connection = Blur.connection else { body(); return }
        let cid = connection()
        _ = disable(cid)
        defer { _ = reenable(cid) }   // a missed re-enable would freeze the screen
        body()
    }
}

/// One read of the window list, shared by everything a check needs.
/// Reading it is the main cost of running Blinders, so each check reads it once.
struct WindowSnapshot {
    struct Window {
        let id: CGWindowID
        let pid: pid_t
        let owner: String
        let visible: Bool      // not fully transparent, not a tiny helper window
        let bounds: CGRect     // global, top-left origin (CoreGraphics)
    }
    /// Normal-layer windows on screen, front to back.
    let windows: [Window]

    static func take() -> WindowSnapshot {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] ?? []
        return WindowSnapshot(windows: list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let n = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int else { return nil }
            var visible = true
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha < 0.01 { visible = false }
            var bounds = CGRect.zero
            if let b = info[kCGWindowBounds as String] as? [String: Any],
               let rect = CGRect(dictionaryRepresentation: b as CFDictionary) {
                bounds = rect
                if rect.width < 40 || rect.height < 40 { visible = false }
            }
            return Window(id: CGWindowID(n), pid: pid_t(pid),
                          owner: info[kCGWindowOwnerName as String] as? String ?? "?", visible: visible, bounds: bounds)
        })
    }

    /// The topmost visible window owned by `pid`.
    func top(of pid: pid_t, excluding skip: Set<CGWindowID> = []) -> CGWindowID? {
        windows.first { $0.pid == pid && $0.visible && !skip.contains($0.id) }?.id
    }

    /// nil when the overlay sits right under `wid`, otherwise what's wrong.
    /// The front app's own extra windows (popovers, panels, toasts) may sit between:
    /// they belong to the app in focus, and some apps re-raise them constantly.
    /// Treating them as misplacement made Blinders re-place the blur every tick
    /// under Claude and Teams.
    func misplacement(of overlays: Set<CGWindowID>, under wid: CGWindowID) -> String? {
        guard let target = windows.first(where: { $0.id == wid }) else { return "target not on screen" }
        var passedTarget = false
        for w in windows {
            if w.id == wid { passedTarget = true; continue }
            if overlays.contains(w.id) { return passedTarget ? nil : "overlay above the target" }
            if passedTarget && w.visible && w.pid != target.pid { return "\(w.owner) window \(w.id) in between" }
        }
        return "overlay not found"
    }
}

enum RectMath {
    /// `rects` with `cut` taken out, as non-overlapping rectangles.
    static func subtract(_ cut: CGRect, from rects: [CGRect]) -> [CGRect] {
        rects.flatMap { a -> [CGRect] in
            let i = a.intersection(cut)
            guard !i.isNull, i.width > 0, i.height > 0 else { return [a] }
            var out: [CGRect] = []
            if i.minY > a.minY { out.append(CGRect(x: a.minX, y: a.minY, width: a.width, height: i.minY - a.minY)) }
            if a.maxY > i.maxY { out.append(CGRect(x: a.minX, y: i.maxY, width: a.width, height: a.maxY - i.maxY)) }
            if i.minX > a.minX { out.append(CGRect(x: a.minX, y: i.minY, width: i.minX - a.minX, height: i.height)) }
            if a.maxX > i.maxX { out.append(CGRect(x: i.maxX, y: i.minY, width: a.maxX - i.maxX, height: i.height)) }
            return out
        }
    }

    static func subtract(_ cuts: [CGRect], from rects: [CGRect]) -> [CGRect] {
        cuts.reduce(rects) { subtract($1, from: $0) }
    }
}

extension WindowSnapshot {
    /// The uncovered parts of every always-visible window that sits below `wid`
    /// (so under the blur), in AppKit coordinates. Windows above the blur need no hole.
    func holes(below wid: CGWindowID, overlays: Set<CGWindowID>, keep: (pid_t) -> Bool) -> [NSRect] {
        guard let targetIndex = windows.firstIndex(where: { $0.id == wid }),
              let mainHeight = NSScreen.screens.first?.frame.height else { return [] }
        var cg: [CGRect] = []
        for (i, w) in windows.enumerated() where i > targetIndex && w.visible && !overlays.contains(w.id) && keep(w.pid) {
            let above = windows[..<i].filter { $0.visible && !overlays.contains($0.id) }.map(\.bounds)
            cg += RectMath.subtract(above, from: [w.bounds])
        }
        return cg.map { NSRect(x: $0.minX, y: mainHeight - $0.maxY, width: $0.width, height: $0.height).integral }
    }
}

enum FrontWindow {
    static func topWindow(of pid: pid_t) -> CGWindowID? { WindowSnapshot.take().top(of: pid) }
}

enum MotionSpeed: String, CaseIterable {
    case fast, normal, slow
    var title: String { rawValue.capitalized }
    /// A full on/off fade.
    var fade: Double {
        switch self { case .fast: 0.2; case .normal: 0.35; case .slow: 0.6 }
    }
}

/// Click-through blurred windows that tile the screens, leaving holes where
/// always-visible apps' windows show through.
final class OverlayLayer {
    private(set) var windows: [NSWindow] = []
    private(set) var level: CGFloat = 0     // 0 hidden … 1 full blur
    var strength: Strength = .medium
    var grain: Grain = .subtle
    var ids: Set<CGWindowID> { Set(windows.map { CGWindowID($0.windowNumber) }) }

    func rebuild(frames: [NSRect]) {
        windows.forEach { $0.orderOut(nil) }
        windows = frames.map(Self.makeWindow)
        level = 0
        applyStyle()
    }

    private static func makeWindow(_ frame: NSRect) -> NSWindow {
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.title = "Blinders Overlay"
        w.isOpaque = false
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.isExcludedFromWindowsMenu = true
        w.level = .normal
        // .transient: Mission Control and Exposé hide the overlay, so every window
        // shows clearly there. (.stationary would pin it on screen like the desktop.)
        w.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary, .ignoresCycle]
        w.alphaValue = 0
        w.setFrame(frame, display: false)
        return w
    }

    /// Reuses windows where it can, so moving a hole doesn't rebuild the layer.
    func setTiles(_ frames: [NSRect]) {
        while windows.count > frames.count { windows.removeLast().orderOut(nil) }
        for (w, f) in zip(windows, frames) where w.frame != f {
            w.setFrame(f, display: true)
            Self.markGrain(w.contentView)    // the grain grid depends on position
        }
        if windows.count < frames.count {
            windows += frames[windows.count...].map(Self.makeWindow)
            applyStyle()
        }
        setLevel(level)
    }

    private static func markGrain(_ v: NSView?) {
        guard let v else { return }
        if v is GrainView { v.needsDisplay = true }
        v.subviews.forEach(markGrain)
    }

    func applyStyle() {
        for w in windows {
            w.backgroundColor = NSColor.black.withAlphaComponent(strength.tint)
            if Blur.apply(to: w, radius: radius) {
                if !(w.contentView is GrainView) { w.contentView = GrainView() }
            } else if !(w.contentView is NSVisualEffectView) {
                let v = NSVisualEffectView()
                v.blendingMode = .behindWindow
                v.material = .fullScreenUI
                v.state = .active
                w.contentView = v
                v.addSubview(GrainView(frame: v.bounds))
            }
            let g = (w.contentView as? GrainView) ?? w.contentView?.subviews.compactMap { $0 as? GrainView }.first
            g?.grain = strength.allowsGrain ? grain : .off
        }
    }

    private var radius: Int { Int((CGFloat(strength.blurRadius) * level).rounded()) }

    /// Opacity and blur radius move together, so the blur grows in rather than
    /// popping in at full strength behind a fading tint.
    func setLevel(_ l: CGFloat) {
        level = l
        for w in windows {
            w.alphaValue = l
            Blur.apply(to: w, radius: radius)
        }
    }

    func order(below wid: CGWindowID) { windows.forEach { $0.order(.below, relativeTo: Int(wid)) } }
    func orderOut() { windows.forEach { $0.orderOut(nil) } }
}

/// Keeps the blur directly behind the frontmost window so only that window is sharp.
/// Switching windows is instant: macOS raises the new window above the blur, and
/// the blur moves up behind it on the next check. (A crossfade was tried in
/// v0.5.0–0.5.4 and removed: the old window's edge kept snapping at the end.)
final class OverlayController {
    private(set) var isOn = false
    var strength: Strength = .medium {
        didSet { primary.strength = strength; primary.applyStyle() }
    }
    var grain: Grain = .subtle {
        didSet { primary.grain = grain; primary.applyStyle() }
    }
    var speed: MotionSpeed = .normal
    /// Bundle IDs whose windows stay sharp wherever they are.
    var alwaysVisible: Set<String> = [] {
        didSet { if isOn { tick(force: false) } }
    }
    private var tiles: [NSRect] = []
    private var bundleIDs: [pid_t: String] = [:]

    private func bundleID(_ pid: pid_t) -> String? {
        if let id = bundleIDs[pid] { return id }
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        bundleIDs[pid] = id ?? ""
        return id
    }

    /// Screens minus the holes. Too many pieces (a pile of overlapping windows)
    /// falls back to no holes rather than dozens of windows.
    private func tileFrames(holes: [NSRect]) -> [NSRect] {
        let screens = NSScreen.screens.map(\.frame)
        guard !holes.isEmpty else { return screens }
        let pieces = RectMath.subtract(holes, from: screens).filter { $0.width >= 1 && $0.height >= 1 }
        return pieces.count <= 48 ? pieces : screens
    }

    private let primary = OverlayLayer()
    private var overlayIDs: Set<CGWindowID> { primary.ids }

    private struct Animation {
        let stop: () -> Void      // freeze where it is
        let finish: () -> Void    // jump to the end
    }
    private var anim: Animation?

    private var timer: Timer?
    private var lastFront: CGWindowID = 0
    private var shown = false
    private var ticks = 0
    private var lastExternalPID: pid_t?
    private var settlingUntil: CFTimeInterval = 0
    private var fastUntil: CFTimeInterval = 0
    private var recentFixes: [CFTimeInterval] = []
    private var clickMonitors: [Any] = []
    private let myPID = ProcessInfo.processInfo.processIdentifier

    init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.rebuild() }
        // Activating Blinders (Dock click) brings all its windows forward, overlays
        // included. Put them back behind the focus window straight away.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.tick(force: true) }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tick(force: true)
            // macOS can post this before it raises the new window, and keeps
            // animating the activation for a moment after. Check fast while it lands.
            self?.speedUp()
        }
        // Reordering during the Space slide flashes the blur over the arriving
        // windows. Wait for the slide to finish (as Dimsum does), then place it once.
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.settlingUntil = CACurrentMediaTime() + 0.3
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                self?.lastFront = 0
                self?.tick(force: true)
                self?.speedUp()
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            lastExternalPID = front.processIdentifier
        }
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if on {
            if primary.windows.isEmpty { rebuild() }
            lastFront = 0
            tick(force: true)
            // A click can switch windows inside one app, which posts no notification.
            // Mouse-down monitoring needs no Accessibility permission.
            let onClick: (NSEvent) -> Void = { [weak self] _ in self?.speedUp() }
            if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged], handler: onClick) {
                clickMonitors.append(g)
            }
            if let l = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { onClick($0); return $0 }) {
                clickMonitors.append(l)
            }
            speedUp()
        } else {
            timer?.invalidate()
            timer = nil
            clickMonitors.forEach(NSEvent.removeMonitor)
            clickMonitors.removeAll()
            lastFront = 0
            fade(to: 0)
        }
    }

    private func rebuild() {
        finishAnimation()
        let frames = NSScreen.screens.map(\.frame)
        primary.rebuild(frames: frames)
        tiles = frames
        shown = false
        if isOn {
            lastFront = 0
            tick(force: true)
        }
    }

    private func tick(force: Bool) {
        guard isOn, CACurrentMediaTime() >= settlingUntil else { return }
        ticks += 1
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let snap = WindowSnapshot.take()
        var target: CGWindowID?
        if front.processIdentifier == myPID {
            // Blinders' own window in front stays sharp like any other app's.
            target = snap.top(of: myPID, excluding: overlayIDs)
        } else {
            lastExternalPID = front.processIdentifier
        }
        // Blinders active with no window of its own (Dock click, a blinders:// URL):
        // keep focusing whatever app was in front before.
        if target == nil, let pid = lastExternalPID {
            target = snap.top(of: pid)
        }

        if force { debug("tick front=\(front.localizedName ?? "?") target=\(target.map(String.init) ?? "nil") last=\(lastFront) shown=\(shown)") }
        guard let wid = target else {
            // Desktop or a windowless app has focus: nothing to single out.
            lastFront = 0
            fade(to: 0)
            return
        }
        // Holes for always-visible apps. Re-tiling moves windows, so place again after.
        let keep = alwaysVisible
        let wanted = keep.isEmpty ? NSScreen.screens.map(\.frame)
            : tileFrames(holes: snap.holes(below: wid, overlays: overlayIDs) { [unowned self] pid in
                self.bundleID(pid).map(keep.contains) ?? false
            })
        if wanted != tiles {
            tiles = wanted
            ScreenUpdates.atomically {
                primary.setTiles(wanted)
                primary.order(below: wid)
            }
            if shown && wid == lastFront { return }
        }

        if !shown {
            lastFront = wid
            place(below: wid)
            primary.applyStyle()
            fade(to: 1)
            return
        }
        if wid != lastFront {
            debug("switch \(lastFront) -> \(wid) front=\(front.localizedName ?? "?")")
            lastFront = wid
            place(below: wid)
            return
        }
        // Same window, but is the blur still right under it? An activation notice can
        // arrive before macOS raises the window, which used to leave the blur too low
        // for up to a second, with other windows sharp. Check on every tick instead.
        if force {
            place(below: wid)
        } else if let problem = snap.misplacement(of: overlayIDs, under: wid) {
            // Something that keeps putting itself back would have Blinders move the
            // blur every tick, which flickers. Fix at most 3 times a second.
            let now = CACurrentMediaTime()
            recentFixes = recentFixes.filter { now - $0 < 1 } + [now]
            guard recentFixes.count <= 3 else { return }
            debug("misplaced under \(wid): \(problem), fixing")
            place(below: wid)
            speedUp()
        }
    }

    /// Checks run 20 times a second for 0.6 s after a click, an app switch, or a fix,
    /// then 4 times a second. Keyboard window switches inside one app (⌘`) are only
    /// caught at the slow rate, since watching keys would need Accessibility permission.
    private func speedUp() {
        guard isOn else { return }
        let wasSlow = CACurrentMediaTime() >= fastUntil
        fastUntil = CACurrentMediaTime() + 0.6
        if wasSlow || timer == nil { scheduleNext() }
    }

    private func scheduleNext() {
        timer?.invalidate()
        guard isOn else { timer = nil; return }
        let interval = CACurrentMediaTime() < fastUntil ? 0.05 : 0.25
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.tick(force: false)
            self?.scheduleNext()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// All screens' overlays move in one frame, so a second display can't lag a frame behind.
    private func place(below wid: CGWindowID) {
        ScreenUpdates.atomically { primary.order(below: wid) }
    }

    /// On/off fade of the main layer. Reversing mid-fade starts from wherever it is.
    private func fade(to target: CGFloat) {
        let wantShown = target > 0
        if wantShown == shown && anim == nil && primary.level == target { return }
        shown = wantShown
        anim?.stop()
        anim = nil

        let layer = primary, from = layer.level
        animate(speed.fade * Double(abs(target - from)), step: { e in
            layer.setLevel(from + (target - from) * e)
        }, done: { [weak self] in
            guard let self, !self.shown else { return }
            self.primary.orderOut()
        })
    }

    private let debugOn = UserDefaults.standard.bool(forKey: "debugLog")
    private let debugStart = CACurrentMediaTime()
    private func debug(_ m: @autoclosure () -> String) {
        guard debugOn else { return }
        let line = String(format: "%8.3f ", CACurrentMediaTime() - debugStart) + m() + "\n"
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Blinders.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func finishAnimation() {
        let a = anim
        anim = nil
        a?.finish()
    }

    /// Ease-in-out on the main run loop's common mode, so it keeps going while a menu is open.
    private func animate(_ duration: Double,
                         step: @escaping (CGFloat) -> Void, done: @escaping () -> Void) {
        guard duration > 0.01 else { step(1); done(); return }
        let start = CACurrentMediaTime()
        var over = false
        let complete = { if !over { over = true; ScreenUpdates.atomically { step(1) }; done() } }
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] t in
            let p = min(1, (CACurrentMediaTime() - start) / duration)
            if p >= 1 {
                t.invalidate()
                self?.anim = nil
                complete()
            } else {
                let eased = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
                ScreenUpdates.atomically { step(CGFloat(eased)) }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        anim = Animation(stop: { t.invalidate(); over = true },
                         finish: { t.invalidate(); complete() })
    }
}
