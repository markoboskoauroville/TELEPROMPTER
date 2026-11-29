import AppKit
import ApplicationServices

// SnapCompanion: THE MAGNET. One shared module (MANTRA_MANIFEST kits/snap-companion), copied unchanged into every app
// that sticks another app's window to its own. Made 29.11.2026 for Teleprompter (Mantra) from Webcam Recorder (Mantra)'s
// Snap.swift (SnapRemote, v15-v28, 21-25.11.2026: Sony Imaging Edge Remote), generalised to any app and any side.
// Webcam Recorder switches to this file in its next version (no sweep).
//
// Marko, 21.11.2026: "It snaps it and they are together as one piece and if I resize any of them both are resizing. If I
// click snap and the remote is not open, the application opens it." Marko, 29.11.2026: "like we have in our application,
// the webcam recorder ... sticking other applications: they work as a team, but they are together as one part of the
// interface ... three magnets".
//
// How: our window and the companion's main window sit side by side, top edges level, no gap, the same height where the
// companion accepts it. The companion is another process, so it is read and set through the Accessibility API
// (AXUIElement) and watched with an AXObserver; ours through NSWindow notifications. AX coordinates start top-left of the
// main screen, AppKit's bottom-left: `flip` turns one into the other. Frames we set ourselves are remembered (`expected*`)
// so their echo notifications are ignored. Several companions on one window: one SnapCompanion each; when one moves us,
// the others follow through our own didMove notification.
//
// Use:
//   let patch = SnapCompanion(window: w, app: .init(bundleID: "com.bluecataudio.blue-cat-s-patchwork",
//                             path: "/Applications/Blue Cat's PatchWork.app", name: "Blue Cat's PatchWork"), side: .left,
//                             key: "snap.patchwork", tell: { status.text = $0 ?? "" }, changed: { ... })
//   patch.toggle()  /  patch.snap()  /  patch.unsnap()  /  patch.restore()   (restore never opens the other app)
// Needs Accessibility for the host app (the first snap asks; the text says where to switch it on).
final class SnapCompanion {
    struct App { let bundleID: String; let path: String; let name: String }
    enum Side { case left, right }

    let app: App
    let side: Side
    private let window: NSWindow
    private let key: String                     // UserDefaults key: snapped at quit = snapped again at start
    private let tell: (String?) -> Void         // a short status text for the host (nil = clear what we said)
    private let changed: () -> Void             // the host's button follows `isSnapped`
    private(set) var isSnapped = false
    private var running: NSRunningApplication?
    private var other: AXUIElement?
    private var observer: AXObserver?
    private var expectedOurs: NSRect?
    private var expectedOther: NSRect?
    private var opening = false
    private var said = false

