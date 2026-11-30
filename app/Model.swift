import AppKit
import AVFoundation
import CoreAudio
import UniformTypeIdentifiers

// v10 (29.11.2026): recording line by line over a STILL IMAGE. Marko: "I need just a player for a basic image because we
// are always creating for static image. On every line, I want to have the image displayed. The image is not disappearing.
// All the lines and one image. If I click on any line, it starts to play ... And I need full player control. Play, pause,
// repeat. And that's all. Because we are saving money, we create everything in 480p ... This application needs a gear icon
// for settings ... I'm recording line by line always, and then you need to stitch all the lines when everything is done and
// send it to Higgsfield ... Everything is recorded and triggered from the remote app, which is now teleprompter ... input of
// our sound recorder is set automatically with teleprompter to BlackHole, and output I can set myself."
//
// The loop: click a line = its guide voice plays over the still (play, pause, repeat); 1 RECORD: countdown, red REC, Space
// saves the take (Sound Recorder's door, input BlackHole 2ch); 2 LISTEN; 3 APPROVE the take of the line. When every line
// has an approved take: the takes are stitched in script order (Sound Recorder's takes.export, else tools/stitch_takes.py,
// lossless), quoted free (tools/episode_generate.py), and 4 GENERATE CLIP · <credits> sends reference frame + stitched
// voice + whole text to Higgsfield once (his click is the yes), downloads the clip and plays it in the same player.
// No AI model anywhere in this loop. The episode files are read by the reels repo's own reader (tools/episode_lines.py).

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
struct Guide: Codable { let text: String; let seconds: Double; let words: [Mark]; let voice: String? }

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

/// the price of the whole clip, fetched free when every line has an approved take
struct EpisodeQuote { var credits: Double?; var balance: Double?; var seconds: Double?; var billed: Int?; var parts: Int?; var error: String?; var res: String; var road: String; var voice: String? }

enum Phase: Equatable { case idle, playing, paused, countdown(Int), recording, saving, listening, stitching, generating }

let BLACKHOLE = "BlackHole 2ch"
let VOICES = ["wyatt_32", "hugh_32", "dominic_32"]
// Sound Recorder above, PatchWork below, on the teleprompter's right by default (kits/snap-companion)
let recorderApp = SnapRig.App(id: "recorder", bundleID: "community.auroville.mantrasoundrecorder", path: "/Applications/Sound Recorder (Mantra).app",
                              name: "Sound Recorder (Mantra)", minSize: CGSize(width: 600, height: 440))   // v13: its remote-mode minimum (v24+: 440 pt, shown at most 580)
let patchApp = SnapRig.App(id: "patchwork", bundleID: "com.bluecataudio.blue-cat-s-patchwork", path: "/Applications/Blue Cat's PatchWork.app",
                           name: "Blue Cat's PatchWork", minSize: nil)

final class Rig: ObservableObject {
    static let shared = Rig()

    @Published var repo: String = UserDefaults.standard.string(forKey: "repo") ?? (NSHomeDirectory() + "/Developer/MANTRA_ISHVARA_VIDEO_REELS")
    @Published var episodes: [EpisodeRef] = []
    @Published var episode: Episode?
    @Published var index = 0
    @Published var takes: [Take] = []
    @Published var guides: [String: Guide] = [:]
    @Published var status = ""
    @Published var phase: Phase = .idle
    @Published var elapsed: Double = 0
    @Published var makingGuide: String?             // the line whose guide is being made
    @Published var snapped = false
    @Published var attachedIDs: [String] = []
    @Published var missing: [String] = []
    @Published var magnetText = ""
    @Published var frame: String?                   // the still on screen: stays until a line has another one
    @Published var frameNote = ""
    @Published var frameRow: String?                // v14: the FRAMES.txt row id the still on screen comes from (S4, ALL)
    @Published var frameSize = ""                   // "1024 × 1536 (not 9:16)" when it is not 9:16, else empty
    @Published var repoNote = ""                    // a small word when the reels repository could not be updated
    @Published var project: TelProject?             // v20: a .TEL project is open (else an episode of the reels repo)
    @Published var projectFile: String?
    @Published var loop = false                     // repeat
    @Published var selected: String?                // the take LISTEN plays and APPROVE marks
    @Published var quote: EpisodeQuote?
    @Published var clips: [String] = []             // the generated clips of the episode (production/video/<EP>_full*.mp4)
    @Published var showing: String?                 // a clip in the player instead of the still
    @Published var doorFunctions: Set<String> = []  // what Sound Recorder's door offers (remote.on, takes.export from mac2's version)
    @Published var remoteOn = false
    // the gear (secondary settings), remembered
    @Published var source: String = UserDefaults.standard.string(forKey: "source10") ?? BLACKHOLE
    @Published var res: String = UserDefaults.standard.string(forKey: "res10") ?? "480p"
    @Published var road: String = UserDefaults.standard.string(forKey: "road10") ?? "B"
    @Published var guideVoice: String = UserDefaults.standard.string(forKey: "guideVoice") ?? "wyatt_32"
    @Published var countdownLength: Int = UserDefaults.standard.object(forKey: "countdown") as? Int ?? 5

    let player = AVPlayer()
    var audio: AVAudioPlayer?
    private var tick: Timer?
    private var keepAlive: Timer?
    var t0: Date?
    private var pending: (file: String, line: String, take: Int, target: Double?)?
    private var magnetRig: SnapRig?
    private var stopping = false
    private var endObserver: Any?

    var recording: Bool { phase == .recording || phase == .saving }
    var busy: Bool { !(phase == .idle || phase == .playing || phase == .paused) }

    // MARK: the window, the magnets, the permission word

