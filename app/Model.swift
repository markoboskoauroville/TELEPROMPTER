import AppKit
import AVFoundation
import CoreAudio

// The rig's state: the episode, its lines, the clip, the takes, the guide voice, the recorder, the magnets and the
// Higgsfield job. The episode files are read by the reels repository's own reader (tools/episode_lines.py, the one module
// for the format); the guide takes are made by its tools/guide_voice.py; the lip-sync job is its tools/voice_swap.py,
// started by this app as a process when Marko presses APPROVE (no AI model anywhere in the loop).
//
// The loop (v3, Marko 29.11.2026: "I see the video once, and then I have a countdown on the screen from five to zero ...
// I see the red button: it's recording ... When I'm done, I just press the space bar and we save the file. And then I can
// play the file ... and if it's good, I press the button approve ... You just send this audio to Higgsfield"):
//   1 PLAY the clip (with the guide voice)  2 RECORD: 5 4 3 2 1 0, red mark, Space stops and saves
//   3 LISTEN: the take over the silent clip  4 APPROVE · N credits · B left: one Higgsfield job, the next version plays

struct Line: Codable, Identifiable, Hashable {
    let id: String
    let shot: Int
    let text: String
    let start: Double?
    let end: Double?
    let shot_start: Double?
    let offset: Double?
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

/// the clip of a line and its versions (voice_swap.py --info)
struct Clip { var path: String; var seconds: Double; var versions: [String]; var latest: String }

/// the price on the APPROVE button, for one take (voice_swap.py --quote)
struct Quote { var credits: Double?; var balance: Double?; var error: String?; var notes: [String]; var road: String; var res: String; var seconds: Double?; var take: Double? }

enum Phase: Equatable { case idle, playing, countdown(Int), recording, saving, listening, sending }

let WHOLE = "WHOLE"
let PATCHWORK = "patchwork"
// v6: Sound Recorder above, PatchWork below, on the teleprompter's right by default (the order SnapRig's default uses)
let recorderApp = SnapRig.App(id: "recorder", bundleID: "community.auroville.mantrasoundrecorder", path: "/Applications/Sound Recorder (Mantra).app",
                              name: "Sound Recorder (Mantra)", minSize: CGSize(width: 600, height: 520))
let patchApp = SnapRig.App(id: "patchwork", bundleID: "com.bluecataudio.blue-cat-s-patchwork", path: "/Applications/Blue Cat's PatchWork.app",
                           name: "Blue Cat's PatchWork", minSize: nil)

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
    @Published var phase: Phase = .idle
    @Published var elapsed: Double = 0          // seconds into the take (recording) or into PLAY / LISTEN
    @Published var makingGuide = false
    @Published var snapped = false               // the magnet is on (attaching allowed)
    @Published var attachedIDs: [String] = []
    @Published var missing: [String] = []        // permissions still off (kits/permissions): the yellow words
    @Published var magnetText = ""
    @Published var source: String = UserDefaults.standard.string(forKey: "source") ?? PATCHWORK
    /// classic ADR: the clip runs silently during the take so he speaks to the lips (default on; the APPROVE road keeps the
    /// clip's length, so a take that follows the picture fits it)
    @Published var pictureInTake: Bool = UserDefaults.standard.object(forKey: "pictureInTake") as? Bool ?? true
    @Published var clip: Clip?
    @Published var selected: String?             // the take LISTEN plays and APPROVE sends
    @Published var quotes: [String: Quote] = [:]
    @Published var quoting: String?
    /// v4, voice first (Marko 29.11.2026: "in the creation of the video for the first time, to have already my voice baked in"):
    /// a line without a clip GENERATEs its first clip from its start frame with his take (road B, or C); a line with a clip
    /// offers the replacement (road A, or C). The resolution is one visible choice, remembered.
    @Published var genRoad: String = UserDefaults.standard.string(forKey: "genRoad") ?? "B"
    @Published var editRoad: String = UserDefaults.standard.string(forKey: "editRoad") ?? "A"
    @Published var res: String = UserDefaults.standard.string(forKey: "res") ?? "720p"
    @Published var frame: String?                // the line's start frame (shown when it has no clip yet)
    @Published var lineInfo = false              // the line's clip / frame has been looked up
    var generateMode: Bool { clip == nil }
    var road: String { generateMode ? genRoad : editRoad }
    @Published var showing: String?              // the clip file in the player now

