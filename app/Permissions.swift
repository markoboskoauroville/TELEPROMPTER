import AppKit
import ApplicationServices
import AVFoundation
import IOKit.hid

// Permissions: the check and the open of modules/swift-apps.md ("PERMISSIONS at the top right while one is missing",
// 30.10.2026, and "Permissions: every kind, checked at every run, one amber button each", 10.11.2026), as ONE file to copy
// (MANTRA_MANIFEST kits/permissions, 29.11.2026; first used by Teleprompter (Mantra) v6).
//
// Marko, 29.11.2026: "Accessibility must be the yellow text. When it's not enabled, in every application we do the same
// thing ... clicking the yellow text, meaning enable it, easy to understand."
//
// Use: set `Permissions.needed` once at launch (e.g. ["Accessibility"]); show one amber word per `Permissions.missing`
// entry, upper-cased (ACCESSIBILITY), amber #E8A33D, monospaced bold, top right; a click calls `Permissions.open(name)`;
// re-read `missing` every 2 s and on every click (AXIsProcessTrusted is live: no relaunch needed). Never at `--login`.
enum Permissions {
    static var needed: [String] = ["Accessibility"]
    static let amber = NSColor(srgbRed: 0xE8 / 255.0, green: 0xA3 / 255.0, blue: 0x3D / 255.0, alpha: 1)

    static func allowed(_ p: String) -> Bool {
        switch p {
        case "Accessibility": return AXIsProcessTrusted()
        case "ScreenCapture": return CGPreflightScreenCaptureAccess()
        case "ListenEvent": return IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted || AXIsProcessTrusted()
        case "Microphone": return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case "Camera": return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        default: return true
        }
    }
    static var missing: [String] { needed.filter { !allowed($0) } }

    /// the word on screen for a permission
    static func word(_ p: String) -> String {
        switch p {
        case "ScreenCapture": return "SCREEN RECORDING"
        case "ListenEvent": return "INPUT MONITORING"
        default: return p.uppercased()
        }
    }

    /// the system's own request first (it puts the app in the list, so he only switches it on), then exactly that pane
    static func open(_ p: String) {
        guard !allowed(p) else { return }
        switch p {
        case "Accessibility": _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        case "ScreenCapture": _ = CGRequestScreenCaptureAccess()
        case "ListenEvent": _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        case "Microphone": AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case "Camera": AVCaptureDevice.requestAccess(for: .video) { _ in }
        default: break
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + p)!)
    }
}