    func attach(window: NSWindow) {
        Permissions.needed = ["Accessibility"]
        let r = SnapRig(window: window, apps: [recorderApp, patchApp], key: "magnets",
                        tell: { [weak self] s in self?.magnetText = s ?? "" },
                        changed: { [weak self] in self?.magnetChanged() })
        magnetRig = r
        missing = Permissions.missing
        magnetChanged()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { r.restore() }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkPermissions() }
        probeDoor()
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            guard let self, (n.object as? AVPlayerItem) === self.player.currentItem else { return }
            if self.loop { self.player.seek(to: .zero); self.player.play() } else if self.phase == .playing { self.phase = .idle }
        }
    }

    func checkPermissions() {
        let now = Permissions.missing
        guard now != missing else { return }
        let gained = missing.contains("Accessibility") && !now.contains("Accessibility")
        missing = now
        if gained { magnetText = ""; magnetRig?.restore() }
    }
    func openPermission(_ p: String) { checkPermissions(); guard missing.contains(p) else { return }; Permissions.open(p) }
    private func magnetChanged() { snapped = magnetRig?.on ?? false; attachedIDs = magnetRig?.attached ?? [] }
    func toggleMagnets() { magnetRig?.toggle(); magnetChanged() }
    func magnets(_ on: Bool) { if on != snapped { toggleMagnets() } }
    func defaultArrangement() { magnetRig?.defaultArrangement(); magnetChanged() }
    func bring(_ id: String) {
        let said = magnetRig?.bringToFront(id) { [weak self] s in self?.status = s; self?.magnetChanged() } ?? "no window rig"
        status = said
    }
    func companionState(_ id: String) -> [String: Any] { magnetRig?.state(id) ?? [:] }
    var magnetState: [String: Any] {
        ["on": snapped, "attached": magnetRig?.attached ?? [], "accessibility": AXIsProcessTrusted(), "missing": missing, "text": magnetText]
    }

    // MARK: Sound Recorder's door: what it offers, and the remote mode

    /// an unknown function makes the door list its functions; remote.on / takes.export are used only when listed
    func probeDoor(then: (() -> Void)? = nil) {
        Door.call("functions", [:]) { r in
            let msg = r?["message"] as? String ?? ""
            if let range = msg.range(of: "functions:") {
                self.doorFunctions = Set(msg[range.upperBound...].split(separator: " ").map(String.init))
            } else if let fns = r?["functions"] as? [String] { self.doorFunctions = Set(fns) }
            then?()
        }
    }

    /// remote mode: Sound Recorder's own record key is locked and every take comes from here; held by a call every 20 s
    /// v13: our bundle (Sound Recorder ends remote mode when this app quits, matched by bundle) and the input device
    var remoteArgs: [String: Any] { ["controller": "Teleprompter", "bundle": Bundle.main.bundleIdentifier ?? "community.auroville.teleprompter", "device": source] }

    func remoteStart() {
        guard doorFunctions.contains("remote.on") else { return }
        Door.call("remote.on", self.remoteArgs) { r in self.remoteOn = (r?["ok"] as? Bool) == true }
        if keepAlive == nil {
            keepAlive = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                guard let self, self.remoteOn else { return }
                Door.call("remote.on", self.remoteArgs) { r in self.remoteOn = (r?["ok"] as? Bool) == true }
            }
        }
    }
    func remoteStop(sync: Bool = false) {
        keepAlive?.invalidate(); keepAlive = nil
        guard remoteOn, doorFunctions.contains("remote.off") else { remoteOn = false; return }
        if sync { _ = Door.callSync("remote.off", [:]) } else { Door.call("remote.off", [:]) { _ in } }
        remoteOn = false
    }

    // MARK: episodes and lines

    var takesDir: String { if let r = projectRoot { return r + "/sound/takes" }; return repo + "/takes/" + (episode?.episode ?? "none") }
    /// a take's file on disk: in a project the take is a path of the .TEL
    func takePath(_ f: String) -> String { if let r = projectRoot { return Tel.resolve(f, r) }; return takesDir + "/" + f }
    var line: Line? { guard let e = episode, !e.lines.isEmpty else { return nil }; return e.lines[min(max(0, index), e.lines.count - 1)] }
    var lineID: String { line?.id ?? "" }

    @discardableResult
    func tool(_ args: [String], lines: ((String) -> Void)? = nil) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", repo + "/tools/" + args[0]] + Array(args.dropFirst())
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" + (env["PATH"].map { ":" + $0 } ?? "")
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe(); p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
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

    /// v14: a quiet `git pull --ff-only` of the reels repository (frames made in another session appear); never blocks the
    /// window, never fails loudly: a small word when it could not
    func pullRepo(_ then: (() -> Void)? = nil) {
        DispatchQueue.global().async {
            // v17: the same git as the Terminal (Homebrew's, whose keychain helper is already allowed): Apple's /usr/bin/git
            // asked the keychain through a helper this app was never allowed and hung; never a prompt, never longer than 30 s
            let p = Process()
            let brew = "/opt/homebrew/bin/git"
            p.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: brew) ? brew : "/usr/bin/git")
            p.arguments = ["-C", self.repo, "pull", "--ff-only", "-q"]
            var env = ProcessInfo.processInfo.environment
            env["GIT_TERMINAL_PROMPT"] = "0"
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            p.environment = env
            p.standardOutput = Pipe(); p.standardError = Pipe(); p.standardInput = FileHandle.nullDevice
            var ok = false
            if (try? p.run()) != nil {
                let deadline = Date().addingTimeInterval(30)
                while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
                if p.isRunning { p.terminate() } else { ok = p.terminationStatus == 0 }
            }
            DispatchQueue.main.async { self.repoNote = ok ? "" : "repo not updated"; then?() }
        }
    }

    func loadEpisodes() {
        if project == nil, let last = UserDefaults.standard.string(forKey: "project"), FileManager.default.fileExists(atPath: last) { openProject(last) }
        pullRepo { self.listEpisodes() }
    }

    private func listEpisodes() {
        DispatchQueue.global().async {
            let list = self.data(["episode_lines.py", "--list", "--json"]).flatMap { try? JSONDecoder().decode([EpisodeRef].self, from: $0) } ?? []
            DispatchQueue.main.async {
                self.episodes = list
                if self.project != nil { return }
                if list.isEmpty { self.status = "No episodes found in \(self.repo) (tools/episode_lines.py)."; return }
                let last = UserDefaults.standard.string(forKey: "episode") ?? list[0].episode
                self.open(list.first { $0.episode == last }?.episode ?? list[0].episode)
            }
        }
    }

    /// his choice in the menu: the repository pulled first (quietly), then the episode
    func choose(_ id: String) {
        guard !busy else { return }
        pullRepo { self.open(id) }
    }

    /// v14: the open episode read again where he is (same line): a frame or a text changed elsewhere
    func refreshInPlace() {
        if project != nil { rescanProject(); return }
        guard let e = episode else { return }
        let keep = lineID
        DispatchQueue.global().async {
            guard let d = self.data(["episode_lines.py", "--json", e.episode]), let n = try? JSONDecoder().decode(Episode.self, from: d) else { return }
            DispatchQueue.main.async {
                guard self.episode?.episode == n.episode else { return }
                self.episode = n
                self.index = n.lines.firstIndex { $0.id == keep } ?? min(self.index, max(0, n.lines.count - 1))
                self.readTakes(); self.readGuides(); self.findClips()
                self.setEpisodeFrame(n)
                if let f = self.frameFor(n.episode, self.lineID) { self.setFrame(f, row: self.lineID) }
            }
        }
    }

    private func setEpisodeFrame(_ e: Episode) {
        if let f = frameFor(e.episode, "ALL") { setFrame(f, row: "ALL"); return }
        if let l = e.lines.first(where: { frameFor(e.episode, $0.id) != nil }), let f = frameFor(e.episode, l.id) { setFrame(f, row: l.id); return }
        frame = nil; frameRow = nil; frameSize = ""
        frameNote = "The reference frame of \(e.episode) is not made yet (production/frames/FRAMES.txt)."
    }

    func setFrame(_ path: String, row: String) {
        frame = path; frameRow = row; frameNote = ""
        frameSize = ""
        if let rep = NSImageRep(contentsOfFile: path), rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            let r = Double(rep.pixelsWide) / Double(rep.pixelsHigh)
            if abs(r - 9.0 / 16.0) > 0.01 { frameSize = "\(rep.pixelsWide) × \(rep.pixelsHigh) (not 9:16, shown whole)" }
        }
    }

    func open(_ id: String) {
        guard !busy else { return }
        stopPlayback()
        DispatchQueue.global().async {
            guard let d = self.data(["episode_lines.py", "--json", id]), let e = try? JSONDecoder().decode(Episode.self, from: d) else {
                DispatchQueue.main.async { self.status = "Episode \(id) could not be read." }; return }
            DispatchQueue.main.async {
                self.project = nil; self.projectFile = nil
                UserDefaults.standard.removeObject(forKey: "project")
                self.episode = e
                UserDefaults.standard.set(id, forKey: "episode")
                self.readTakes(); self.readGuides(); self.findClips()
                self.quote = nil; self.showing = nil
                // the still: the episode's frame (FRAMES.txt row "<EP> ALL"), else the first line that has one
                self.setEpisodeFrame(e)
                let saved = UserDefaults.standard.string(forKey: "line." + e.episode)
                self.index = e.lines.firstIndex { $0.id == saved } ?? 0
                self.lineChanged(play: false)
                self.status = "\(e.episode) \(e.title): \(e.lines.count) lines, \(e.whole_words) words. Click a line to hear it."
                self.allApprovedChanged()
            }
        }
    }

    /// a line's own frame, or the episode's (id "ALL"): production/frames/FRAMES.txt, else production/frames/<EP>_<id>.png|jpg
    func frameFor(_ ep: String, _ id: String) -> String? {
        let idx = (try? String(contentsOfFile: repo + "/production/frames/FRAMES.txt", encoding: .utf8)) ?? ""
        for row in idx.split(separator: "\n") where !row.hasPrefix("#") {
            let f = row.split(separator: " ", maxSplits: 2).map(String.init)
            if f.count == 3, f[0] == ep, f[1] == id {
                let p = repo + "/" + f[2].trimmingCharacters(in: .whitespaces)
                if FileManager.default.fileExists(atPath: p) { return p }
            }
        }
        for ext in ["png", "jpg"] {
            let p = repo + "/production/frames/\(ep)_\(id).\(ext)"
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }

    /// a click on a line: its still (if it has its own), its guide plays at once
    func selectLine(_ i: Int, play: Bool = true) {
        guard !busy, let e = episode, !e.lines.isEmpty else { return }
        index = min(max(0, i), e.lines.count - 1)
        UserDefaults.standard.set(lineID, forKey: "line." + e.episode)
        lineChanged(play: play)
    }
    func step(_ d: Int) { selectLine(index + d) }
    func episodeStep(_ d: Int) {
        guard !busy, let e = episode, let i = episodes.firstIndex(where: { $0.episode == e.episode }) else { return }
        var j = i + d
        while j >= 0 && j < episodes.count && episodes[j].lines == 0 { j += d }    // episodes without a script are skipped
        if j >= 0 && j < episodes.count && j != i { choose(episodes[j].episode) }
    }

    // MARK: v14, the camera: his own picture as the live frame (tools/frame_set.py: copied, FRAMES.txt, committed, pushed)

    /// the row a new picture replaces: the one on screen, else the current line's
    var cameraRow: String { frameRow ?? lineID }

    func choosePicture() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = false
        p.message = "A picture for \(episode?.episode ?? "") \(cameraRow): it becomes the frame on screen and the one GENERATE CLIP sends."
        guard p.runModal() == .OK, let u = p.url else { return }
        setPicture(u.path)
    }

    /// a picture (chosen, dropped, or from the API) as the live frame of an episode row; the episode he is on stays
    func setPicture(_ path: String, episode ep: String? = nil, row: String? = nil, done: (([String: Any]?) -> Void)? = nil) {
        if project != nil { addToScene(row ?? lineID, "stills", path); done?(["ok": true]); return }
        guard let cur = episode?.episode ?? ep else { return }
        let e = ep ?? cur, id = row ?? (e == cur ? cameraRow : "ALL")
        status = "New picture for \(e) \(id)…"
        DispatchQueue.global().async {
            let (_, s) = self.tool(["frame_set.py", e, id, "--path", path, "--json"])
            let r = self.result(s)
            DispatchQueue.main.async { self.frameChanged(r, e, id); done?(r) }
        }
    }

    func previousPicture(episode ep: String? = nil, row: String? = nil, done: (([String: Any]?) -> Void)? = nil) {
        if project != nil { previousSceneStill(row ?? lineID); done?(["ok": true]); return }
        guard let cur = episode?.episode ?? ep else { return }
        let e = ep ?? cur, id = row ?? (e == cur ? cameraRow : "ALL")
        DispatchQueue.global().async {
            let (_, s) = self.tool(["frame_set.py", e, id, "--previous", "--json"])
            let r = self.result(s)
            DispatchQueue.main.async { self.frameChanged(r, e, id); done?(r) }
        }
    }

    private func frameChanged(_ r: [String: Any]?, _ e: String, _ id: String) {
        guard let r, r["ok"] as? Bool == true, let f = r["frame"] as? String else {
            status = "The picture was not set: " + (r?["error"] as? String ?? "frame_set.py gave no answer"); return }
        let pushed = r["pushed"] as? Bool == true
        repoNote = pushed ? "" : "not pushed"
        if e == episode?.episode {                      // refreshed in place: the same episode, the same line
            setFrame(f, row: id)
            if allApproved { allApprovedChanged() }
        }
        status = "\(e) \(id): \((f as NSString).lastPathComponent) is the frame now" + (pushed ? " (saved to GitHub)." : " (here only: not pushed).")
    }

    func lineChanged(play: Bool) {
        stopPlayback()
        showing = nil
        if project != nil { showSceneStill() }
        else if let e = episode, let f = frameFor(e.episode, lineID) { setFrame(f, row: lineID) }   // else the last still stays
        selected = lineTakes.last { $0.chosen }?.file ?? lineTakes.last?.file
        if play { playGuide() }
    }

    // MARK: the guide voice and the player (play, pause, repeat)

    func guidePath(_ id: String) -> String { takesDir + "/guide/\(episode?.episode ?? "")_\(id)" }

    func readGuides() {
        if project != nil { readProjectGuides(); return }
        var g: [String: Guide] = [:]
        for l in episode?.lines ?? [] {
            if let d = FileManager.default.contents(atPath: guidePath(l.id) + ".json"), let x = try? JSONDecoder().decode(Guide.self, from: d),
               FileManager.default.fileExists(atPath: guidePath(l.id) + ".wav"), (x.voice ?? "wyatt_32") == guideVoice,
               x.text == l.text { g[l.id] = x }       // v14: a line rewritten in the episode file makes its guide again
        }
        guides = g
    }

    /// the guide of the current line: made first (Speechify, cached) when it is not there yet, then played
    func playGuide() {
        guard let e = episode, let l = line, !busy else { return }
        if showing != nil { playClip(); return }
        if project != nil { playScene(); return }
        guard guides[l.id] != nil else {
            guard makingGuide == nil else { return }
            makingGuide = l.id
            status = "Making the guide voice of \(l.id) (Speechify \(guideVoice))…"
            let voice = guideVoice
            DispatchQueue.global().async {
                let (c, _) = self.tool(["guide_voice.py", e.episode, "--line", l.id, "--voice", voice])
                DispatchQueue.main.async {
                    self.makingGuide = nil; self.readGuides()
                    if c == 0, self.guides[l.id] != nil, self.lineID == l.id { self.status = ""; self.playGuide() }
                    else if c != 0 { self.status = "The guide voice of \(l.id) could not be made (tools/guide_voice.py)." }
                }
            }
            return
        }
        guard let a = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: guidePath(l.id) + ".wav")) else { status = "The guide of \(l.id) cannot be played."; return }
        audio?.stop(); audio = a
        a.numberOfLoops = loop ? -1 : 0
        a.play()
        phase = .playing; t0 = Date(); elapsed = 0
        startTick()
    }

    /// ▶: resume what is paused (a guide, a take, the clip), else play the line (or the clip on screen)
    func play() {
        if phase == .paused {
            if showing != nil && !pausedListening { player.play() } else { audio?.play() }
            t0 = Date().addingTimeInterval(-elapsed); phase = pausedListening ? .listening : .playing; pausedListening = false
            startTick(); return
        }
        guard phase == .idle else { return }
        playGuide()
    }
    /// ❚❚ (Space): a guide, a take or the clip
    func pause() {
        guard phase == .playing || phase == .listening else { return }
        pausedListening = phase == .listening
        if showing != nil && !pausedListening { player.pause() } else { audio?.pause() }
        phase = .paused
    }
    private var pausedListening = false
    /// ← (v15): the current sentence again from its beginning
    func replayLine() {
        guard !busy || phase == .paused else { return }
        stopPlayback(); playGuide()
    }
    /// ↻: the line (or the clip) again and again until pressed again
    func toggleRepeat() {
        loop.toggle()
        audio?.numberOfLoops = loop ? -1 : 0
    }
    func togglePlayPause() { (phase == .playing || phase == .listening) ? pause() : play() }

    func stopPlayback() {
        audio?.stop(); audio = nil; player.pause(); pausedListening = false
        if phase == .playing || phase == .paused || phase == .listening { phase = .idle }
        elapsed = 0
    }

    // MARK: 1 RECORD (countdown, red REC; Space saves), through Sound Recorder's door

    func record() {
        if phase == .recording { discardArmed = nil; stopRecord(); return }
        if case .countdown = phase { phase = .idle; status = "Countdown stopped."; return }
        stopPlayback()
        guard phase == .idle, episode != nil, line != nil else { return }
        showing = nil
        remoteStart()
        countdown(countdownLength)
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
        let file = takeName(id, n)
        try? FileManager.default.createDirectory(atPath: takesDir, withIntermediateDirectories: true)
        // the input is set by us (PatchWork plays into BlackHole 2ch); his output stays his
        // v15: group and take let Sound Recorder show the takes of one sentence under one icon (the door ignores fields it
        // does not know, measured on v26)
        let args: [String: Any] = ["device": source, "out": takePath(file), "hold_voice": true, "group": "\(e.episode)_\(id)", "take": n]
        let asked = Date()
        Door.call("record.input", args) { r in
            if r == nil, attempt == 0 {
                self.status = "Opening Sound Recorder…"
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: recorderApp.path), configuration: cfg) { _, _ in }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.probeDoor { self.remoteStart(); self.startTake(attempt: 1) } }
                return
            }
            guard let r, r["ok"] as? Bool == true else {
                self.phase = .idle
                self.status = "Sound Recorder did not start: " + ((r?["message"] as? String) ?? "its door (127.0.0.1:\(Door.port)) does not answer"); return }
            self.pending = (file, id, n, self.line?.target)
            self.phase = .recording; self.t0 = Date(); self.elapsed = 0; self.stopping = false
            self.status = String(format: "● Recording %@ take %d (from %@, the recorder answered in %.2f s). Space saves.", id, n, self.source, Date().timeIntervalSince(asked))
            self.startTick(); self.watchRecorder()
        }
    }

    private func watchRecorder() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard self.phase == .recording, !self.stopping else { return }
            Door.call("record.status", [:]) { r in
                guard self.phase == .recording, !self.stopping else { return }
                let job = r?["job"] as? [String: Any] ?? [:]
                let state = job["state"] as? String ?? ""
                if r == nil || state == "failed" || (state != "recording" && (r?["recording"] as? Bool) != true && self.elapsed > 2) {
                    self.phase = .idle; self.pending = nil
                    self.status = "The take stopped: " + ((job["error"] as? String) ?? (r == nil ? "Sound Recorder quit" : "Sound Recorder is not recording"))
                    return
                }
                self.watchRecorder()
            }
        }
    }

    /// Esc (v15): a countdown stops at once; a running take is thrown away only on a second Esc within 2 s (the first one
    /// only says so), so a stray key never loses a good take
    private var discardArmed: Date?
    private var discarding = false
    func escape() {
        if phase.isCountdown { phase = .idle; status = "Countdown stopped."; return }
        guard phase == .recording else { if phase == .playing || phase == .listening || phase == .paused { stopPlayback() }; return }
        if let t = discardArmed, Date().timeIntervalSince(t) < 2 {
            discardArmed = nil; discarding = true
            stopRecord()
        } else {
            discardArmed = Date()
            status = "Press Esc again to throw this take away (Space keeps it)."
        }
    }

    func stopRecord() {
        guard phase == .recording else { return }
        stopping = true; phase = .saving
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
            if self.discarding {
                self.discarding = false
                try? FileManager.default.removeItem(atPath: self.takePath(p.file))
                self.status = "\(p.line) take \(p.take) thrown away (Esc)."
                return
            }
            guard state == "done" else { self.status = "The take was not saved: " + ((job["error"] as? String) ?? "Sound Recorder gave no take"); return }
            let secs = (job["seconds"] as? Double) ?? self.elapsed
            let peak = job["peak_dbfs"] as? Double
            let f = DateFormatter(); f.dateFormat = "d.M.yyyy HH:mm"
            self.takes.append(Take(file: p.file, line: p.line, take: p.take, seconds: secs, target: p.target, peak: peak, chosen: false,
                                   date: f.string(from: Date()), source: self.source))
            self.writeTakes()
            self.selected = p.file
            var s = "\(p.line) take \(p.take): \(String(format: "%.2f", secs)) s"
            if let t = p.target { s += String(format: " (shot %.1f s)", t) }
            if let pk = peak { s += String(format: ", peak %.1f dBFS", pk) + (pk < -40 ? " (nearly silent: is PatchWork playing into BlackHole?)" : "") }
            self.status = s + ". LISTEN, then APPROVE."
        }
    }

    // MARK: 2 LISTEN, 3 APPROVE (per line)

    func listen() {
        if phase == .listening { stopPlayback(); return }
        guard phase == .idle || phase == .paused || phase == .playing, let f = selected else { status = "No take of this line yet: RECORD first."; return }
        stopPlayback(); showing = nil
        guard let a = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: takePath(f))) else { status = "\(f) cannot be played."; return }
        audio = a; a.play()
        phase = .listening; t0 = Date(); elapsed = 0
        startTick()
    }

    /// a take chosen in a sentence's drop down (or by [ ]): selected for LISTEN and APPROVE; its sentence becomes current
    func selectTake(_ t: Take) {
        guard !busy || phase == .paused else { return }
        if t.line != lineID, let i = episode?.lines.firstIndex(where: { $0.id == t.line }) {
            stopPlayback(); index = i
            if let e = episode { UserDefaults.standard.set(t.line, forKey: "line." + e.episode) }
        }
        selected = t.file
        // v19: Sound Recorder v30+ shows the same take as chosen in its group; older versions answer ok:false (ignored, silent)
        if let e = episode {
            Door.call("takes.select", ["group": "\(e.episode)_\(t.line)", "take": t.take]) { _ in }
        }
        status = "\(t.line) take \(t.take) selected (\(String(format: "%.2f", t.seconds)) s)\(t.chosen ? ", the approved one" : "")."
    }

    /// [ and ] (v15): the takes of the current sentence, one after the other
    func stepTake(_ d: Int) {
        let mine = lineTakes.sorted { $0.take < $1.take }
        guard !mine.isEmpty, !recording else { return }
        let i = mine.firstIndex { $0.file == selected } ?? (d > 0 ? -1 : mine.count)
        let j = min(max(0, i + d), mine.count - 1)
        selectTake(mine[j])
    }

    /// delete one take (only from its drop down): moved to the Trash, never silently; the approval goes with it
    func deleteTake(_ t: Take) {
        guard !busy else { return }
        let url = URL(fileURLWithPath: takePath(t.file))
        var trashed: NSURL?
        do { try FileManager.default.trashItem(at: url, resultingItemURL: &trashed) }
        catch { if FileManager.default.fileExists(atPath: url.path) { status = "\(t.file) could not be moved to the Trash: \(error.localizedDescription)"; return } }
        takes.removeAll { $0.file == t.file }
        writeTakes()
        if selected == t.file { selected = lineTakes.last { $0.chosen }?.file ?? lineTakes.last?.file }
        status = "\(t.line) take \(t.take) moved to the Trash" + (t.chosen ? "; this sentence has no approved take now." : ".")
        if t.chosen { allApprovedChanged() }
    }

    /// a WAV taken in as a take of a sentence (tests and the API; the file is copied, never moved)
    func importTake(line id: String, path: String) -> String? {
        guard let e = episode, e.lines.contains(where: { $0.id == id }), !busy else { return nil }
        let n = (takes.filter { $0.line == id }.map(\.take).max() ?? 0) + 1
        let file = takeName(id, n)
        try? FileManager.default.createDirectory(atPath: takesDir, withIntermediateDirectories: true)
        guard (try? FileManager.default.copyItem(atPath: path, toPath: takePath(file))) != nil else { return nil }
        let secs = (try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: takePath(file))))?.duration ?? 0
        let f = DateFormatter(); f.dateFormat = "d.M.yyyy HH:mm"
        takes.append(Take(file: file, line: id, take: n, seconds: secs, target: e.lines.first { $0.id == id }?.target, peak: nil,
                          chosen: false, date: f.string(from: Date()), source: "imported"))
        writeTakes()
        if id == lineID { selected = file }
        return file
    }

    /// the selected take becomes the line's approved one; when every line has one, the stitch and the price follow
    func approve() {
        guard !busy, let f = selected, let t = takes.first(where: { $0.file == f }) else { return }
        for i in takes.indices where takes[i].line == t.line { takes[i].chosen = takes[i].file == f }
        writeTakes()
        status = "\(t.line) take \(t.take) approved."
        allApprovedChanged()
    }

    var approvedCount: Int { (episode?.lines ?? []).filter { l in takes.contains { $0.line == l.id && $0.chosen } }.count }
    var allApproved: Bool { let n = episode?.lines.count ?? 0; return n > 0 && approvedCount == n }

    private func allApprovedChanged() {
        quote = nil
        if allApproved && project == nil { stitchAndQuote() }
    }

    // MARK: 4 GENERATE CLIP: stitch, quote (free), one job on his click

    /// the approved takes in script order into one WAV: Sound Recorder's takes.export when its door has it, else
    /// tools/stitch_takes.py (lossless: same format, no re-encode); then the free quote for the whole clip
    func stitchAndQuote() {
        guard project == nil, let e = episode, allApproved, !busy else { return }
        let files = e.lines.compactMap { l in takes.first { $0.line == l.id && $0.chosen }.map { takesDir + "/" + $0.file } }
        let out = takesDir + "/\(e.episode)_STITCHED.wav"
        phase = .stitching
        status = "Stitching \(files.count) takes…"
        let quoteIt: (String?, String) -> Void = { voice, how in
            guard let voice else { self.phase = .idle; return }
            self.status = "Stitched (\(how)). Asking Higgsfield for the price (free)…"
            let res = self.res, road = self.road
            DispatchQueue.global().async {
                let (_, s) = self.tool(["episode_generate.py", e.episode, "--voice", voice, "--res", res, "--road", road, "--json"])
                let r = self.result(s)
                DispatchQueue.main.async {
                    self.phase = .idle
                    self.quote = EpisodeQuote(credits: r?["credits"] as? Double, balance: r?["balance"] as? Double, seconds: r?["seconds"] as? Double,
                                              billed: r?["seconds_billed"] as? Int, parts: r?["parts"] as? Int,
                                              error: r == nil ? "no answer from episode_generate.py" : r?["error"] as? String, res: res, road: road, voice: voice)
                    self.status = self.quote?.error.map { "No price: \($0)" } ?? ("Every line approved. GENERATE CLIP shows the price." + (how.contains("normalised") ? " Joined " + how + "." : ""))
                }
            }
        }
        if doorFunctions.contains("takes.export") {
            // v11: takes.export never overwrites, so our own last stitch goes first (it is made again from the takes)
            try? FileManager.default.removeItem(atPath: out)
            Door.call("takes.export", ["paths": files, "out": out, "gap_ms": 0], timeout: 60) { r in
                if r?["ok"] as? Bool == true, let f = r?["file"] as? String {
                    // v16 (Sound Recorder v28): from_app lists takes he normalised in the recorder's window; the stitch uses
                    // the WAV files on disk, which stay as recorded: said in the status, never hidden
                    let fromApp = (r?["from_app"] as? [String]) ?? []
                    let note = fromApp.isEmpty ? "" : "; \(fromApp.count) take(s) were normalised in Sound Recorder's window (\(fromApp.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))): the files as recorded are used"
                    quoteIt(f, String(format: "by Sound Recorder, takes.export, %.2f s", r?["seconds"] as? Double ?? 0) + note)
                } else {
                    let why = r?["message"] as? String ?? "no answer"
                    self.localStitch(e.episode, out) { f, how in quoteIt(f, how + "; Sound Recorder's takes.export said: " + why) }
                }
            }
        } else { localStitch(e.episode, out, quoteIt) }
    }

    private func localStitch(_ ep: String, _ out: String, _ next: @escaping (String?, String) -> Void) {
        DispatchQueue.global().async {
            let (_, s) = self.tool(["stitch_takes.py", ep, "--out", out, "--json"])
            let r = self.result(s)
            DispatchQueue.main.async {
                if r?["ok"] as? Bool == true, let f = r?["file"] as? String {
                    next(f, String(format: "here, lossless, %.2f s", r?["seconds"] as? Double ?? 0))
                } else { self.status = "The takes could not be stitched: " + (r?["error"] as? String ?? "stitch_takes.py gave no answer"); next(nil, "") }
            }
        }
    }

    var generateTitle: String {
        let n = episode?.lines.count ?? 0
        if phase == .generating { return "GENERATING…" }
        if phase == .stitching { return "STITCHING…" }
        guard allApproved else { return "GENERATE CLIP · \(approvedCount) of \(n) lines approved" }
        guard let q = quote else { return "GENERATE CLIP · no price yet" }
        guard let c = q.credits else { return "GENERATE CLIP · no price (\(q.error ?? "unknown"))" }
        let parts = (q.parts ?? 1) > 1 ? " · \(q.parts!) parts" : ""
        return "GENERATE CLIP · \(fmt(c)) credits · \(q.billed.map { "\($0) s" } ?? "") · \(q.res)\(parts) · " + (q.balance.map { "\(fmt($0)) left" } ?? "balance unknown")
    }
    var canGenerate: Bool {
        guard phase == .idle || phase == .paused, allApproved, let q = quote, q.credits != nil, q.res == res, q.road == road, q.voice != nil else { return false }
        return true
    }

    /// his click = the yes to the price on the button: one run of episode_generate.py (one job per part), no retry
    func generate(dryRun: Bool = false) {
        guard canGenerate, let e = episode, let q = quote, let c = q.credits, let voice = q.voice else { return }
        stopPlayback()
        phase = .generating
        status = dryRun ? "Dry run: everything up to the paid call…" : "Sending to Higgsfield (\(fmt(c)) credits)…"
        var args = ["episode_generate.py", e.episode, "--voice", voice, "--res", q.res, "--road", q.road, "--spend", "--cap", String(c), "--json"]
        if dryRun { args += ["--dry-run", "--again"] }
        DispatchQueue.global().async {
            let (_, s) = self.tool(args) { l in
                if l.hasPrefix("PROGRESS ") { let t = String(l.dropFirst(9)); DispatchQueue.main.async { self.status = t } }
            }
            let r = self.result(s)
            DispatchQueue.main.async {
                self.phase = .idle
                guard let r else { self.status = "The job ended without an answer: see production/logs/\(e.episode).log"; return }
                let charged = r["charged"].flatMap { $0 is NSNull ? nil : "\($0)" }
                if r["dry_run"] as? Bool == true {
                    self.status = "Dry run passed: \(fmt(c)) credits quoted, cap held, the paid call was NOT made. Charged: nothing."
                } else if r["ok"] as? Bool == true, let res = r["results"] as? [String], let first = res.first {
                    self.findClips()
                    self.status = "The clip arrived: \((first as NSString).lastPathComponent)\(res.count > 1 ? " and \(res.count - 1) more part(s)" : "") in production/video. Charged \(charged ?? "?") credits."
                    self.showClip(first)
                } else {
                    self.status = "Not done: \(r["error"] as? String ?? "unknown"). Charged: \(charged.map { "\($0) credits" } ?? "nothing")."
                }
            }
        }
    }

    func findClips() {
        if project != nil { findSceneClips(); return }
        guard let e = episode else { clips = []; return }
        let d = repo + "/production/video"
        clips = ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [])
            .filter { $0.hasPrefix(e.episode + "_full") && $0.hasSuffix(".mp4") }.sorted().map { d + "/" + $0 }
    }

    /// the clip in the same player, with the same three controls
    func showClip(_ path: String) {
        stopPlayback()
        showing = path
        player.replaceCurrentItem(with: AVPlayerItem(url: URL(fileURLWithPath: path)))
        playClip()
    }
    func showStill() { stopPlayback(); showing = nil }
    private func playClip() {
        guard showing != nil else { return }
        player.seek(to: .zero); player.play()
        phase = .playing; t0 = Date(); elapsed = 0
        startTick()
    }

    // MARK: the highlight (MA Reader's: the sentence yellow, the word red)

    func litWord(for l: Line) -> Int? {
        guard l.id == line?.id, showing == nil else { return nil }
        let n = l.text.split(separator: " ").count
        let t: Double
        switch phase {
        case .playing, .paused: t = audio?.currentTime ?? elapsed
        case .recording: t = elapsed
        default: return nil
        }
        guard n > 0, t >= 0 else { return nil }
        if let g = guides[l.id], !g.words.isEmpty {
            let ms = t * 1000
            guard let i = g.words.lastIndex(where: { $0.s <= ms }) else { return 0 }
            if ms > (g.words.last?.e ?? 0) + 400 { return nil }
            return g.words.count == n ? i : min(n - 1, Int(Double(i) * Double(n) / Double(g.words.count)))
        }
        let own = project != nil && phase != .recording ? audio?.duration : nil     // his finished sentence sets the pace
        let per = (own ?? l.target ?? Double(n) * 0.45) / Double(n)
        let i = Int(t / per)
        return i < n ? i : nil
    }

    // MARK: takes and TAKES.txt

    var takesFile: String { takesDir + "/TAKES.txt" }

    func readTakes() {
        if project != nil { readProjectTakes(); return }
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
        if project != nil { writeProjectTakes(); return }
        guard let e = episode else { return }
        try? FileManager.default.createDirectory(atPath: takesDir, withIntermediateDirectories: true)
        var s = "# TAKES of \(e.episode) \"\(e.title)\", written by \(APP_NAME). One take per row, tab-separated. chosen = yes is the line's\n"
        s += "# approved take (stitched in script order for the clip). The WAV files stay out of git (.gitignore); this index is committed.\n"
        s += "file\tline\ttake\tseconds\ttarget\tpeak_dbfs\tchosen\tdate\tsource\n"
        for t in takes {
            s += [t.file, t.line, String(t.take), String(format: "%.2f", t.seconds), t.target.map { String(format: "%.2f", $0) } ?? "",
                  t.peak.map { String(format: "%.1f", $0) } ?? "", t.chosen ? "yes" : "no", t.date, t.source].joined(separator: "\t") + "\n"
        }
        try? s.write(toFile: takesFile, atomically: true, encoding: .utf8)
    }

    var lineTakes: [Take] { takes.filter { $0.line == lineID } }

    // MARK: the gear (secondary settings)

    var sources: [String] { Rig.inputDevices() }
    func setSource(_ s: String) { guard !busy else { return }; source = s; UserDefaults.standard.set(s, forKey: "source10") }
    func setRes(_ r: String) {
        guard !busy, ["480p", "720p", "1080p"].contains(r), r != res else { return }
        res = r; UserDefaults.standard.set(r, forKey: "res10"); allApprovedChanged()
    }
    func setRoad(_ r: String) {
        guard !busy, ["B", "C"].contains(r), r != road else { return }
        road = r; UserDefaults.standard.set(r, forKey: "road10"); allApprovedChanged()
    }
    func setGuideVoice(_ v: String) {
        guard !busy, VOICES.contains(v), v != guideVoice else { return }
        guideVoice = v; UserDefaults.standard.set(v, forKey: "guideVoice"); readGuides()
    }
    func setCountdown(_ n: Int) { guard !busy, [3, 5, 10].contains(n) else { return }; countdownLength = n; UserDefaults.standard.set(n, forKey: "countdown") }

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

    func startTick() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            switch self.phase {
            case .playing:
                if let s = self.t0 { self.elapsed = Date().timeIntervalSince(s) }
                if self.showing == nil, !(self.audio?.isPlaying ?? false), !self.loop { self.phase = .idle }
            case .listening:
                if let s = self.t0 { self.elapsed = Date().timeIntervalSince(s) }
                if !(self.audio?.isPlaying ?? false) { self.phase = .idle }
            case .recording, .saving:
                if let s = self.t0 { self.elapsed = Date().timeIntervalSince(s) }
            case .paused: break
            default: self.tick?.invalidate(); self.tick = nil
            }
        }
    }
}

