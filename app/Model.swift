import AppKit
import AVFoundation
import CoreAudio

// The rig's state: the episode, its lines, the takes, the guide voice, the recorder and the magnets.
// The episode files are read by the reels repository's own reader (tools/episode_lines.py, the one module for the
// format), the guide takes are made by its tools/guide_voice.py; this app never parses the format itself.

struct Line: Codable, Identifiable, Hashable {
    let id: String
    let shot: Int
    let text: String
    let start: Double?
    let end: Double?
    let target: Double?
    let words: Int
    let mode: String
}

struct Episode: Codable {
    let episode: String
    let title: String
    let series: String
    let file: String
    let lines: [Line]
    let whole_target: Double?
    let whole_words: Int
}

struct EpisodeRef: Codable, Identifiable, Hashable {
    let episode: String
    let title: String
    let series: String
    let file: String
    let lines: Int
    let whole_target: Double?
    var id: String { episode }
}

struct Mark: Codable { let w: String; let s: Double; let e: Double }
struct Guide: Codable { let text: String; let seconds: Double; let words: [Mark] }

struct Take: Identifiable, Hashable {
    let file: String
    let line: String
    let take: Int
    var seconds: Double
    let target: Double?
    var peak: Double?
    var chosen: Bool
    let date: String
    let source: String
    var id: String { file }
}

let WHOLE = "WHOLE"
let PATCHWORK = "patchwork"
let patchApp = SnapCompanion.App(bundleID: "com.bluecataudio.blue-cat-s-patchwork", path: "/Applications/Blue Cat's PatchWork.app", name: "Blue Cat's PatchWork")
let recorderApp = SnapCompanion.App(bundleID: "community.auroville.mantrasoundrecorder", path: "/Applications/Sound Recorder (Mantra).app", name: "Sound Recorder (Mantra)")

final class Rig: ObservableObject {
    static let shared = Rig()

    @Published var repo: String = UserDefaults.standard.string(forKey: "repo") ?? (NSHomeDirectory() + "/Developer/MANTRA_ISHVARA_VIDEO_REELS")
    @Published var episodes: [EpisodeRef] = []
    @Published var episode: Episode?
    @Published var index = 0
    @Published var whole = false
    @Published var takes: [Take] = []
    @Published var guides: [String: Guide] = [:]
    @Published var status = ""
    @Published var recording = false
    @Published var starting = false
    @Published var elapsed: Double = 0
    @Published var guidePlaying = false
    @Published var guideTime: Double = 0
    @Published var playingTake: String?
    @Published var makingGuide = false
    @Published var snapped = false
    @Published var magnetText = ""
    @Published var source: String = UserDefaults.standard.string(forKey: "source") ?? PATCHWORK

    private var player: AVAudioPlayer?
    private var takePlayer: AVAudioPlayer?
    private var tick: Timer?
    private var recStart: Date?
    private var pending: (file: String, line: String, take: Int, target: Double?)?
    private var patch: SnapCompanion?
    private var recorder: SnapCompanion?

    // MARK: the window and the magnets

