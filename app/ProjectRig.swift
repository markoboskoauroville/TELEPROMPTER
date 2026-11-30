import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// v20: the window in project mode. The same loop (play, record, listen, approve) over a .TEL project: the sentences, stills,
// takes and clips come from the project folder (app/Project.swift). The file on disk is the truth: every change reads it
// again, applies the change and saves, so another session writing into the folder is never overwritten. No spending here:
// a project has no GENERATE button (its shots are made on the Higgsfield canvas and downloaded into finals/).

let TEL_TYPE = UTType(filenameExtension: "TEL") ?? .json

extension Rig {
    var projectRoot: String? { projectFile.map { ($0 as NSString).deletingLastPathComponent } }
    func scene(_ id: String) -> TelScene? { project?.scenes.first { $0.id == id } }
    private func onDisk(_ p: String?) -> String? { guard let p, let r = projectRoot else { return nil }; return Tel.resolve(p, r) }

    // MARK: open, new, close

    @discardableResult
    func openProject(_ file: String) -> Bool {
        guard !busy else { status = "Busy: the project is opened when the recording is done."; return false }
        do {
            var p = try Tel.load(file)
            let root = (file as NSString).deletingLastPathComponent
            let before = p
            let rep = Tel.rescan(&p, root: root)
            if p != before { p.modified = Tel.now(); try Tel.save(p, file) }
            stopPlayback()
            projectFile = file; project = p
            UserDefaults.standard.set(file, forKey: "project")
            NSDocumentController.shared.noteNewRecentDocumentURL(URL(fileURLWithPath: file))
            quote = nil; showing = nil; frame = nil; frameRow = nil; frameSize = ""
            makeEpisode()
            readTakes(); readGuides()
            let saved = UserDefaults.standard.string(forKey: "line." + (episode?.episode ?? ""))
            index = episode?.lines.firstIndex { $0.id == saved } ?? 0
            lineChanged(play: false); findClips()
            status = "\(p.name): \(p.scenes.count) sentences" + said(rep) + "."
            return true
        } catch {
            status = "\((file as NSString).lastPathComponent) was not opened: " + ((error as? TelError)?.message ?? error.localizedDescription)
            return false
        }
    }

    private func said(_ r: TelReport) -> String {
        var s = ""
        if !r.added.isEmpty { s += ", \(r.added.count) new file(s) filed" }
        if !r.copied.isEmpty { s += ", \(r.copied.count) file(s) copied into the folder" }
        if !r.missing.isEmpty { s += ", missing: " + r.missing.map { ($0 as NSString).lastPathComponent }.prefix(4).joined(separator: ", ") }
        return s
    }

    /// the folder becomes the project: its name is the .TEL's name; from_episode brings the open episode's sentences along
    @discardableResult
    func newProject(folder: String, fromEpisode: Bool) -> Bool {
        guard !busy else { return false }
        let name = (folder as NSString).lastPathComponent
        let source = project == nil ? episode : nil
        if fromEpisode && source == nil { status = "Open an episode first, then New Project from This Episode."; return false }
        do {
            let file = try Tel.create(folder: folder, name: name)
            if fromEpisode, let e = source {
                var p = try Tel.load(file)
                p.episode = e.episode
                p.scenes = e.lines.enumerated().map { i, l in
                    var s = TelScene(id: String(format: "%02d", i + 1))
                    s.line = l.id; s.text = l.text; s.target = l.target; s.mode = l.mode.isEmpty ? nil : l.mode
                    if let f = frameFor(e.episode, l.id) ?? frameFor(e.episode, "ALL") { s.stills = [f]; s.still = f }
                    for t in takes where t.line == l.id {
                        let path = takePath(t.file)
                        s.takes.append(TelTake(file: path, take: t.take, seconds: t.seconds, peak_dbfs: t.peak, date: t.date, source: t.source))
                        if t.chosen { s.chosen_take = path }
                    }
                    return s
                }
                Tel.collect(&p, root: folder)
                try Tel.save(p, file)
            }
            return openProject(file)
        } catch {
            status = "The project was not made: " + ((error as? TelError)?.message ?? error.localizedDescription)
            return false
        }
    }

    func closeProject() {
        guard !busy, project != nil else { return }
        stopPlayback()
        project = nil; projectFile = nil; episode = nil; takes = []; guides = [:]; clips = []; showing = nil; frame = nil; frameRow = nil; frameSize = ""
        UserDefaults.standard.removeObject(forKey: "project")
        status = "Project closed."
        loadEpisodes()
    }

