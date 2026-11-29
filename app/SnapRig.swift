import AppKit
import ApplicationServices

// SnapRig: FREE MAGNETS between one host window (ours) and other apps' main windows. MANTRA_MANIFEST kits/snap-companion,
// the one shared module (with SnapGeometry.swift); copy both unchanged. 29.11.2026, from Webcam Recorder's Snap.swift
// (SnapRemote, Sony Imaging Edge Remote), which switches to this kit in its next version.
//
// Marko, 29.11.2026: "When I'm moving my windows around, they are snapping and magneting to any edge. This is kind of
// attach, detach magnet. It's free. It's not fixed."
//
// - Any window dragged within SnapGeometry.threshold of an edge of another (left, right, top, bottom) snaps flush to it
//   and stays attached; dragged further away it is free. Attached windows move with the host (and with their parent).
// - The arrangement (the links) is remembered per screen layout and placed again at the next start; until he arranges it
//   himself, or after `defaultArrangement()`, the host's default (SnapGeometry.defaultArrangement) applies.
// - The magnet on / off (`toggle`) never asks for a permission: the host app shows ACCESSIBILITY in yellow while it is
//   missing (kits/permissions). Without Accessibility nothing here moves another app's window.
// Other apps' windows are read and set through the Accessibility API (AXUIElement, top-left coordinates of the main
// screen; `flip` converts) and watched with an AXObserver; ours through NSWindow notifications.
final class SnapRig {
    struct App {
        let id: String
        let bundleID: String
        let path: String
        let name: String
        let minSize: CGSize?          // the smallest it accepts (its own window minimum), nil = cannot be resized
    }
    static let host = "host"

    let apps: [App]
    private let window: NSWindow
    private let key: String
    private let tell: (String?) -> Void
    private let changed: () -> Void
    private(set) var on: Bool
    private var els: [String: AXUIElement] = [:]
    private var observers: [String: AXObserver] = [:]
    private var links: [SnapLink] = []
    private var expected: [String: CGRect] = [:]
    private var expectedHost: CGRect?
    private var pending: [String: DispatchWorkItem] = [:]
    private var opening: Set<String> = []

    init(window: NSWindow, apps: [App], key: String, tell: @escaping (String?) -> Void, changed: @escaping () -> Void) {
        self.window = window; self.apps = apps; self.key = key; self.tell = tell; self.changed = changed
        on = UserDefaults.standard.object(forKey: key + ".on") as? Bool ?? true
        links = loadLinks() ?? []
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(hostChanged), name: NSWindow.didMoveNotification, object: window)
        nc.addObserver(self, selector: #selector(hostChanged), name: NSWindow.didResizeNotification, object: window)
        nc.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appTerminated(_:)),
                                                          name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    var trusted: Bool { AXIsProcessTrusted() }
    /// the ids of the windows attached to the host now
    var attached: [String] { Array(SnapGeometry.group(Self.host, links).subtracting([Self.host])).filter { els[$0] != nil }.sorted() }
    func isAttached(_ id: String) -> Bool { attached.contains(id) }

    // MARK: on / off, start, default

    func toggle() {
        on.toggle()
        UserDefaults.standard.set(on, forKey: key + ".on")
        if on { start(openMissing: true) } else { stop() }
        changed()
    }

    /// at launch: hold the windows that are already open, in the remembered arrangement (never opens an app by itself)
    func restore() { if on { start(openMissing: false) } }

    func start(openMissing: Bool) {
        guard on else { return }
        guard trusted else { tell("The magnets wait for ACCESSIBILITY (the yellow word at the top)."); changed(); return }
        for a in apps {
            if let w = findWindow(a) { hold(a, w) }
            else if openMissing { open(a) }
        }
        arrange()
        changed()
    }