extension Phase {
    var isCountdown: Bool { if case .countdown = self { return true }; return false }
}

/// "series_2_five_elements_garden" → "Five Elements Garden"
func seriesName(_ s: String) -> String {
    let parts = s.split(separator: "_").dropFirst(2)
    return parts.isEmpty ? s : parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
}

func fmt(_ v: Double) -> String { v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v) }

/// Sound Recorder (Mantra)'s door: JSON over HTTP on 127.0.0.1:8869 (its app/Door.swift). The answer comes on the main
/// thread; nil = the door did not answer (the app is not open).
enum Door {
    static let port = 8869
    static func request(_ fn: String, _ args: [String: Any], timeout: Double) -> URLRequest {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/fn/\(fn)")!, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: args)
        return req
    }
    static func call(_ fn: String, _ args: [String: Any], timeout: Double = 5, _ done: @escaping ([String: Any]?) -> Void) {
        URLSession.shared.dataTask(with: request(fn, args, timeout: timeout)) { d, _, err in
            let j = (err == nil ? d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } : nil)
            DispatchQueue.main.async { done(j) }
        }.resume()
    }
    /// for quitting: waits at most `timeout` seconds
    static func callSync(_ fn: String, _ args: [String: Any], timeout: Double = 1.5) -> [String: Any]? {
        let sem = DispatchSemaphore(value: 0)
        var out: [String: Any]?
        URLSession.shared.dataTask(with: request(fn, args, timeout: timeout)) { d, _, _ in
            out = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout)
        return out
    }
}