    func askNewProject(fromEpisode: Bool) {
        guard !busy else { return }
        let p = NSSavePanel()
        p.title = fromEpisode ? "New Project from This Episode" : "New Project"
        p.message = "The name becomes a folder with prompts, voice, video stills, finals, sound and the .TEL file."
        p.nameFieldLabel = "Project name:"
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/Movies/Mantra Ishvara Reels")
        p.canCreateDirectories = true
        guard p.runModal() == .OK, let u = p.url else { return }
        newProject(folder: u.path, fromEpisode: fromEpisode)
    }

    func askOpenProject() {
        guard !busy else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [TEL_TYPE]
        p.message = "A Teleprompter project (.TEL)"
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/Movies/Mantra Ishvara Reels")
        guard p.runModal() == .OK, let u = p.url else { return }
        openProject(u.path)
    }

    // MARK: change, save, rescan, collect

    /// the file read again, the change applied, saved; the window follows
    @discardableResult
    func mutate(_ change: (inout TelProject) -> Void) -> Bool {
        guard let file = projectFile else { status = "No project is open."; return false }
        do {
            var p = try Tel.load(file)
            let before = p
            change(&p)
            if p != before { p.modified = Tel.now(); try Tel.save(p, file) }
            project = p
            return true
        } catch {
            status = "The project was not saved: " + ((error as? TelError)?.message ?? error.localizedDescription)
            return false
        }
    }

    private func reread() {
        let keep = lineID
        makeEpisode(); readTakes(); readGuides()
        index = episode?.lines.firstIndex { $0.id == keep } ?? 0
        selected = lineTakes.last { $0.chosen }?.file ?? lineTakes.last?.file
        showSceneStill(); findClips()
    }

    /// every change is saved as it happens; Save also reads what changed on disk and writes the file again
    @discardableResult
    func saveProject() -> Bool {
        guard !busy, let file = projectFile else { status = "No project is open."; return false }
        guard mutate({ $0.modified = Tel.now() }) else { return false }
        reread(); status = "Saved \((file as NSString).lastPathComponent)."
        return true
    }

    @discardableResult
    func rescanProject() -> Bool {
        guard !busy, let root = projectRoot else { return false }
        var rep = TelReport()
        guard mutate({ rep = Tel.rescan(&$0, root: root) }) else { return false }
        reread(); status = "The folder was read again" + (said(rep).isEmpty ? ": nothing new" : said(rep)) + "."
        return true
    }

    @discardableResult
    func collectAll() -> Bool {
        guard !busy, let root = projectRoot else { status = "No project is open."; return false }
        var rep = TelReport(), found = TelReport()
        guard mutate({ rep = Tel.collect(&$0, root: root); found = Tel.rescan(&$0, root: root) }) else { return false }
        rep.added = found.added
        reread()
        status = rep.copied.isEmpty && rep.missing.isEmpty ? "Collect All: every file is already in the project folder." + (rep.added.isEmpty ? "" : " \(rep.added.count) new filed.")
                                                           : "Collect All" + said(rep) + ". Saved."
        return true
    }