    func stop() {
        for (_, o) in observers { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observers = [:]; els = [:]; expected = [:]
        tell(nil); changed()
    }

    /// back to the host's default arrangement (forgets what he arranged on this screen layout)
    func defaultArrangement() {
        UserDefaults.standard.removeObject(forKey: layoutKey)
        links = []
        if on && trusted { start(openMissing: true) }
        applyDefault()
    }

    // MARK: bring a companion to the front (works with the magnet on or off)

    /// Marko, 29.11.2026: "give me buttons to call these windows ... If they are lost somewhere, I can just bring them to
    /// the front." Not running: started. Running without a window: reopened (the Dock's reopen), which shows its window.
    /// Its window off every screen, or on another display than ours: put back beside ours (its remembered slot, else the
    /// default one). Then raised and its app activated. Returns what it did, in words.
    @discardableResult
    func bringToFront(_ id: String, done: ((String) -> Void)? = nil) -> String {
        guard let a = apps.first(where: { $0.id == id }) else { return "no such companion" }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).first
        if running == nil || findWindow(a) == nil || !trusted {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: a.path), configuration: cfg) { [weak self] _, _ in
                DispatchQueue.main.async { self?.afterOpen(a, tries: 20, done: done) }
            }
            return running == nil ? "starting \(a.name)" : "reopening \(a.name)'s window"
        }
        let said = raise(a)
        done?(said)
        return said
    }

    private func afterOpen(_ a: App, tries: Int, done: ((String) -> Void)?) {
        if trusted, findWindow(a) != nil { done?(raise(a)); return }
        if !trusted { done?("\(a.name) opened (without Accessibility it cannot be placed)"); return }
        guard tries > 0 else { done?("\(a.name) is open but shows no window"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.afterOpen(a, tries: tries - 1, done: done) }
    }

    private func raise(_ a: App) -> String {
        guard let w = findWindow(a) else { return "\(a.name) shows no window" }
        if els[a.id] == nil { hold(a, w) } else { els[a.id] = w }
        var moved = false
        if let f = otherRect(w) {
            let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersection(f).width > 80 && $0.visibleFrame.intersection(f).height > 40 }
            let ourScreen = window.screen ?? NSScreen.main
            let sameScreen = ourScreen.map { s in s.frame.contains(CGPoint(x: f.midX, y: f.midY)) } ?? true
            if !onScreen || !sameScreen, let slot = slot(for: a.id, size: f.size) {
                setOther(a.id, w, slot)
                if let g = otherRect(w) { moved = abs(g.minX - f.minX) > 2 || abs(g.minY - f.minY) > 2 }   // say "brought back" only when it moved
            }
        }
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).first?.activate()
        return moved ? "\(a.name) brought back beside the teleprompter and to the front" : "\(a.name) to the front"
    }

    /// where a companion belongs: its remembered link, else its place in the default arrangement (its own size kept)
    private func slot(for id: String, size: CGSize) -> NSRect? {
        if links.contains(where: { $0.child == id }), SnapGeometry.group(Self.host, links).contains(id) {
            var sizes: [String: CGSize] = [id: size]
            for (k, e) in els where k != id { if let f = otherRect(e) { sizes[k] = f.size } }
            if let r = SnapGeometry.place(root: Self.host, frame: window.frame, sizes: sizes, links: links)[id] { return r }
        }
        guard apps.count >= 2 else { return nil }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        func win(_ a: App) -> SnapWin {
            let s = a.id == id ? size : (els[a.id].flatMap { otherRect($0)?.size } ?? a.minSize ?? CGSize(width: 600, height: 480))
            return SnapWin(size: s, min: a.minSize ?? s, resizable: a.minSize != nil)
        }
        let r = SnapGeometry.defaultArrangement(visible: visible, host: SnapWin(size: window.frame.size, min: window.minSize),
                                                top: win(apps[0]), bottom: win(apps[1]), ids: (Self.host, apps[0].id, apps[1].id))
        guard let f = r.frames[id] else { return nil }
        // the default arrangement may move the host: keep ours where it is and shift the slot with it
        let dx = window.frame.minX - (r.frames[Self.host]?.minX ?? window.frame.minX)
        let dy = window.frame.maxY - (r.frames[Self.host]?.maxY ?? window.frame.maxY)
        var out = NSRect(x: f.minX + dx, y: f.maxY + dy - size.height, width: size.width, height: size.height)
        if !visible.contains(out) {                         // never off the screen
            out.origin.x = min(max(visible.minX, out.minX), visible.maxX - out.width)
            out.origin.y = min(max(visible.minY, out.minY), visible.maxY - out.height)
        }
        return out
    }

    /// what the API and the buttons report: is the companion running, has it a window, where, and is it on a screen
    func state(_ id: String) -> [String: Any] {
        guard let a = apps.first(where: { $0.id == id }) else { return [:] }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).isEmpty
        var out: [String: Any] = ["name": a.name, "running": running, "attached": isAttached(id)]
        if let w = findWindow(a), let f = otherRect(w) {
            out["window"] = [Int(f.minX), Int(f.minY), Int(f.width), Int(f.height)]
            out["on_screen"] = NSScreen.screens.contains { $0.visibleFrame.intersects(f) }
            out["front"] = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == a.bundleID
        } else { out["window"] = NSNull() }
        return out
    }

    // MARK: the windows

    private func open(_ a: App) {
        guard FileManager.default.fileExists(atPath: a.path), !opening.contains(a.id) else { return }
        opening.insert(a.id)
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: a.path), configuration: cfg) { [weak self] _, _ in
            DispatchQueue.main.async { self?.waitForWindow(a, tries: 60) }
        }
    }

    private func waitForWindow(_ a: App, tries: Int) {
        if let w = findWindow(a) { opening.remove(a.id); hold(a, w); arrange(); changed(); return }
        guard tries > 0 else { opening.remove(a.id); tell("\(a.name) shows no window."); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.waitForWindow(a, tries: tries - 1) }
    }

    private func findWindow(_ a: App) -> AXUIElement? {
        guard trusted, let app = NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).first else { return nil }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &ref) == .success, let wins = ref as? [AXUIElement] else { return nil }
        let std = wins.filter { w in
            var sub: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &sub)
            return (sub as? String) == (kAXStandardWindowSubrole as String) && axFrame(w) != nil
        }
        // 29.11.2026: the app's own main window (titled with the app's name), never a plug-in's extra window such as
        // PatchWork's "PRE 2 - Master Plan v1.5 (AU)", which was bigger and had been chosen by size; else the largest
        let named = std.first { w in
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return (t as? String) == app.localizedName || (t as? String) == a.name
        }
        return named ?? std.max { (axFrame($0).map { $0.width * $0.height } ?? 0) < (axFrame($1).map { $0.width * $0.height } ?? 0) }
    }

    private func hold(_ a: App, _ w: AXUIElement) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).first else { return }
        if let o = observers[a.id] { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        els[a.id] = w
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, el, note, refcon in
            guard let refcon else { return }
            let me = Unmanaged<SnapRig>.fromOpaque(refcon).takeUnretainedValue()
            me.otherChanged(el, note as String)
        }
        if AXObserverCreate(app.processIdentifier, cb, &obs) == .success, let obs {
            let me = Unmanaged.passUnretained(self).toOpaque()
            for n in [kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification] { AXObserverAddNotification(obs, w, n as CFString, me) }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
            observers[a.id] = obs
        }
    }

    // MARK: arranging

    /// the remembered links of this screen layout, or the default when there are none
    private func arrange() {
        guard on, trusted else { return }
        if let saved = loadLinks(), !saved.isEmpty { links = saved; placeGroup() } else { applyDefault() }
    }

    private func applyDefault() {
        guard let rec = apps.first, apps.count >= 2, let rw = els[rec.id], let pw = els[apps[1].id],
              let rf = otherRect(rw), let pf = otherRect(pw) else { return }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let r = SnapGeometry.defaultArrangement(
            visible: visible,
            host: SnapWin(size: window.frame.size, min: window.minSize),
            top: SnapWin(size: rf.size, min: rec.minSize ?? rf.size, resizable: rec.minSize != nil),
            bottom: SnapWin(size: pf.size, min: apps[1].minSize ?? pf.size, resizable: apps[1].minSize != nil),
            ids: (Self.host, rec.id, apps[1].id))
        links = r.links
        if let h = r.frames[Self.host] { setHost(h) }
        for (id, f) in r.frames where id != Self.host { if let w = els[id] { setOther(id, w, f) } }
        placeGroup()                                         // again from the sizes the windows really took
        tell(r.fits ? nil : r.note)
        saveLinks()
    }

    /// every attached window placed from the host's frame, with the sizes the windows have now
    private func placeGroup() {
        var sizes: [String: CGSize] = [:]
        for (id, w) in els { if let f = otherRect(w) { sizes[id] = f.size } }
        let f = SnapGeometry.place(root: Self.host, frame: window.frame, sizes: sizes, links: links)
        for (id, r) in f where id != Self.host { if let w = els[id] { setOther(id, w, r) } }
    }

    private func placeSubtree(of id: String) {
        guard let w = els[id], let rf = otherRect(w) else { return }
        var sizes: [String: CGSize] = [:]
        for (k, e) in els { if let f = otherRect(e) { sizes[k] = f.size } }
        let f = SnapGeometry.place(root: id, frame: rf, sizes: sizes, links: links)
        for (k, r) in f where k != id { if let e = els[k] { setOther(k, e, r) } }
    }

    @objc private func hostChanged() {
        guard on, trusted, !window.styleMask.contains(.fullScreen) else { return }
        if let e = expectedHost, near(window.frame, e) { return }
        expectedHost = nil
        placeGroup()
    }

    @objc private func screensChanged() { guard on, trusted else { return }; links = loadLinks() ?? links; placeGroup() }

    private func otherChanged(_ el: AXUIElement, _ note: String) {
        guard let id = els.first(where: { CFEqual($0.value, el) })?.key else { return }
        if note == (kAXUIElementDestroyedNotification as String) {
            els[id] = nil
            if let a = apps.first(where: { $0.id == id }) { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                if let w = self?.findWindow(a) { self?.hold(a, w); self?.placeGroup() } } }
            return
        }
        guard let f = otherRect(el) else { return }
        if let e = expected[id], near(f, e) { return }
        expected[id] = nil
        // he is dragging it: decide when it has come to rest
        pending[id]?.cancel()
        let job = DispatchWorkItem { [weak self] in self?.settled(id) }
        pending[id] = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: job)
    }

    /// a window he moved came to rest: near an edge = attached there, else free; its own attached windows follow it
    private func settled(_ id: String) {
        guard let w = els[id], let f = otherRect(w) else { return }
        let sub = SnapGeometry.group(id, links)
        var others: [String: CGRect] = [Self.host: window.frame]
        for (k, e) in els where !sub.contains(k) { if let r = otherRect(e) { others[k] = r } }
        if let hit = SnapGeometry.snap(id, frame: f, to: others) {
            links = SnapGeometry.relink(links, hit.1)
            setOther(id, w, hit.0)
        } else {
            links = SnapGeometry.unlink(links, child: id)
        }
        placeSubtree(of: id)
        saveLinks()
        changed()
    }

    @objc private func appTerminated(_ n: Notification) {
        guard let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let app = apps.first(where: { $0.bundleID == a.bundleIdentifier }) else { return }
        if let o = observers[app.id] { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observers[app.id] = nil; els[app.id] = nil
        changed()
    }

    // MARK: remembered per screen layout

    private var layoutKey: String {
        key + ".links." + NSScreen.screens.map { s in let f = s.frame; return "\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))" }.joined(separator: ";")
    }
    private func saveLinks() { if let d = try? JSONEncoder().encode(links) { UserDefaults.standard.set(d, forKey: layoutKey) } }
    private func loadLinks() -> [SnapLink]? {
        guard let d = UserDefaults.standard.data(forKey: layoutKey) else { return nil }
        return try? JSONDecoder().decode([SnapLink].self, from: d)
    }

    // MARK: AX frames

    private var screenH: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    private func flip(_ r: CGRect) -> NSRect { NSRect(x: r.minX, y: screenH - r.maxY, width: r.width, height: r.height) }
    private func axFrame(_ w: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s) == .success, let pv = p, let sv = s else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(pv as! AXValue, .cgPoint, &pt), AXValueGetValue(sv as! AXValue, .cgSize, &sz), sz.width > 0 else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    private func otherRect(_ w: AXUIElement) -> NSRect? { axFrame(w).map(flip) }
    private func setOther(_ id: String, _ w: AXUIElement, _ r: NSRect) {
        if let cur = otherRect(w), near(cur, r) { return }
        var pt = CGPoint(x: r.minX, y: screenH - r.maxY), sz = r.size
        expected[id] = r
        if let cur = otherRect(w), abs(cur.width - r.width) > 1 || abs(cur.height - r.height) > 1,
           let s = AXValueCreate(.cgSize, &sz) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &pt) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p) }
        if let got = otherRect(w) { expected[id] = got }
    }
    private func setHost(_ r: NSRect) {
        expectedHost = r
        window.setFrame(r, display: true)
        expectedHost = window.frame
    }
    private func near(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }
}