    init(window: NSWindow, app: App, side: Side, key: String, tell: @escaping (String?) -> Void, changed: @escaping () -> Void) {
        self.window = window; self.app = app; self.side = side; self.key = key; self.tell = tell; self.changed = changed
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(oursChanged), name: NSWindow.didMoveNotification, object: window)
        nc.addObserver(self, selector: #selector(oursChanged), name: NSWindow.didResizeNotification, object: window)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(appTerminated(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    private func say(_ t: String) { said = true; tell(t) }
    private func unsay() { if said { tell(nil) }; said = false }

    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: app.path) }

    // MARK: the button

    func toggle() { isSnapped ? unsnap() : snap() }

    /// snapped at quit and the other app still open = snapped again (never opens the other app by itself)
    func restore() {
        guard UserDefaults.standard.bool(forKey: key), !isSnapped, AXIsProcessTrusted(), let w = findWindow() else { return }
        attach(w)
    }

    func snap() {
        guard !isSnapped, !opening else { return }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else {
            say("The magnets need Accessibility: System Settings → Privacy & Security → Accessibility → switch on \(APP_NAME), then press MAGNETS again.")
            return
        }
        if let w = findWindow() { attach(w); return }
        guard isInstalled else { say("\(app.name) is not installed (\(app.path))."); return }
        opening = true
        say("Opening \(app.name)…")
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: cfg) { [weak self] _, err in
            DispatchQueue.main.async {
                guard let self else { return }
                if let err { self.opening = false; self.say("\(self.app.name) did not open: \(err.localizedDescription)"); return }
                self.waitForWindow(tries: 60)
            }
        }
    }

    private func waitForWindow(tries: Int) {
        if let w = findWindow() { opening = false; attach(w); return }
        if tries <= 0 { opening = false; say("\(app.name) is open but shows no window."); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.waitForWindow(tries: tries - 1) }
    }

    func unsnap() {
        unsay()
        detach(); running = nil
        isSnapped = false
        UserDefaults.standard.set(false, forKey: key)
        changed()
    }

    // MARK: finding and holding the other window

    private func findWindow() -> AXUIElement? {
        guard let a = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first else { return nil }
        let el = AXUIElementCreateApplication(a.processIdentifier)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else { return nil }
        // the main window: a standard window with a size (never a dialog or a plug-in's extra window)
        let std = wins.filter { w in
            var sub: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &sub)
            return (sub as? String) == (kAXStandardWindowSubrole as String) && axFrame(w) != nil
        }
        running = a
        return std.max { (axFrame($0).map { $0.width * $0.height } ?? 0) < (axFrame($1).map { $0.width * $0.height } ?? 0) }
    }

    private func detach() {
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observer = nil; other = nil
        expectedOurs = nil; expectedOther = nil
    }

    /// the other app swapped its window (or closed it): stay snapped and follow the new one
    private func otherWindowGone() {
        guard isSnapped else { return }
        detach()
        follow(tries: 60)
    }
    private func follow(tries: Int) {
        guard isSnapped else { return }
        if let w = findWindow() { attach(w); return }
        if tries <= 0 || running?.isTerminated == true { unsnap(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.follow(tries: tries - 1) }
    }

    private func attach(_ w: AXUIElement) {
        detach()
        other = w
        guard let a = running, otherRect() != nil else { say("\(app.name)'s window cannot be read."); return }
        unsay()
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, _, note, refcon in
            guard let refcon else { return }
            let me = Unmanaged<SnapCompanion>.fromOpaque(refcon).takeUnretainedValue()
            if (note as String) == (kAXUIElementDestroyedNotification as String) { me.otherWindowGone() } else { me.otherChanged() }
        }
        if AXObserverCreate(a.processIdentifier, cb, &obs) == .success, let obs {
            let me = Unmanaged.passUnretained(self).toOpaque()
            for n in [kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification] {
                AXObserverAddNotification(obs, w, n as CFString, me)
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
            observer = obs
        }
        isSnapped = true
        UserDefaults.standard.set(true, forKey: key)
        changed()
        placeOther()                                     // our window leads the first time
    }

    // MARK: one piece

    private var screenH: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    private func flip(_ r: CGRect) -> NSRect { NSRect(x: r.minX, y: screenH - r.maxY, width: r.width, height: r.height) }
    private func axFrame(_ w: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success,
              let pv = p, let sv = s else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(pv as! AXValue, .cgPoint, &pt), AXValueGetValue(sv as! AXValue, .cgSize, &sz), sz.width > 0 else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    /// the other window's frame in AppKit coordinates (nil when not snapped)
    func otherRect() -> NSRect? { other.flatMap { axFrame($0) }.map(flip) }
    private func setOther(_ r: NSRect) {
        guard let w = other else { return }
        var pt = CGPoint(x: r.minX, y: screenH - r.maxY), sz = r.size
        expectedOther = r
        if let s = AXValueCreate(.cgSize, &sz) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &pt) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p) }
        if let actual = otherRect() { expectedOther = actual }
    }
    private func setOurs(_ r: NSRect) {
        expectedOurs = r
        window.setFrame(r, display: true)
        expectedOurs = window.frame
    }
    private func near(_ a: NSRect, _ b: NSRect?) -> Bool {
        guard let b else { return false }
        return abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    /// our window leads: the other gets our height, our top edge, and sits against our side
    private func placeOther() {
        guard isSnapped, let cur = otherRect() else { return }
        let o = window.frame
        var r = NSRect(x: 0, y: o.minY, width: cur.width, height: o.height)
        r.origin.x = side == .right ? o.maxX : o.minX - r.width
        setOther(r)
        // the other app may refuse that height (a fixed or limited window): top edges level, its own height kept
        if let got = otherRect(), abs(got.height - o.height) > 1 || abs(got.maxY - o.maxY) > 1 {
            var fix = got; fix.origin.y = o.maxY - got.height
            fix.origin.x = side == .right ? o.maxX : o.minX - got.width
            setOther(fix)
        }
    }

    /// the other leads: we sit against its side with our top edge on its top edge (our height stays ours)
    private func placeOurs() {
        guard isSnapped, let r = otherRect() else { return }
        var o = window.frame
        o.origin.y = r.maxY - o.height
        o.origin.x = side == .right ? r.minX - o.width : r.maxX
        setOurs(o)
    }

    @objc private func oursChanged() {
        guard isSnapped, !window.styleMask.contains(.fullScreen) else { return }
        if near(window.frame, expectedOurs) { return }
        expectedOurs = nil
        placeOther()
    }

    private func otherChanged() {
        guard isSnapped, let r = otherRect() else { return }
        if near(r, expectedOther) { return }
        expectedOther = nil
        if window.styleMask.contains(.fullScreen) { return }
        placeOurs()
    }

    @objc private func appTerminated(_ n: Notification) {
        guard let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, a.bundleIdentifier == app.bundleID else { return }
        opening = false
        if isSnapped { unsnap(); UserDefaults.standard.set(true, forKey: key) } else { unsay() }   // remembered: snaps again when it is back
    }
}