    func attach(window: NSWindow) {
        let t: (String?) -> Void = { [weak self] s in self?.magnetText = s ?? "" }
        let c: () -> Void = { [weak self] in self?.snapped = (self?.patch?.isSnapped ?? false) || (self?.recorder?.isSnapped ?? false) }
        patch = SnapCompanion(window: window, app: patchApp, side: .left, key: "snap.patchwork", tell: t, changed: c)
        recorder = SnapCompanion(window: window, app: recorderApp, side: .right, key: "snap.recorder", tell: t, changed: c)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.patch?.restore(); self?.recorder?.restore() }
    }

    /// MAGNETS: both snapped, or both free
    func toggleMagnets() {
        if snapped { patch?.unsnap(); recorder?.unsnap() } else { patch?.snap(); recorder?.snap() }
    }
    func magnets(_ on: Bool) { if on != snapped { toggleMagnets() } }
    var magnetState: [String: Any] {
        ["patchwork": patch?.isSnapped ?? false, "recorder": recorder?.isSnapped ?? false,
         "accessibility": AXIsProcessTrusted(), "text": magnetText]
    }

    // MARK: episodes

    var takesDir: String { repo + "/takes/" + (episode?.episode ?? "none") }
    var line: Line? { guard let e = episode, !e.lines.isEmpty else { return nil }; return e.lines[min(max(0, index), e.lines.count - 1)] }
    var lineID: String { whole ? WHOLE : (line?.id ?? "") }
    var target: Double? { whole ? episode?.whole_target : line?.target }

    private func python(_ args: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", repo + "/tools/" + args[0]] + Array(args.dropFirst())
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? d : nil
    }

    func loadEpisodes() {
        DispatchQueue.global().async {
            let d = self.python(["episode_lines.py", "--list", "--json"])
            let list = d.flatMap { try? JSONDecoder().decode([EpisodeRef].self, from: $0) } ?? []
            DispatchQueue.main.async {
                self.episodes = list
                if list.isEmpty { self.status = "No episodes found in \(self.repo) (tools/episode_lines.py)." ; return }
                let last = UserDefaults.standard.string(forKey: "episode") ?? list[0].episode
                self.open(list.first { $0.episode == last }?.episode ?? list[0].episode)
            }
        }
    }

    func open(_ id: String) {
        guard !recording else { return }
        stopGuide(); stopTake()
        DispatchQueue.global().async {
            let d = self.python(["episode_lines.py", "--json", id])
            guard let d, let e = try? JSONDecoder().decode(Episode.self, from: d) else {
                DispatchQueue.main.async { self.status = "Episode \(id) could not be read." }; return }
            DispatchQueue.main.async {
                self.episode = e
                self.index = 0
                UserDefaults.standard.set(id, forKey: "episode")
                self.readTakes(); self.readGuides()
                self.status = "\(e.episode) \(e.title): \(e.lines.count) lines, \(e.whole_words) words" + (e.whole_target.map { String(format: ", %.1f s spoken", $0) } ?? "")
            }
        }
    }

    func step(_ d: Int) {
        guard !recording, let e = episode, !e.lines.isEmpty else { return }
        stopGuide()
        index = min(max(0, index + d), e.lines.count - 1)
    }
    func select(_ i: Int) { guard !recording else { return }; stopGuide(); whole = false; index = i }
    func episodeStep(_ d: Int) {
        guard !recording, let e = episode, let i = episodes.firstIndex(where: { $0.episode == e.episode }) else { return }
        let j = min(max(0, i + d), episodes.count - 1)
        if j != i { open(episodes[j].episode) }
    }

    // MARK: the guide voice

    func guidePath(_ id: String) -> String { takesDir + "/guide/\(episode?.episode ?? "")_\(id)" }

    func readGuides() {
        var g: [String: Guide] = [:]
        for l in episode?.lines ?? [] {
            if let d = FileManager.default.contents(atPath: guidePath(l.id) + ".json"), let x = try? JSONDecoder().decode(Guide.self, from: d),
               FileManager.default.fileExists(atPath: guidePath(l.id) + ".wav") { g[l.id] = x }
        }
        guides = g
    }

    var hasGuide: Bool { whole ? !(episode?.lines.isEmpty ?? true) && (episode?.lines.allSatisfy { guides[$0.id] != nil } ?? false) : guides[lineID] != nil }

    /// Space: the guide of this line (or the next missing line made first); never while recording
    func toggleGuide() {
        guard !recording else { return }
        if guidePlaying { stopGuide(); return }
        if whole { status = "The guide plays line by line: choose a line (LINE) to hear it."; return }
        guard let l = line else { return }
        guard guides[l.id] != nil else { makeGuide(); return }
        stopTake()
        guard let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: guidePath(l.id) + ".wav")) else { status = "The guide take cannot be played."; return }
        player = p; p.play(); guidePlaying = true; guideTime = 0
        startTick()
    }
    func stopGuide() { player?.stop(); player = nil; if guidePlaying { guidePlaying = false; guideTime = 0 } }

    func makeGuide() {
        guard let e = episode, !makingGuide else { return }
        makingGuide = true
        status = "Making the guide voice for \(e.episode) (Speechify, wyatt_32)…"
        DispatchQueue.global().async {
            let ok = self.python(["guide_voice.py", e.episode]) != nil
            DispatchQueue.main.async {
                self.makingGuide = false
                self.readGuides()
                self.status = ok ? "Guide voice ready: Space plays it." : "The guide voice could not be made (tools/guide_voice.py)."
            }
        }
    }

    // MARK: the highlight (MA Reader's: the sentence yellow, the word red)

    /// the word of the current line being said now: by the guide's word marks (playing, or as the pace light while
    /// recording), else by the even pace of the shot; nil = no word lit
    func litWord(for l: Line) -> Int? {
        let n = l.text.split(separator: " ").count
        guard n > 0 else { return nil }
        var t: Double
        if guidePlaying, !whole, l.id == line?.id { t = guideTime }
        else if recording {
            t = elapsed
            if whole, let first = episode?.lines.first?.start, let s = l.start { t = elapsed - (s - first) }
            else if whole { return nil }
            if !whole && l.id != line?.id { return nil }
        } else { return nil }
        if t < 0 { return nil }
        if let g = guides[l.id], !g.words.isEmpty {
            let ms = t * 1000
            guard let i = g.words.lastIndex(where: { $0.s <= ms }) else { return 0 }
            if ms > (g.words.last?.e ?? 0) + 400 { return nil }
            return g.words.count == n ? i : min(n - 1, Int(Double(i) * Double(n) / Double(g.words.count)))
        }
        let per = (l.target ?? Double(n) * 0.45) / Double(n)
        let i = Int(t / per)
        return i < n ? i : nil
    }

    /// whole-episode take: the line being spoken now by the shot timings
    var wholeLine: String? {
        guard whole, recording, let e = episode, let first = e.lines.first?.start else { return nil }
        return e.lines.last { ($0.start ?? 0) - first <= elapsed }?.id
    }

    // MARK: takes and TAKES.txt

    var takesFile: String { takesDir + "/TAKES.txt" }

    func readTakes() {
        var out: [Take] = []
        if let s = try? String(contentsOfFile: takesFile, encoding: .utf8) {
            for r in s.split(separator: "\n") where !r.hasPrefix("#") && !r.hasPrefix("file\t") {
                let f = r.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard f.count >= 9, let n = Int(f[2]) else { continue }
                out.append(Take(file: f[0], line: f[1], take: n, seconds: Double(f[3]) ?? 0, target: Double(f[4]), peak: Double(f[5]),
                                chosen: f[6] == "yes", date: f[7], source: f[8]))
            }
        }
        takes = out
    }

    func writeTakes() {
        guard let e = episode else { return }
        try? FileManager.default.createDirectory(atPath: takesDir, withIntermediateDirectories: true)
        var s = "# TAKES of \(e.episode) \"\(e.title)\", written by \(APP_NAME). One take per row, tab-separated. chosen = yes is the take\n"
        s += "# tools/voice_swap.py puts on the video. The WAV files stay out of git (.gitignore); this index is committed.\n"
        s += "file\tline\ttake\tseconds\ttarget\tpeak_dbfs\tchosen\tdate\tsource\n"
        for t in takes {
            s += [t.file, t.line, String(t.take), String(format: "%.2f", t.seconds), t.target.map { String(format: "%.2f", $0) } ?? "",
                  t.peak.map { String(format: "%.1f", $0) } ?? "", t.chosen ? "yes" : "no", t.date, t.source].joined(separator: "\t") + "\n"
        }
        try? s.write(toFile: takesFile, atomically: true, encoding: .utf8)
    }

    var lineTakes: [Take] { takes.filter { $0.line == lineID } }

    func choose(_ file: String? = nil) {
        let id = lineID
        guard let pick = file ?? lineTakes.last?.file else { status = "No take of this line yet."; return }
        for i in takes.indices where takes[i].line == id { takes[i].chosen = takes[i].file == pick }
        writeTakes()
        if let t = takes.first(where: { $0.file == pick }) { status = "Chosen: \(id) take \(t.take) (\(String(format: "%.2f", t.seconds)) s)." }
    }

    func playTake(_ t: Take) {
        guard !recording else { return }
        if playingTake == t.file { stopTake(); return }
        stopGuide(); stopTake()
        guard let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: takesDir + "/" + t.file)) else { status = "\(t.file) cannot be played."; return }
        takePlayer = p; p.play(); playingTake = t.file
        startTick()
    }
    func stopTake() { takePlayer?.stop(); takePlayer = nil; playingTake = nil }

    // MARK: recording through Sound Recorder (Mantra)'s door

    func toggleRecord() { recording ? stopRecord() : startRecord() }

    func startRecord(attempt: Int = 0) {
        guard !recording, !starting, let e = episode, line != nil || whole else { return }
        stopGuide(); stopTake()
        if source == PATCHWORK && NSRunningApplication.runningApplications(withBundleIdentifier: patchApp.bundleID).isEmpty {
            status = "Blue Cat's PatchWork is not open: MAGNETS opens it (or choose another source)."; return
        }
        let id = lineID
        let n = (takes.filter { $0.line == id }.map(\.take).max() ?? 0) + 1
        let file = "\(e.episode)_\(id)_t\(String(format: "%02d", n)).wav"
        try? FileManager.default.createDirectory(atPath: takesDir, withIntermediateDirectories: true)
        var args: [String: Any] = ["out": takesDir + "/" + file, "gain_db": 0, "hold_voice": true]
        let fn: String
        if source == PATCHWORK { fn = "record.app"; args["bundle"] = patchApp.bundleID } else { fn = "record.input"; args["device"] = source }
        starting = true
        status = "Starting Sound Recorder…"
        Door.call(fn, args) { r in
            if r == nil, attempt == 0 {
                // the recorder is not open: open it in the background and try once more
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: recorderApp.path), configuration: cfg) { _, _ in }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.starting = false; self.startRecord(attempt: 1) }
                return
            }
            self.starting = false
            guard let r, r["ok"] as? Bool == true else {
                self.status = "Sound Recorder did not start: " + ((r?["message"] as? String) ?? "its door (127.0.0.1:\(Door.port)) does not answer"); return }
            self.pending = (file, id, n, self.target)
            self.recording = true; self.recStart = Date(); self.elapsed = 0
            self.status = "● Recording \(id) take \(n)… R stops."
            self.startTick()
            self.watchRecorder()
        }
    }

    /// v2: the recorder is asked twice a second while a take runs; a take it gave up on (the input did not open, the app
    /// quit) ends here at once with its reason, instead of a red clock that records nothing
    private func watchRecorder() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard self.recording, !self.stopping else { return }
            Door.call("record.status", [:]) { r in
                guard self.recording, !self.stopping else { return }
                let job = r?["job"] as? [String: Any] ?? [:]
                let state = job["state"] as? String ?? ""
                if r == nil || state == "failed" || (state != "recording" && (r?["recording"] as? Bool) != true && self.elapsed > 2) {
                    self.recording = false; self.pending = nil
                    self.status = "The take stopped: " + ((job["error"] as? String) ?? (r == nil ? "Sound Recorder quit" : "Sound Recorder is not recording"))
                    return
                }
                self.watchRecorder()
            }
        }
    }

    private var stopping = false

    func stopRecord() {
        guard recording else { return }
        status = "Stopping…"
        stopping = true
        Door.call("record.stop", [:]) { _ in self.waitDone(tries: 60) }
    }

    private func waitDone(tries: Int) {
        Door.call("record.status", [:]) { r in
            let job = r?["job"] as? [String: Any] ?? [:]
            let state = job["state"] as? String ?? ""
            if state == "recording" || (r?["recording"] as? Bool == true), tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.waitDone(tries: tries - 1) }; return
            }
            self.recording = false; self.stopping = false
            guard let p = self.pending else { return }
            self.pending = nil
            if state == "done" {
                let secs = (job["seconds"] as? Double) ?? self.elapsed
                let peak = job["peak_dbfs"] as? Double
                let f = DateFormatter(); f.dateFormat = "d.M.yyyy HH:mm"
                self.takes.append(Take(file: p.file, line: p.line, take: p.take, seconds: secs, target: p.target, peak: peak, chosen: false,
                                       date: f.string(from: Date()), source: self.source == PATCHWORK ? "PatchWork" : self.source))
                self.writeTakes()
                var s = "\(p.line) take \(p.take): \(String(format: "%.2f", secs)) s"
                if let t = p.target { s += String(format: " of %.2f s", t) + (secs > t + 0.3 ? String(format: ", %.1f s OVER the shot", secs - t) : "") }
                if let pk = peak { s += String(format: ", peak %.1f dBFS", pk) + (pk < -40 ? " (nearly silent: check PatchWork's input)" : "") }
                self.status = s
            } else {
                self.status = "The take was not saved: " + ((job["error"] as? String) ?? "Sound Recorder gave no take")
            }
        }
    }

    // MARK: sources (PatchWork's own sound, or an input device by name)

    var sources: [String] { [PATCHWORK] + Rig.inputDevices() }
    func setSource(_ s: String) { guard !recording else { return }; source = s; UserDefaults.standard.set(s, forKey: "source") }

    static func inputDevices() -> [String] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        var names: [String] = []
        for id in ids {
            var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var ss: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &ss) == noErr, ss > 0 else { continue }
            var na = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var ns = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(id, &na, 0, nil, &ns, &name) == noErr, let cf = name?.takeRetainedValue() { names.append(cf as String) }
        }
        return names
    }

    // MARK: the clock (guide, take playback, recording)

    private func startTick() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.guidePlaying {
                if let p = self.player, p.isPlaying { self.guideTime = p.currentTime } else { self.stopGuide() }
            }
            if self.playingTake != nil, !(self.takePlayer?.isPlaying ?? false) { self.stopTake() }
            if self.recording, let s = self.recStart { self.elapsed = Date().timeIntervalSince(s) }
            if !self.guidePlaying && self.playingTake == nil && !self.recording { self.tick?.invalidate(); self.tick = nil }
        }
    }
}

/// Sound Recorder (Mantra)'s door: JSON over HTTP on 127.0.0.1:8869 (its app/Door.swift). The answer comes on the main
/// thread; nil = the door did not answer (the app is not open).
enum Door {
    static let port = 8869
    static func call(_ fn: String, _ args: [String: Any], timeout: Double = 5, _ done: @escaping ([String: Any]?) -> Void) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/fn/\(fn)")!, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: args)
        URLSession.shared.dataTask(with: req) { d, _, err in
            let j = (err == nil ? d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } : nil)
            DispatchQueue.main.async { done(j) }
        }.resume()
    }
}
