import AppKit
import SwiftUI

// Teleprompter (Mantra): the conductor of Marko's voice rig for the Instagram reels (repo TELEPROMPTER, private twin
// TELEPROMPTER_PRIVATE). Marko, 29.11.2026: "we have now three magnets, three user interfaces: Blue Cat, recording, and
// teleprompter. I'm reading the text." It opens an episode of ~/Developer/MANTRA_ISHVARA_VIDEO_REELS, shows its spoken
// lines large and lit, plays the guide voice before a take (never during it), starts and stops Sound Recorder (Mantra)
// through its door, files each take under takes/<episode>/ with TAKES.txt, and holds PatchWork and the recorder at its
// sides with the magnet (MANTRA_MANIFEST kits/snap-companion). A standard window; its X quits the app.

let VERSION = 11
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

    /// the keys (tutorials.md): Space play / stop (and stops a take: "When I'm done, I just press the space bar and we save the
    /// file"), R record (the countdown), L listen to the take, ← → line, ↑ ↓ episode
    private func key(_ e: NSEvent) -> Bool {
        guard e.window === window, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let r = Rig.shared
        switch e.keyCode {
        case 49:                                   // Space
            if r.phase == .recording { r.stopRecord() } else if r.phase.isCountdown { r.record() } else { r.togglePlayPause() }
        case 123: r.step(-1)
        case 124: r.step(1)
        case 126: r.episodeStep(1)
        case 125: r.episodeStep(-1)
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "r": r.record()
            case "l": r.listen()
            case "a": r.approve()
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
        let editItem = NSMenuItem(); main.addItem(editItem)
        let ed = NSMenu(title: "Edit")
        ed.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editItem.submenu = ed
        NSApp.mainMenu = main
    }

    @objc private func checkUpdates() { Updater.checkAtStart(delay: 0, manual: true) }
}
