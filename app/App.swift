import AppKit
import SwiftUI

// Teleprompter (Mantra): the conductor of Marko's voice rig for the Instagram reels (repo TELEPROMPTER, private twin
// TELEPROMPTER_PRIVATE). Marko, 29.11.2026: "we have now three magnets, three user interfaces: Blue Cat, recording, and
// teleprompter. I'm reading the text." It opens an episode of ~/Developer/MANTRA_ISHVARA_VIDEO_REELS, shows its spoken
// lines large and lit, plays the guide voice before a take (never during it), starts and stops Sound Recorder (Mantra)
// through its door, files each take under takes/<episode>/ with TAKES.txt, and holds PatchWork and the recorder at its
// sides with the magnet (MANTRA_MANIFEST kits/snap-companion). A standard window; its X quits the app.

let VERSION = 20
let APP_NAME = "Teleprompter (Mantra)"

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let d = AppDelegate()
        app.delegate = d
        app.setActivationPolicy(.regular)
        app.run()
    }

    var window: NSWindow!

    /// v20: a double-clicked .TEL (Finder, `open`): the project opens here
    func application(_ app: NSApplication, open urls: [URL]) {
        guard let u = urls.first(where: { $0.pathExtension.lowercased() == "tel" }) else { return }
        Rig.shared.openProject(u.path)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        menu()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 760),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = APP_NAME
        w.minSize = NSSize(width: 440, height: 520)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: PrompterView().environmentObject(Rig.shared))
        if !w.setFrameUsingName("teleprompter.main") { place(w) }
        w.setFrameAutosaveName("teleprompter.main")
        window = w
        Rig.shared.attach(window: w)
        Api.shared.start()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in (self?.key(e) ?? false) ? nil : e }
        w.makeKeyAndOrderFront(nil)
        Updater.checkAtStart()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ n: Notification) {
        if Rig.shared.phase == .recording { _ = Door.callSync("record.stop", [:]) }
        Rig.shared.remoteStop(sync: true)          // v10: Sound Recorder leaves remote mode (its own record key works again)
    }

    /// first start: the middle of the Mac's own screen (the BenQ is Marko's working screen), room left and right for the magnets
    private func place(_ w: NSWindow) {
        let builtIn = NSScreen.screens.first { s in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(id) != 0
        }
        guard let s = (builtIn ?? NSScreen.main)?.visibleFrame else { w.center(); return }
        let h = min(760, s.height - 40), wd = min(600, s.width - 40)
        w.setFrame(NSRect(x: s.midX - wd / 2, y: s.maxY - h - 20, width: wd, height: h), display: false)
    }

    /// the keys (v15, Marko 29.11.2026: "Please update our apps to be very keyboard friendly"), no modifier, this window:
    ///   ↓ next sentence and play · ↑ previous sentence and play · ← the sentence again from its beginning
    ///   Space pause / resume (a guide, a take, the clip); while recording: stop and save · R countdown, then record
    ///   L listen to the selected take · A approve it · [ ] the takes of this sentence · Esc stop a countdown; twice: throw a take away
    /// The monitor takes the key before any button, so a clicked button never catches Space or the arrows.
    private func key(_ e: NSEvent) -> Bool {
        guard e.window === window, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if let r = e.window?.firstResponder, r is NSTextView { return false }      // never while text is being typed
        return Self.handle(keyCode: e.keyCode, chars: e.charactersIgnoringModifiers ?? "")
    }

    /// the same keys for the API (POST /key {key}), so they can be checked without a hand on the keyboard
    @discardableResult
    static func handle(keyCode: UInt16, chars: String) -> Bool {
        let r = Rig.shared
        switch keyCode {
        case 49:                                   // Space
            if r.phase == .recording { r.stopRecord() } else if r.phase.isCountdown { r.escape() } else { r.togglePlayPause() }
        case 125: r.step(1)                        // ↓ next sentence (plays)
        case 126: r.step(-1)                       // ↑ previous sentence (plays)
        case 123: r.replayLine()                   // ← from the beginning
        case 53: r.escape()                        // Esc
        default:
            switch chars.lowercased() {
            case "r": r.record()
            case "l": r.listen()
            case "a": r.approve()
            case "[": r.stepTake(-1)
            case "]": r.stepTake(1)
            default: return false
            }
        }
        return true
    }

    private func menu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let m = NSMenu()
        m.addItem(withTitle: "About \(APP_NAME)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = m
        let fileItem = NSMenuItem(); main.addItem(fileItem)
        let f = NSMenu(title: "File")
        func add(_ title: String, _ act: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = [.command]) {
            let i = f.addItem(withTitle: title, action: act, keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.target = self
        }
        add("New Project…", #selector(newProject), "n")
        add("New Project from This Episode…", #selector(newFromEpisode), "n", [.command, .shift])
        add("Open .TEL…", #selector(openTel), "o")
        f.addItem(.separator())
        add("Save", #selector(saveTel), "s")
        add("Collect All and Save", #selector(collectTel), "s", [.command, .shift])
        add("Rescan Project Folder", #selector(rescanTel), "r")
        add("Add File to This Sentence…", #selector(addFile), "i")
        f.addItem(.separator())
        add("Show Project in Finder", #selector(revealTel), "r", [.command, .shift])
        add("Close Project", #selector(closeTel), "w", [.command, .shift])
        fileItem.submenu = f
        let editItem = NSMenuItem(); main.addItem(editItem)
        let ed = NSMenu(title: "Edit")
        ed.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editItem.submenu = ed
        NSApp.mainMenu = main
    }

    @objc private func newProject() { Rig.shared.askNewProject(fromEpisode: false) }
    @objc private func newFromEpisode() { Rig.shared.askNewProject(fromEpisode: true) }
    @objc private func openTel() { Rig.shared.askOpenProject() }
    @objc private func saveTel() { Rig.shared.saveProject() }
    @objc private func collectTel() { Rig.shared.collectAll() }
    @objc private func rescanTel() { Rig.shared.rescanProject() }
    @objc private func addFile() { Rig.shared.askAddFile() }
    @objc private func revealTel() { Rig.shared.revealProject() }
    @objc private func closeTel() { Rig.shared.closeProject() }

    @objc private func checkUpdates() { Updater.checkAtStart(delay: 0, manual: true) }
}