    func revealProject() { if let f = projectFile { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) } }

    // MARK: files added to a sentence (referenced where they are until Collect All, as in Ableton)

    @discardableResult
    func addToScene(_ id: String, _ kind: String, _ path: String) -> Bool {
        guard !busy, let root = projectRoot, scene(id) != nil else { status = "No such sentence in an open project."; return false }
        guard FileManager.default.fileExists(atPath: path) else { status = "No such file: \(path)"; return false }
        let ref = Tel.relative(path, root)
        guard ["stills", "sound", "prompts", "voice", "finals"].contains(kind) else { status = "kind is stills, sound, prompts, voice or finals."; return false }
        guard mutate({ p in
            guard let i = p.scenes.firstIndex(where: { $0.id == id }) else { return }
            func put(_ a: inout [String]) { if !a.contains(ref) { a.append(ref) } }
            switch kind {
            case "stills": put(&p.scenes[i].stills); p.scenes[i].still = ref
            case "sound": put(&p.scenes[i].sound)
            case "prompts": put(&p.scenes[i].prompts)
            case "voice": put(&p.scenes[i].narration)
            default: put(&p.scenes[i].clips)
            }
            p.files.stills.removeAll { $0 == ref }; p.files.sound.removeAll { $0 == ref }; p.files.prompts.removeAll { $0 == ref }
            p.files.voice.removeAll { $0 == ref }; p.files.finals.removeAll { $0 == ref }
        }) else { return false }
        reread()
        status = "\(id): \((path as NSString).lastPathComponent) added" + (ref.hasPrefix("/") ? " (outside the folder: Collect All copies it in)." : ".")
        return true
    }

    func askAddFile() {
        guard !busy, project != nil else { status = "Open a project first."; return }
        let p = NSOpenPanel()
        p.message = "A picture, sound, clip or text for sentence \(lineID). Narration texts go to voice, other texts to prompts."
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        let id = lineID
        for u in p.urls {
            let e = u.pathExtension.lowercased()
            let kind = Tel.pictures.contains(e) ? "stills" : Tel.audio.contains(e) ? "sound" : Tel.video.contains(e) ? "finals"
                : u.path.lowercased().contains("voice") || u.path.lowercased().contains("narration") ? "voice" : "prompts"
            addToScene(id, kind, u.path)
        }
    }

    // MARK: what the window reads

    /// the scenes as the lines the window already knows
    func makeEpisode() {
        guard let p = project, let root = projectRoot, let file = projectFile else { return }
        let lines = p.scenes.enumerated().map { i, s -> Line in
            let t = Tel.sentence(s, root: root)
            return Line(id: s.id, shot: i + 1, text: t, start: s.start, end: s.end, shot_start: nil, offset: nil, target: s.target,
                        words: t.split(separator: " ").count, mode: s.title.isEmpty ? (s.mode ?? "") : s.title)
        }
        episode = Episode(episode: p.name, title: p.name, series: "project", file: file, lines: lines, whole_target: nil,
                          whole_words: lines.reduce(0) { $0 + $1.words })
    }

    /// word marks only when the guide voice is what PLAY plays (a sentence without finished sound)
    func readProjectGuides() {
        var g: [String: Guide] = [:]
        for s in project?.scenes ?? [] where s.sound.isEmpty {
            if let wav = onDisk(s.guide), let d = FileManager.default.contents(atPath: (wav as NSString).deletingPathExtension + ".json"),
               let x = try? JSONDecoder().decode(Guide.self, from: d) { g[s.id] = x }
        }
        guides = g
    }

    func readProjectTakes() {
        var out: [Take] = []
        for s in project?.scenes ?? [] {
            for t in s.takes {
                var secs = t.seconds
                if secs == 0, let p = onDisk(t.file) { secs = (try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: p)))?.duration ?? 0 }
                out.append(Take(file: t.file, line: s.id, take: t.take, seconds: secs, target: s.target, peak: t.peak_dbfs,
                                chosen: s.chosen_take == t.file, date: t.date, source: t.source))
            }
        }
        takes = out
    }

    func writeProjectTakes() {
        let list = takes
        mutate { p in
            for i in p.scenes.indices {
                let mine = list.filter { $0.line == p.scenes[i].id }
                p.scenes[i].takes = mine.map { TelTake(file: $0.file, take: $0.take, seconds: ($0.seconds * 100).rounded() / 100, peak_dbfs: $0.peak, date: $0.date, source: $0.source) }
                p.scenes[i].chosen_take = mine.first { $0.chosen }?.file
            }
            let used = Set(list.map(\.file))
            p.files.sound.removeAll { used.contains($0) }
        }
    }

    /// a new take's name: the sentence number in front, so the folder files it again by itself
    func takeName(_ id: String, _ n: Int) -> String {
        let t = String(format: "%02d", n)
        guard project != nil else { return "\(episode?.episode ?? "")_\(id)_t\(t).wav" }
        let line = scene(id)?.line.map { "_" + $0 } ?? ""
        var name = "sound/takes/\(id)\(line)_t\(t).wav", k = 2
        while let p = onDisk(name), FileManager.default.fileExists(atPath: p) { name = "sound/takes/\(id)\(line)_t\(t) \(k).wav"; k += 1 }
        return name
    }

    /// PLAY in a project: the sentence's finished sound (his own audio), else its guide voice, else the approved take
    func playScene() {
        guard let s = scene(lineID) else { return }
        guard let path = onDisk(s.sound.first ?? s.guide ?? s.chosen_take ?? s.takes.last?.file) else {
            status = "Sentence \(s.id) has no sound yet: R records it."; return }
        guard let a = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { status = "\((path as NSString).lastPathComponent) cannot be played."; return }
        audio?.stop(); audio = a
        a.numberOfLoops = loop ? -1 : 0
        a.play()
        phase = .playing; t0 = Date(); elapsed = 0
        status = "Playing \((path as NSString).lastPathComponent)."
        startTick()
    }

    /// in a project every sentence shows its own still; none: a quiet line, never the picture of another sentence
    func showSceneStill() {
        guard project != nil else { return }
        if let s = scene(lineID), let p = onDisk(s.still), FileManager.default.fileExists(atPath: p) { setFrame(p, row: s.id) }
        else { frame = nil; frameRow = nil; frameSize = ""; frameNote = "The still of sentence \(lineID) is not made yet. Drop a picture here." }
    }

    func previousSceneStill(_ id: String) {
        guard !busy, let s = scene(id), s.stills.count > 1 else { status = "This sentence has no other picture."; return }
        let i = s.stills.firstIndex(of: s.still ?? "") ?? 0
        let next = s.stills[(i + s.stills.count - 1) % s.stills.count]
        mutate { p in if let k = p.scenes.firstIndex(where: { $0.id == id }) { p.scenes[k].still = next } }
        showSceneStill()
        status = "\(id): \((next as NSString).lastPathComponent)"
    }

    var stillWarning: String? { guard let s = scene(lineID), let st = s.still else { return nil }; return s.flags[st] }

    func findSceneClips() {
        clips = (scene(lineID)?.clips ?? []).compactMap { onDisk($0) }.filter { FileManager.default.fileExists(atPath: $0) }
    }

    var projectSummary: String {
        guard let p = project else { return "" }
        return "approved \(approvedCount) of \(p.scenes.count) · stills \(p.scenes.filter { $0.still != nil }.count) of \(p.scenes.count) · clips \(p.scenes.filter { !$0.clips.isEmpty }.count) of \(p.scenes.count)"
    }

    var projectJSON: [String: Any] {
        guard let file = projectFile, let p = project, let root = projectRoot else { return ["ok": true, "project": NSNull()] }
        let outside = Tel.references(p).filter { !Tel.isInside($0, root) }
        return ["ok": true, "project": file, "name": p.name, "format": p.version, "summary": projectSummary,
                "outside": Array(Set(outside)).sorted(), "missing": Array(Set(Tel.references(p).filter { !FileManager.default.fileExists(atPath: Tel.resolve($0, root)) })).sorted(),
                "scenes": p.scenes.map { s -> [String: Any] in ["id": s.id, "title": s.title, "narration": s.narration, "takes": s.takes.count, "chosen_take": j(s.chosen_take),
                          "sound": s.sound, "still": j(s.still), "stills": s.stills.count, "prompts": s.prompts, "clips": s.clips, "flags": s.flags] },
                "unfiled": ["prompts": p.files.prompts, "voice": p.files.voice, "stills": p.files.stills, "finals": p.files.finals, "sound": p.files.sound]]
    }
}