    let player = AVPlayer()
    private var audio: AVAudioPlayer?
    private var tick: Timer?
    private var t0: Date?
    private var pending: (file: String, line: String, take: Int, target: Double?)?
    private var magnetRig: SnapRig?
    private var stopping = false
    private var job: Process?

    var recording: Bool { phase == .recording || phase == .saving }
    var busy: Bool { phase != .idle }

    // MARK: the window and the magnets

    func attach(window: NSWindow) {
        Permissions.needed = ["Accessibility"]
        let r = SnapRig(window: window, apps: [recorderApp, patchApp], key: "magnets",
                        tell: { [weak self] s in self?.magnetText = s ?? "" },
                        changed: { [weak self] in self?.magnetChanged() })
        magnetRig = r
        missing = Permissions.missing
        magnetChanged()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { r.restore() }
        // the yellow word goes by itself when he switches Accessibility on; then the magnets take hold at once
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkPermissions() }
    }

    func checkPermissions() {
        let now = Permissions.missing
        guard now != missing else { return }
        let gained = missing.contains("Accessibility") && !now.contains("Accessibility")
        missing = now
        if gained { magnetText = ""; magnetRig?.restore() }
    }

    /// the yellow word: a fresh check first (granted = it goes), else the system request and the Accessibility pane
    func openPermission(_ p: String) {
        checkPermissions()
        guard missing.contains(p) else { return }
        Permissions.open(p)
    }

    private func magnetChanged() {
        snapped = magnetRig?.on ?? false
        attachedIDs = magnetRig?.attached ?? []
    }

    /// the magnet: attaching on or off (never asks for a permission)
    func toggleMagnets() { magnetRig?.toggle(); magnetChanged() }
    func magnets(_ on: Bool) { if on != snapped { toggleMagnets() } }
    func defaultArrangement() { magnetRig?.defaultArrangement(); magnetChanged() }
    /// v8: SOUND RECORDER / BLUE CAT: that companion's window to the front (started, reopened, put back beside us if lost)
    func bring(_ id: String) {
        let said = magnetRig?.bringToFront(id) { [weak self] s in self?.status = s; self?.magnetChanged() } ?? "no window rig"
        status = said
    }
    func companionState(_ id: String) -> [String: Any] { magnetRig?.state(id) ?? [:] }
    var magnetState: [String: Any] {
        ["on": snapped, "attached": magnetRig?.attached ?? [], "accessibility": AXIsProcessTrusted(), "missing": missing, "text": magnetText]
    }

    // MARK: episodes and lines

    var takesDir: String { repo + "/takes/" + (episode?.episode ?? "none") }
    var line: Line? { guard let e = episode, !e.lines.isEmpty else { return nil }; return e.lines[min(max(0, index), e.lines.count - 1)] }
    var lineID: String { whole ? WHOLE : (line?.id ?? "") }
    var target: Double? { whole ? episode?.whole_target : line?.target }
    /// where the line begins inside its clip (the shot's start to the line's start)
    var offset: Double { whole ? 0 : max(0, line?.offset ?? 0) }

    @discardableResult
    func tool(_ args: [String], lines: ((String) -> Void)? = nil) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", repo + "/tools/" + args[0]] + Array(args.dropFirst())
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" + (env["PATH"].map { ":" + $0 } ?? "")
        p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run() } catch { return (-1, "") }
        if args.contains("--spend") { DispatchQueue.main.async { self.job = p } }
        var all = ""
        let h = out.fileHandleForReading
        var buf = Data()
        while true {
            let d = h.availableData
            if d.isEmpty { break }
            buf.append(d)
            while let nl = buf.firstIndex(of: 10) {
                let s = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                buf.removeSubrange(buf.startIndex...nl)
                all += s + "\n"; lines?(s)
            }
        }
        if !buf.isEmpty { let s = String(decoding: buf, as: UTF8.self); all += s; lines?(s) }
        p.waitUntilExit()
        return (p.terminationStatus, all)
    }
    private func data(_ args: [String]) -> Data? { let (c, s) = tool(args); return c == 0 ? Data(s.utf8) : nil }
    private func result(_ s: String) -> [String: Any]? {
        guard let l = s.split(separator: "\n").last(where: { $0.hasPrefix("RESULT ") }) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(l.dropFirst(7).utf8)) as? [String: Any]
    }

    func loadEpisodes() {
        DispatchQueue.global().async {
            let list = self.data(["episode_lines.py", "--list", "--json"]).flatMap { try? JSONDecoder().decode([EpisodeRef].self, from: $0) } ?? []
            DispatchQueue.main.async {
                self.episodes = list
                if list.isEmpty { self.status = "No episodes found in \(self.repo) (tools/episode_lines.py)."; return }
                let last = UserDefaults.standard.string(forKey: "episode") ?? list[0].episode
                self.open(list.first { $0.episode == last }?.episode ?? list[0].episode)
            }
        }
    }

    func open(_ id: String) {
        guard !busy else { return }
        DispatchQueue.global().async {
            guard let d = self.data(["episode_lines.py", "--json", id]), let e = try? JSONDecoder().decode(Episode.self, from: d) else {
                DispatchQueue.main.async { self.status = "Episode \(id) could not be read." }; return }
            DispatchQueue.main.async {
                self.episode = e
                UserDefaults.standard.set(id, forKey: "episode")
                self.readTakes(); self.readGuides()
                let saved = UserDefaults.standard.string(forKey: "line." + e.episode)
                let first = e.lines.firstIndex { $0.id == saved } ?? e.lines.firstIndex { l in self.clipExists(e.episode, l.id) } ?? 0
                self.selectLine(first)
                self.status = "\(e.episode) \(e.title): \(e.lines.count) lines, \(e.whole_words) words" + (e.whole_target.map { String(format: ", %.1f s spoken", $0) } ?? "")
            }
        }
    }

    private func clipExists(_ ep: String, _ id: String) -> Bool {
        if FileManager.default.fileExists(atPath: repo + "/production/video/\(ep)_\(id).mp4") { return true }
        let m = (try? String(contentsOfFile: repo + "/production/video/CLIPS.txt", encoding: .utf8)) ?? ""
        return m.split(separator: "\n").contains { $0.hasPrefix("\(ep) \(id) ") }
    }

    func selectLine(_ i: Int) {
        guard !busy, let e = episode, !e.lines.isEmpty else { return }
        whole = false
        index = min(max(0, i), e.lines.count - 1)
        if let id = line?.id { UserDefaults.standard.set(id, forKey: "line." + e.episode) }   // v6: the same line after a restart
        lineChanged()
    }
    func step(_ d: Int) { selectLine(index + d) }
    func setWhole(_ w: Bool) { guard !busy else { return }; whole = w; lineChanged() }
    func episodeStep(_ d: Int) {
        guard !busy, let e = episode, let i = episodes.firstIndex(where: { $0.episode == e.episode }) else { return }
        let j = min(max(0, i + d), episodes.count - 1)
        if j != i { open(episodes[j].episode) }
    }

    /// a new line: its clip, its last take selected (and quoted), the player shows the clip's newest version
    func lineChanged(playAfter: Bool = false) {
        clip = nil; showing = nil; frame = nil; lineInfo = false
        player.replaceCurrentItem(with: nil)
        selected = lineTakes.last?.file
        guard let e = episode, !whole else { return }
        let id = lineID
        DispatchQueue.global().async {
            let (_, out) = self.tool(["voice_swap.py", e.episode, id, "--info", "--json"])
            let r = self.result(out)
            DispatchQueue.main.async {
                guard self.lineID == id, let r, r["ok"] as? Bool == true else { return }
                self.lineInfo = true
                self.frame = r["frame"] as? String
                guard let p = r["clip"] as? String else {
                    if let s = self.selected, self.quotes[s] == nil { self.quote(s) }
                    return
                }
                let vers = (r["versions"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
                self.clip = Clip(path: p, seconds: r["clip_seconds"] as? Double ?? 0, versions: vers, latest: r["latest"] as? String ?? p)
                self.show(self.clip!.latest)
                if let s = self.selected, self.quotes[s] == nil { self.quote(s) }
                if playAfter { self.togglePlay() }
            }
        }
    }

    private func show(_ path: String) {
        showing = path
        player.replaceCurrentItem(with: AVPlayerItem(url: URL(fileURLWithPath: path)))
        player.seek(to: .zero)
    }
    func showVersion(_ path: String) { guard !busy else { return }; show(path) }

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

    func makeGuide() {
        guard let e = episode, !makingGuide else { return }
        makingGuide = true
        status = "Making the guide voice for \(e.episode) (Speechify, wyatt_32)…"
        DispatchQueue.global().async {
            let (c, _) = self.tool(["guide_voice.py", e.episode])
            DispatchQueue.main.async {
                self.makingGuide = false; self.readGuides()
                self.status = c == 0 ? "Guide voice ready." : "The guide voice could not be made (tools/guide_voice.py)."
            }
        }
    }

    // MARK: 1 PLAY: the clip once with its sound (a clip without sound gets the guide voice at the line's place)

    func togglePlay() {
        if phase == .playing || phase == .listening { stopAll(); return }
        guard phase == .idle, !whole else { return }
        guard let l = line else { return }
        if clip == nil && guides[l.id] == nil { makeGuide(); return }
        phase = .playing; elapsed = 0; t0 = Date()
        if let c = showing ?? clip?.latest {
            if showing != c { show(c) }
            player.isMuted = false
            player.seek(to: .zero); player.play()
            let hasSound = !(player.currentItem?.asset.tracks(withMediaType: .audio).isEmpty ?? true)
            if !hasSound { playAudio(guidePath(l.id) + ".wav", after: offset) }
        } else {
            playAudio(guidePath(l.id) + ".wav", after: 0)
        }
        startTick()
    }

    private func playAudio(_ path: String, after: Double) {
        guard let a = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { return }
        audio = a; a.prepareToPlay()
        a.play(atTime: a.deviceCurrentTime + after)
    }

    func stopAll() {
        player.pause(); audio?.stop(); audio = nil
        if phase == .playing || phase == .listening || phase.isCountdown { phase = .idle }
        elapsed = 0
    }

    // MARK: 2 RECORD: 5 4 3 2 1 0, then the take; Space stops and saves

    func record() {
        if phase == .recording { stopRecord(); return }
        if case .countdown = phase { stopAll(); status = "Countdown stopped."; return }
        guard phase == .idle, episode != nil, line != nil || whole else { return }
        if source == PATCHWORK && NSRunningApplication.runningApplications(withBundleIdentifier: patchApp.bundleID).isEmpty {
            status = "Blue Cat's PatchWork is not open: MAGNETS opens it (or choose another source under 'record from')."; return
        }
        stopAll()
        if let c = clip?.path { show(c) }                    // the take is spoken to the clip as it was made (the guide version)
        countdown(5)
    }

    private func countdown(_ n: Int) {
        guard phase == .idle || phase.isCountdown else { return }
        phase = .countdown(n)
        if n == 0 { startTake(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.phase == .countdown(n) else { return }
            self.countdown(n - 1)
        }
    }

    private func startTake(attempt: Int = 0) {
        guard let e = episode else { phase = .idle; return }
        let id = lineID
        let n = (takes.filter { $0.line == id }.map(\.take).max() ?? 0) + 1
        let file = "\(e.episode)_\(id)_t\(String(format: "%02d", n)).wav"
        try? FileManager.default.createDirectory(atPath: takesDir, withIntermediateDirectories: true)
        var args: [String: Any] = ["out": takesDir + "/" + file, "gain_db": 0, "hold_voice": true]
        let fn: String
        if source == PATCHWORK { fn = "record.app"; args["bundle"] = patchApp.bundleID } else { fn = "record.input"; args["device"] = source }
        let asked = Date()
        Door.call(fn, args) { r in
            if r == nil, attempt == 0 {
                self.status = "Opening Sound Recorder…"
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: recorderApp.path), configuration: cfg) { _, _ in }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.startTake(attempt: 1) }
                return
            }
            guard let r, r["ok"] as? Bool == true else {
                self.phase = .idle
                self.status = "Sound Recorder did not start: " + ((r?["message"] as? String) ?? "its door (127.0.0.1:\(Door.port)) does not answer"); return }
            // the picture starts when the recorder says it records, so picture and voice begin together
            self.pending = (file, id, n, self.target)
            self.phase = .recording; self.t0 = Date(); self.elapsed = 0; self.stopping = false
            if self.pictureInTake, !self.whole, self.showing != nil { self.player.isMuted = true; self.player.seek(to: .zero); self.player.play() }
            self.status = String(format: "● Recording %@ take %d (the recorder answered in %.2f s). Space stops and saves.", id, n, Date().timeIntervalSince(asked))
            self.startTick(); self.watchRecorder()
        }
    }

    /// the recorder is asked twice a second while a take runs; a take it gave up on ends here at once with its reason
    private func watchRecorder() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard self.phase == .recording, !self.stopping else { return }
            Door.call("record.status", [:]) { r in
                guard self.phase == .recording, !self.stopping else { return }
                let job = r?["job"] as? [String: Any] ?? [:]
                let state = job["state"] as? String ?? ""
                if r == nil || state == "failed" || (state != "recording" && (r?["recording"] as? Bool) != true && self.elapsed > 2) {
                    self.phase = .idle; self.pending = nil; self.player.pause()
                    self.status = "The take stopped: " + ((job["error"] as? String) ?? (r == nil ? "Sound Recorder quit" : "Sound Recorder is not recording"))
                    return
                }
                self.watchRecorder()
            }
        }
    }

    func stopRecord() {
        guard phase == .recording else { return }
        stopping = true; phase = .saving
        player.pause()
        status = "Saving…"
        Door.call("record.stop", [:]) { _ in self.waitDone(tries: 60) }
    }

    private func waitDone(tries: Int) {
        Door.call("record.status", [:]) { r in
            let job = r?["job"] as? [String: Any] ?? [:]
            let state = job["state"] as? String ?? ""
            if state == "recording" || (r?["recording"] as? Bool == true), tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.waitDone(tries: tries - 1) }; return
            }
            self.phase = .idle; self.stopping = false
            guard let p = self.pending else { return }
            self.pending = nil
            guard state == "done" else { self.status = "The take was not saved: " + ((job["error"] as? String) ?? "Sound Recorder gave no take"); return }
            let secs = (job["seconds"] as? Double) ?? self.elapsed
            let peak = job["peak_dbfs"] as? Double
            let f = DateFormatter(); f.dateFormat = "d.M.yyyy HH:mm"
            self.takes.append(Take(file: p.file, line: p.line, take: p.take, seconds: secs, target: p.target, peak: peak, chosen: false,
                                   date: f.string(from: Date()), source: self.source == PATCHWORK ? "PatchWork" : self.source))
            self.writeTakes()
            self.selected = p.file
            var s = "\(p.line) take \(p.take): \(String(format: "%.2f", secs)) s"
            if let c = self.clip, !self.whole { s += String(format: " for a %.2f s clip", c.seconds) + (secs > c.seconds + 0.2 ? " (LONGER than the clip)" : "") }
            else if let t = p.target { s += String(format: " of %.2f s", t) }
            if let pk = peak { s += String(format: ", peak %.1f dBFS", pk) + (pk < -40 ? " (nearly silent: check PatchWork's input)" : "") }
            self.status = s
            if !self.whole { self.quote(p.file) }
        }
    }

    // MARK: 3 LISTEN: the take over the silent clip, from the start

    func listen() {
        if phase == .listening || phase == .playing { stopAll(); return }
        guard phase == .idle, let f = selected else { status = "No take yet: RECORD first."; return }
        phase = .listening; elapsed = 0; t0 = Date()
        if let c = clip?.path, !whole { if showing != c { show(c) }; player.isMuted = true; player.seek(to: .zero); player.play() }
        playAudio(takesDir + "/" + f, after: 0)
        startTick()
    }

    func selectTake(_ t: Take) {
        guard !busy else { return }
        selected = t.file
        if quotes[t.file] == nil, !whole { quote(t.file) }
    }

    // MARK: 4 APPROVE: the price first (free quote), then ONE job started by the app itself

    func quote(_ file: String) {
        guard let e = episode, let t = takes.first(where: { $0.file == file }), t.line != WHOLE, clip != nil || frame != nil else { return }
        quoting = file
        let road = self.road, res = self.res
        DispatchQueue.global().async {
            let (_, out) = self.tool(["voice_swap.py", e.episode, t.line, "--take", String(t.take), "--quote", "--road", road, "--res", res, "--json"])
            let r = self.result(out)
            DispatchQueue.main.async {
                // v5: a quote for a road or resolution that is no longer chosen (two quotes crossing) is dropped, never shown
                guard road == self.road, res == self.res else { return }
                if self.quoting == file { self.quoting = nil }
                self.quotes[file] = Quote(credits: r?["credits"] as? Double, balance: r?["balance"] as? Double,
                                          error: r == nil ? "no answer from voice_swap.py" : r?["error"] as? String,
                                          notes: r?["notes"] as? [String] ?? [], road: road, res: res,
                                          seconds: r?["seconds_charged"] as? Double, take: r?["take_seconds"] as? Double)
            }
        }
    }

    var actionWord: String { generateMode ? "GENERATE" : "APPROVE" }
    var approveTitle: String {
        let w = actionWord
        guard !whole else { return "\(w) (one line at a time)" }
        guard lineInfo else { return w }
        guard clip != nil || frame != nil else { return "GENERATE · the start frame is not made yet" }
        guard let f = selected else { return "\(w) · record a take first" }
        if phase == .sending { return "SENDING…" }
        if quoting == f { return "\(w) · quoting…" }
        guard let q = quotes[f], q.road == road, q.res == res else { return "\(w) · no quote yet" }
        guard let c = q.credits else { return "\(w) · no quote (\(q.error ?? "unknown"))" }
        let secs = q.seconds.map { " · \(fmt($0)) s" } ?? ""
        return "\(w) · \(fmt(c)) credits\(secs) · " + (q.balance.map { "\(fmt($0)) left" } ?? "balance unknown")
    }
    var canApprove: Bool {
        guard !whole, phase == .idle, clip != nil || frame != nil, let f = selected, let q = quotes[f], q.credits != nil,
              q.road == road, q.res == res else { return false }
        return true
    }

    func approve(dryRun: Bool = false, again: Bool? = nil) {
        guard canApprove, let e = episode, let f = selected, let t = takes.first(where: { $0.file == f }), let c = quotes[f]?.credits else { return }
        let mark = takesDir + "/swapped/\(e.episode)_\(t.line)_t\(String(format: "%02d", t.take)).json"
        var again = again ?? false
        if FileManager.default.fileExists(atPath: mark) && !dryRun && !again {
            let a = NSAlert()
            a.messageText = "Take \(t.take) of \(t.line) was sent to Higgsfield before."
            a.informativeText = "Send it again for about \(fmt(c)) credits?"
            a.addButton(withTitle: "Send again"); a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            again = true
        }
        for i in takes.indices where takes[i].line == t.line { takes[i].chosen = takes[i].file == f }
        writeTakes()
        phase = .sending
        status = dryRun ? "Dry run: checking everything up to the paid call…" : "Sending take \(t.take) to Higgsfield (\(fmt(c)) credits)…"
        var args = ["voice_swap.py", e.episode, t.line, "--take", String(t.take), "--spend", "--cap", String(c), "--road", road, "--res", res, "--json"]
        if dryRun { args.append("--dry-run") }
        if again { args.append("--again") }
        DispatchQueue.global().async {
            let (_, out) = self.tool(args) { l in
                if l.hasPrefix("PROGRESS ") { let s = String(l.dropFirst(9)); DispatchQueue.main.async { self.status = s } }
            }
            let r = self.result(out)
            DispatchQueue.main.async {
                self.phase = .idle; self.job = nil
                guard let r else { self.status = "The job ended without an answer: see production/logs/\(e.episode).log"; return }
                let charged = r["charged"].map { "\($0)" } ?? "unknown"
                if r["ok"] as? Bool == true, r["dry_run"] as? Bool == true {
                    self.status = "Dry run passed: quote \(fmt(c)) credits, cap held, the paid call was NOT made. Charged: nothing."
                } else if r["ok"] as? Bool == true, let p = r["result"] as? String {
                    let v = r["version"].map { "\($0)" } ?? "?", left = r["balance_after"].map { "\($0)" } ?? "?"
                    self.status = (v == "1" ? "The clip is made (v1, his voice baked in)." : "New version v\(v) arrived.") + " Charged \(charged) credits, \(left) left. \((p as NSString).lastPathComponent)"
                    self.lineChanged(playAfter: true)
                } else {
                    self.status = "Not done: \(r["error"] as? String ?? "unknown"). Charged: \(r["charged"] == nil || r["charged"] is NSNull ? "nothing" : charged + " credits")."
                }
            }
        }
    }

    // MARK: the highlight (MA Reader's: the sentence yellow, the word red)

    /// seconds into the line now (PLAY, LISTEN or the take), nil when nothing runs
    private func lineTime(_ l: Line) -> Double? {
        switch phase {
        case .playing, .listening, .recording:
            if whole, let first = episode?.lines.first?.start, let s = l.start { return elapsed - (s - first) }
            if whole { return nil }
            guard l.id == line?.id else { return nil }
            return elapsed - ((clip != nil && !(phase == .recording && !pictureInTake)) ? offset : 0)
        default: return nil
        }
    }

    func litWord(for l: Line) -> Int? {
        let n = l.text.split(separator: " ").count
        guard n > 0, let t = lineTime(l), t >= 0 else { return nil }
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
        s += "# APPROVE sent (or the last one chosen). The WAV files stay out of git (.gitignore); this index is committed.\n"
        s += "file\tline\ttake\tseconds\ttarget\tpeak_dbfs\tchosen\tdate\tsource\n"
        for t in takes {
            s += [t.file, t.line, String(t.take), String(format: "%.2f", t.seconds), t.target.map { String(format: "%.2f", $0) } ?? "",
                  t.peak.map { String(format: "%.1f", $0) } ?? "", t.chosen ? "yes" : "no", t.date, t.source].joined(separator: "\t") + "\n"
        }
        try? s.write(toFile: takesFile, atomically: true, encoding: .utf8)
    }

    var lineTakes: [Take] { takes.filter { $0.line == lineID } }

    // MARK: settings

    var sources: [String] { [PATCHWORK] + Rig.inputDevices() }
    func setSource(_ s: String) { guard !busy else { return }; source = s; UserDefaults.standard.set(s, forKey: "source") }
    func setPictureInTake(_ on: Bool) { guard !busy else { return }; pictureInTake = on; UserDefaults.standard.set(on, forKey: "pictureInTake") }
    func setRoad(_ r: String) {
        guard !busy, ["A", "B", "C"].contains(r) else { return }
        if generateMode { guard r != "A" else { return }; genRoad = r; UserDefaults.standard.set(r, forKey: "genRoad") }
        else { guard r != "B" else { return }; editRoad = r; UserDefaults.standard.set(r, forKey: "editRoad") }
        quotes = [:]; if let s = selected { quote(s) }
    }
    func setRes(_ r: String) {
        guard !busy, ["480p", "720p", "1080p"].contains(r), r != res else { return }
        res = r; UserDefaults.standard.set(r, forKey: "res")
        quotes = [:]; if let s = selected { quote(s) }
    }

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

    // MARK: the clock

    private func startTick() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let s = self.t0 { self.elapsed = Date().timeIntervalSince(s) }
            switch self.phase {
            case .playing, .listening:
                let videoOn = self.player.rate > 0
                let audioOn = self.audio?.isPlaying ?? false
                if !videoOn && !audioOn && self.elapsed > 0.6 + self.offset { self.stopAll() }
            case .recording, .saving: break
            default: self.tick?.invalidate(); self.tick = nil
            }
        }
    }
}

extension Phase {
    var isCountdown: Bool { if case .countdown = self { return true }; return false }
}

func fmt(_ v: Double) -> String { v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v) }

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
