import AppKit
import Carbon
import SwiftUI

/// Headless checks: `Blinders.app/Contents/MacOS/Blinders --selftest`
enum SelfTest {
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool) {
        print(ok ? "PASS" : "FAIL", name)
        if !ok { failures += 1 }
    }

    /// Simulates a cursor sweeping back and forth `legs` times at 120 Hz.
    private static func fires(amplitude: CGFloat, legSeconds: Double, legs: Int, start: Double = 0,
                              vertical: Bool = false, detector: inout ShakeDetector) -> Int {
        let hz = 120.0
        var count = 0
        var t = start
        for leg in 0..<legs {
            let steps = max(1, Int(legSeconds * hz))
            for i in 1...steps {
                let p = CGFloat(i) / CGFloat(steps)
                let v = leg % 2 == 0 ? 500 + amplitude * p : 500 + amplitude * (1 - p)
                // A little drift on the other axis, like a real hand.
                let drift = CGFloat(i % 7) - 3
                t += 1 / hz
                let hit = vertical ? detector.feed(x: 400 + drift, y: v, t: t)
                                   : detector.feed(x: v, y: 400 + drift, t: t)
                if hit { count += 1 }
            }
        }
        return count
    }

    static func run() -> Int32 {
        var d = ShakeDetector()
        check("fast wide shake fires once", fires(amplitude: 150, legSeconds: 0.1, legs: 6, detector: &d) == 1)

        d = ShakeDetector()
        check("slow back-and-forth does not fire", fires(amplitude: 300, legSeconds: 0.5, legs: 8, detector: &d) == 0)

        d = ShakeDetector()
        check("small fast jitter does not fire", fires(amplitude: 30, legSeconds: 0.05, legs: 12, detector: &d) == 0)

        d = ShakeDetector()
        check("single sweep does not fire", fires(amplitude: 800, legSeconds: 0.3, legs: 1, detector: &d) == 0)

        d = ShakeDetector()
        check("long shake inside cooldown fires once", fires(amplitude: 150, legSeconds: 0.1, legs: 9, detector: &d) == 1)

        d = ShakeDetector()
        _ = fires(amplitude: 150, legSeconds: 0.1, legs: 6, detector: &d)
        check("second shake after cooldown fires again",
              fires(amplitude: 150, legSeconds: 0.1, legs: 6, start: 3, detector: &d) == 1)

        d = ShakeDetector(sensitivity: .high)
        check("High fires on a small shake", fires(amplitude: 30, legSeconds: 0.06, legs: 6, detector: &d) == 1)
        d = ShakeDetector(sensitivity: .medium)
        check("Medium ignores that small shake", fires(amplitude: 30, legSeconds: 0.06, legs: 6, detector: &d) == 0)
        d = ShakeDetector(sensitivity: .medium)
        check("Medium fires on a mid-size shake", fires(amplitude: 60, legSeconds: 0.08, legs: 6, detector: &d) == 1)
        d = ShakeDetector(sensitivity: .low)
        check("Low ignores that mid-size shake", fires(amplitude: 60, legSeconds: 0.08, legs: 6, detector: &d) == 0)
        d = ShakeDetector(sensitivity: .low)
        check("Low fires on a big shake", fires(amplitude: 150, legSeconds: 0.1, legs: 6, detector: &d) == 1)
        d = ShakeDetector(sensitivity: .high)
        check("wide sweeps slower than 0.3 s per leg never fire",
              fires(amplitude: 300, legSeconds: 0.35, legs: 10, detector: &d) == 0)

        d = ShakeDetector()
        check("vertical shake fires once", fires(amplitude: 150, legSeconds: 0.1, legs: 6, vertical: true, detector: &d) == 1)
        d = ShakeDetector()
        check("slow vertical back-and-forth does not fire",
              fires(amplitude: 300, legSeconds: 0.5, legs: 8, vertical: true, detector: &d) == 0)
        d = ShakeDetector()
        _ = fires(amplitude: 150, legSeconds: 0.1, legs: 6, detector: &d)
        check("vertical shake inside horizontal's cooldown does not double-fire",
              fires(amplitude: 150, legSeconds: 0.1, legs: 6, start: 0.65, vertical: true, detector: &d) == 0)

        // Shortcuts
        let ctrlOptB = Shortcut(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | optionKey))
        check("⌃⌥B displays as ⌃⌥B", ctrlOptB.display == "⌃⌥B")
        check("default on/off shortcut is ⌃⌥B", ShortcutSet.defaults[.toggle] == ctrlOptB)
        var set = ShortcutSet.defaults
        let moved = set.assign(ctrlOptB, to: .nextBackground)
        check("a combo in use moves to the new action", moved == .toggle && set[.toggle] == nil && set[.nextBackground] == ctrlOptB)
        if let suite = UserDefaults(suiteName: "com.tannergrandstaff.blinders.selftest") {
            suite.removePersistentDomain(forName: "com.tannergrandstaff.blinders.selftest")
            set.save(to: suite)
            check("shortcuts survive save and load, removals included", ShortcutSet.load(from: suite) == set)
            suite.removePersistentDomain(forName: "com.tannergrandstaff.blinders.selftest")
        }
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                             keyCode: UInt16(code))
        }
        check("Shift alone is refused", key(kVK_ANSI_B, .shift).flatMap(Shortcut.init(event:)) == nil)
        check("a plain letter is refused", key(kVK_ANSI_B, []).flatMap(Shortcut.init(event:)) == nil)
        check("an F-key alone is accepted", key(kVK_F6, []).flatMap(Shortcut.init(event:))?.display == "F6")
        check("⌘⇧L is accepted", key(kVK_ANSI_L, [.command, .shift]).flatMap(Shortcut.init(event:))?.display == "⇧⌘L")
        let odd = Shortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey))
        check("a hotkey registers with macOS", HotKeyCenter.shared.register(id: 99, odd) {})
        HotKeyCenter.shared.unregister(id: 99)

        // Holes for always-visible apps
        let screenRect = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let hole = CGRect(x: 200, y: 100, width: 300, height: 200)
        let pieces = RectMath.subtract(hole, from: [screenRect])
        let area = pieces.reduce(0) { $0 + $1.width * $1.height }
        check("one hole leaves 4 tiles covering the rest exactly",
              pieces.count == 4 && area == screenRect.width * screenRect.height - hole.width * hole.height)
        check("no tile overlaps the hole", pieces.allSatisfy { !$0.intersects(hole) })
        let two = RectMath.subtract([hole, CGRect(x: 400, y: 150, width: 300, height: 300)], from: [screenRect])
        let pairsOverlap = two.indices.contains { i in two.indices.contains { j in i < j && two[i].intersection(two[j]).width > 0 && two[i].intersection(two[j]).height > 0 } }
        check("two overlapping holes leave tiles that don't overlap each other", !pairsOverlap)
        let fakeSnap = WindowSnapshot(windows: [
            .init(id: 1, pid: 10, owner: "Front", visible: true, bounds: CGRect(x: 0, y: 0, width: 500, height: 500)),
            .init(id: 2, pid: 20, owner: "Kept", visible: true, bounds: CGRect(x: 300, y: 0, width: 400, height: 300)),
            .init(id: 3, pid: 30, owner: "Other", visible: true, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800)),
        ])
        let fakeHoles = fakeSnap.holes(below: 1, overlays: []) { $0 == 20 }
        let holeArea = fakeHoles.reduce(0) { $0 + $1.width * $1.height }
        check("a kept window's hole skips the part the front window covers", holeArea == 200 * 300)

        check("SkyLight blur symbols resolve", Blur.isAvailable)
        check("SkyLight screen-update grouping resolves", ScreenUpdates.isAvailable)

        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        print("INFO frontmost pid \(pid) top window \(FrontWindow.topWindow(of: pid).map(String.init) ?? "none")")

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        return failures == 0 ? 0 : 1
    }

    /// Dev aid: renders tint + grain over a sample backdrop, one panel per Grain
    /// setting, at 2x. The SkyLight blur is the compositor's, so it can't appear here.
    static func renderSample(to path: String) -> Int32 {
        let panel = NSSize(width: 300, height: 200)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: panel.width * 3, height: panel.height))
        root.wantsLayer = true
        for (i, g) in Grain.allCases.enumerated() {
            let frame = NSRect(x: CGFloat(i) * panel.width, y: 0, width: panel.width, height: panel.height)
            let backdrop = NSView(frame: frame)
            backdrop.wantsLayer = true
            let gradient = CAGradientLayer()
            gradient.frame = backdrop.bounds
            gradient.colors = [NSColor.systemIndigo.cgColor, NSColor.systemPink.cgColor, NSColor.systemOrange.cgColor]
            gradient.startPoint = CGPoint(x: 0, y: 0)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            backdrop.layer?.addSublayer(gradient)
            let tint = NSView(frame: backdrop.bounds)
            tint.wantsLayer = true
            tint.layer?.backgroundColor = NSColor.black.withAlphaComponent(Strength.medium.tint).cgColor
            backdrop.addSubview(tint)
            let grain = GrainView(frame: backdrop.bounds)
            grain.grain = g
            backdrop.addSubview(grain)
            let label = NSTextField(labelWithString: "Grain: \(g.title)")
            label.textColor = .white
            label.font = .boldSystemFont(ofSize: 15)
            label.frame = NSRect(x: 14, y: 12, width: 200, height: 20)
            backdrop.addSubview(label)
            root.addSubview(backdrop)
        }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width * 2), pixelsHigh: Int(root.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = root.bounds.size
        root.cacheDisplay(in: root.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil else { return 1 }
        print("wrote \(path)")
        return 0
    }

    /// Dev aid: renders the settings window's content to a PNG, light or dark.
    static func renderWindow(to path: String, dark: Bool) -> Int32 {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: SettingsView(model: BlindersModel(live: false)))
        host.frame.size = host.fittingSize
        let w = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 1 }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil else { return 1 }
        print("wrote \(path) \(Int(host.bounds.width))x\(Int(host.bounds.height))")
        return 0
    }
}