extension PrompterView {
    @ViewBuilder var projectMenuItems: some View {
        Button("New Project…") { rig.askNewProject(fromEpisode: false) }
        Button("New Project from This Episode…") { rig.askNewProject(fromEpisode: true) }.disabled(rig.project != nil || rig.episode == nil)
        Button("Open .TEL…") { rig.askOpenProject() }
        if rig.project != nil {
            Button("Save") { rig.saveProject() }
            Button("Collect All and Save") { rig.collectAll() }
            Button("Rescan Project Folder") { rig.rescanProject() }
            Button("Add File to This Sentence…") { rig.askAddFile() }
            Button("Show Project in Finder") { rig.revealProject() }
            Button("Close Project") { rig.closeProject() }
        }
    }

    /// where an episode has GENERATE, a project says what it holds, with Collect All beside it
    var projectRow: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            Text(rig.projectSummary).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.dim).lineLimit(1).minimumScaleFactor(0.8)
            Button(action: { rig.collectAll() }) {
                Text("COLLECT ALL").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.text)
                    .padding(.horizontal, 10).padding(.vertical, 6).background(RoundedRectangle(cornerRadius: 8).fill(Ink.panel))
            }
            .buttonStyle(.plain).disabled(rig.busy)
            .help("Copies every file from outside into the project folder and saves (Command Shift S)")
            .accessibilityIdentifier("collect-all")
            Spacer(minLength: 0)
        }
    }
}
