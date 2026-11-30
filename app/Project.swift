import Foundation

// v20: the Teleprompter project, a folder like an Ableton Live project (Marko, 30.11.2026: "The application is collecting all
// the files in one place and creating a structure of folders. The project name becomes folder name. Inside there is a project
// file with extension .TEL"). The file is JSON, versioned, every path inside the folder is relative, so the folder can move.
// Foundation only: tests/project/main.swift runs it in CI. Spec: docs/TEL_FORMAT.md in the private repository.

enum TelFolder: String, CaseIterable {
    case prompts = "prompts"
    case voice = "voice"
    case stills = "video stills"
    case finals = "finals"
    case sound = "sound"
}

let TEL_FORMAT = "mantra.teleprompter.project"
let TEL_VERSION = 1

struct TelTake: Codable, Equatable {
    var file: String
    var take: Int
    var seconds: Double
    var peak_dbfs: Double?
    var date: String
    var source: String
}

struct TelScene: Codable, Equatable {
    var id: String                     // "01", "02" ... the order of the scenes is the order in the file
    var line: String?                  // the episode's line id (S4), when the project came from an episode
    var title: String = ""
    var text: String = ""              // the spoken sentence; a narration file, when there is one, wins on screen
    var mode: String?
    var start: Double?                 // seconds in the finished voice of the whole reel
    var end: Double?
    var target: Double?
    var narration: [String] = []       // voice/
    var takes: [TelTake] = []          // sound/takes/
    var chosen_take: String?
    var guide: String?                 // sound/guide/ (word marks in the .json beside it)
    var sound: [String] = []           // sound/
    var stills: [String] = []          // video stills/
    var still: String?                 // the one on screen
    var prompts: [String] = []         // prompts/
    var clips: [String] = []           // finals/
    var flags: [String: String] = [:]  // a path -> a warning shown over it ("wrong face")
    var notes: String?

    init(id: String) { self.id = id }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        line = try c.decodeIfPresent(String.self, forKey: .line)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        start = try c.decodeIfPresent(Double.self, forKey: .start)
        end = try c.decodeIfPresent(Double.self, forKey: .end)
        target = try c.decodeIfPresent(Double.self, forKey: .target)
        narration = try c.decodeIfPresent([String].self, forKey: .narration) ?? []
        takes = try c.decodeIfPresent([TelTake].self, forKey: .takes) ?? []
        chosen_take = try c.decodeIfPresent(String.self, forKey: .chosen_take)
        guide = try c.decodeIfPresent(String.self, forKey: .guide)
        sound = try c.decodeIfPresent([String].self, forKey: .sound) ?? []
        stills = try c.decodeIfPresent([String].self, forKey: .stills) ?? []
        still = try c.decodeIfPresent(String.self, forKey: .still)
        prompts = try c.decodeIfPresent([String].self, forKey: .prompts) ?? []
        clips = try c.decodeIfPresent([String].self, forKey: .clips) ?? []
        flags = try c.decodeIfPresent([String: String].self, forKey: .flags) ?? [:]
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }
}

/// files in the five folders that belong to the whole project, not to one scene
struct TelFiles: Codable, Equatable {
    var prompts: [String] = []
    var voice: [String] = []
    var stills: [String] = []
    var finals: [String] = []
    var sound: [String] = []

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        prompts = try c.decodeIfPresent([String].self, forKey: .prompts) ?? []
        voice = try c.decodeIfPresent([String].self, forKey: .voice) ?? []
        stills = try c.decodeIfPresent([String].self, forKey: .stills) ?? []
        finals = try c.decodeIfPresent([String].self, forKey: .finals) ?? []
        sound = try c.decodeIfPresent([String].self, forKey: .sound) ?? []
    }
}

struct TelProject: Codable, Equatable {
    var format: String = TEL_FORMAT
    var version: Int = TEL_VERSION
    var name: String
    var episode: String?
    var created: String
    var modified: String
    var notes: String?
    var scenes: [TelScene] = []
    var files = TelFiles()

    init(name: String) { let t = Tel.now(); self.name = name; created = t; modified = t }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        version = try c.decode(Int.self, forKey: .version)
        name = try c.decode(String.self, forKey: .name)
        episode = try c.decodeIfPresent(String.self, forKey: .episode)
        created = try c.decodeIfPresent(String.self, forKey: .created) ?? ""
        modified = try c.decodeIfPresent(String.self, forKey: .modified) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        scenes = try c.decodeIfPresent([TelScene].self, forKey: .scenes) ?? []
        files = try c.decodeIfPresent(TelFiles.self, forKey: .files) ?? TelFiles()
    }
}

struct TelError: Error { let message: String; init(_ m: String) { message = m } }
struct TelReport { var added: [String] = []; var copied: [String] = []; var missing: [String] = [] }

enum Tel {
    static let fm = FileManager.default
    static let audio: Set<String> = ["wav", "mp3", "m4a", "aif", "aiff", "flac", "caf", "aac", "ogg"]
    static let pictures: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff", "webp", "gif"]
    static let video: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm"]
    static let texts: Set<String> = ["txt", "md", "rtf"]
    static let unfinished: Set<String> = ["part", "crdownload", "download", "tmp"]

    static func now() -> String { let f = ISO8601DateFormatter(); f.timeZone = .current; return f.string(from: Date()) }
    static func clean(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }

    /// a path of the .TEL as a path on this Mac: relative to the project folder, or absolute (outside, until Collect All)
    static func resolve(_ p: String, _ root: String) -> String {
        if p.hasPrefix("/") { return p }
        if p.hasPrefix("~") { return (p as NSString).expandingTildeInPath }
        return root + "/" + p
    }

    /// a path on this Mac as the .TEL writes it: relative when it is inside the folder
    static func relative(_ p: String, _ root: String) -> String {
        let a = clean(p), r = clean(root) + "/"
        return a.hasPrefix(r) ? String(a.dropFirst(r.count)) : a
    }

    static func isInside(_ p: String, _ root: String) -> Bool { clean(resolve(p, root)).hasPrefix(clean(root) + "/") }

    // MARK: new, open, save

    static func create(folder: String, name: String) throws -> String {
        let file = folder + "/" + name + ".TEL"
        if fm.fileExists(atPath: file) { throw TelError("\(name).TEL is already there.") }
        for f in TelFolder.allCases { try fm.createDirectory(atPath: folder + "/" + f.rawValue, withIntermediateDirectories: true) }
        try save(TelProject(name: name), file)
        return file
    }

    static func load(_ file: String) throws -> TelProject {
        guard let d = fm.contents(atPath: file) else { throw TelError("The file cannot be read.") }
        let head = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        guard head?["format"] as? String == TEL_FORMAT else { throw TelError("This is not a Teleprompter project.") }
        if let v = head?["version"] as? Int, v > TEL_VERSION { throw TelError("This project is format \(v); this app reads up to \(TEL_VERSION). Update the app.") }
        do { return try JSONDecoder().decode(TelProject.self, from: d) }
        catch { throw TelError("The project file is damaged: \(error)") }
    }

    static func save(_ p: TelProject, _ file: String) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var d = try e.encode(p); d.append(10)
        try d.write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    // MARK: the index of the folder

    private static func groups(_ s: String, _ pattern: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let g = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[g])
    }

    /// the number a file name carries: "scene03", "sc_3", or a leading "03_" / "04a_" / "03-" / "03 - " / "03.txt" (never a date)
    static func number(of name: String) -> Int? {
        if let n = groups(name, "(?<![a-z])(?:scene|sc)[ _\\-]?([0-9]{1,3})") { return Int(n) }
        if let n = groups(name, "^([0-9]{1,2})[a-z]?(?:_|-| - |\\.(?![0-9]))") { return Int(n) }
        return nil
    }

    /// the scene a file belongs to, by its name: its number, else the episode line id (S4, S5a) of this episode
    static func match(_ name: String, _ p: TelProject) -> Int? {
        if let n = number(of: name) { return p.scenes.firstIndex { Int($0.id) == n } }
        if let ep = groups(name, "(EP[0-9]{2})"), ep.uppercased() != (p.episode ?? "").uppercased() { return nil }
        if let l = groups(name, "(?:^|[_ \\-])(S[0-9]{1,2}[a-z]?)(?=[_ \\-.]|$)") {
            return p.scenes.firstIndex { ($0.line ?? "").lowercased() == l.lowercased() }
        }
        return nil
    }

    static func list(_ root: String, _ folder: TelFolder) -> [String] {
        let base = root + "/" + folder.rawValue
        guard let e = fm.enumerator(atPath: base) else { return [] }
        var out: [String] = []
        for case let s as String in e {
            if s.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: base + "/" + s, isDirectory: &dir), !dir.boolValue else { continue }
            if unfinished.contains((s as NSString).pathExtension.lowercased()) { continue }
            out.append(folder.rawValue + "/" + s)
        }
        return out.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// reads the five folders again: new files are filed under their scene (by name) or under the project; entries whose
    /// file inside the folder is gone are taken out; whatever is already filed under a scene stays where it is. The files
    /// themselves are never touched.
    @discardableResult
    static func rescan(_ p: inout TelProject, root: String) -> TelReport {
        var rep = TelReport()
        // a project without scenes takes them from the numbered narration files
        if p.scenes.isEmpty {
            let numbers = Set(list(root, .voice).compactMap { number(of: ($0 as NSString).lastPathComponent) })
            p.scenes = numbers.filter { $0 > 0 }.sorted().map { TelScene(id: String(format: "%02d", $0)) }
        }
        let exists: (String) -> Bool = { fm.fileExists(atPath: resolve($0, root)) }
        let keep: (String) -> Bool = { path in
            if exists(path) { return true }
            rep.missing.append(path)
            return path.hasPrefix("/") || path.hasPrefix("~")      // an outside file stays listed (a disk may be away)
        }
        for i in p.scenes.indices {
            p.scenes[i].narration = p.scenes[i].narration.filter(keep)
            p.scenes[i].sound = p.scenes[i].sound.filter(keep)
            p.scenes[i].stills = p.scenes[i].stills.filter(keep)
            p.scenes[i].prompts = p.scenes[i].prompts.filter(keep)
            p.scenes[i].clips = p.scenes[i].clips.filter(keep)
            p.scenes[i].takes = p.scenes[i].takes.filter { keep($0.file) }
            if let g = p.scenes[i].guide, !keep(g) { p.scenes[i].guide = nil }
            if let c = p.scenes[i].chosen_take, !p.scenes[i].takes.contains(where: { $0.file == c }) { p.scenes[i].chosen_take = nil }
        }
        var used = Set(references(p))
        used.subtract(p.files.prompts + p.files.voice + p.files.stills + p.files.finals + p.files.sound)   // filed again below
        let before = Set(p.files.prompts + p.files.voice + p.files.stills + p.files.finals + p.files.sound)
        p.files = TelFiles()
        for folder in TelFolder.allCases {
            for path in list(root, folder) where !used.contains(path) {
                let name = (path as NSString).lastPathComponent
                let ext = (name as NSString).pathExtension.lowercased()
                if path.hasPrefix("sound/guide/") && ext == "json" { continue }
                let i = match(name, p)
                var filed = false
                if let i {
                    switch folder {
                    case .prompts: if texts.contains(ext) || ext == "json" { p.scenes[i].prompts.append(path); filed = true }
                    case .voice:
                        if texts.contains(ext) { p.scenes[i].narration.append(path); filed = true }
                        else if audio.contains(ext) { p.scenes[i].sound.append(path); filed = true }      // a sentence cut beside its text
                    case .stills: if pictures.contains(ext) { p.scenes[i].stills.append(path); filed = true }
                    case .finals: if video.contains(ext) { p.scenes[i].clips.append(path); filed = true }
                    case .sound:
                        guard audio.contains(ext) else { break }
                        if path.hasPrefix("sound/takes/"), let t = groups(name, "_t([0-9]+)(?=[_ .])").flatMap({ Int($0) }) {
                            p.scenes[i].takes.append(TelTake(file: path, take: t, seconds: 0, peak_dbfs: nil, date: "", source: "found in the folder")); filed = true
                        } else if path.hasPrefix("sound/guide/") {
                            if p.scenes[i].guide == nil { p.scenes[i].guide = path; filed = true }
                        } else { p.scenes[i].sound.append(path); filed = true }
                    }
                }
                if !filed {
                    switch folder {
                    case .prompts: p.files.prompts.append(path)
                    case .voice: p.files.voice.append(path)
                    case .stills: p.files.stills.append(path)
                    case .finals: p.files.finals.append(path)
                    case .sound: p.files.sound.append(path)
                    }
                }
                if filed || !before.contains(path) { rep.added.append(path) }
            }
        }
        for i in p.scenes.indices {
            if let s = p.scenes[i].still, p.scenes[i].stills.contains(s) { continue }
            p.scenes[i].still = p.scenes[i].stills.first
        }
        return rep
    }

    static func references(_ p: TelProject) -> [String] {
        var out = p.files.prompts + p.files.voice + p.files.stills + p.files.finals + p.files.sound
        for s in p.scenes {
            out += s.narration + s.sound + s.stills + s.prompts + s.clips + s.takes.map(\.file)
            out += [s.guide, s.still, s.chosen_take].compactMap { $0 }
        }
        return out
    }

    // MARK: Collect All: every outside file copied into the folder, every path made relative (as Ableton does)

    @discardableResult
    static func collect(_ p: inout TelProject, root: String) -> TelReport {
        var rep = TelReport()
        var map: [String: String] = [:]
        func bring(_ path: String, _ folder: String) -> String {
            if let m = map[path] { return m }
            let src = resolve(path, root)
            if isInside(path, root) { let r = relative(src, root); map[path] = r; return r }
            guard fm.fileExists(atPath: src) else { rep.missing.append(path); map[path] = path; return path }
            let dir = root + "/" + folder
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let name = (src as NSString).lastPathComponent
            let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            var dest = dir + "/" + name, n = 2
            while fm.fileExists(atPath: dest) && !fm.contentsEqual(atPath: dest, andPath: src) {
                dest = dir + "/\(stem) \(n)" + (ext.isEmpty ? "" : "." + ext); n += 1
            }
            if !fm.fileExists(atPath: dest) {
                do { try fm.copyItem(atPath: src, toPath: dest) } catch { rep.missing.append(path); map[path] = path; return path }
                rep.copied.append(relative(dest, root))
            }
            let r = relative(dest, root); map[path] = r; return r
        }
        // "07_..." in front keeps a collected file with its scene when the folder is read again
        for i in p.scenes.indices {
            var s = p.scenes[i]
            s.narration = s.narration.map { bring($0, "voice") }
            s.prompts = s.prompts.map { bring($0, "prompts") }
            s.stills = s.stills.map { bring($0, "video stills") }
            s.clips = s.clips.map { bring($0, "finals") }
            s.sound = s.sound.map { bring($0, "sound") }
            for t in s.takes.indices { s.takes[t].file = bring(s.takes[t].file, "sound/takes") }
            if let g = s.guide {
                s.guide = bring(g, "sound/guide")
                let side = (resolve(g, root) as NSString).deletingPathExtension + ".json"
                if fm.fileExists(atPath: side), let n = s.guide, n != g {
                    let to = (resolve(n, root) as NSString).deletingPathExtension + ".json"
                    if !fm.fileExists(atPath: to) { try? fm.copyItem(atPath: side, toPath: to) }
                }
            }
            s.still = s.still.map { bring($0, "video stills") }
            s.chosen_take = s.chosen_take.map { bring($0, "sound/takes") }
            s.flags = Dictionary(s.flags.map { (map[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
            p.scenes[i] = s
        }
        p.files.prompts = p.files.prompts.map { bring($0, "prompts") }
        p.files.voice = p.files.voice.map { bring($0, "voice") }
        p.files.stills = p.files.stills.map { bring($0, "video stills") }
        p.files.finals = p.files.finals.map { bring($0, "finals") }
        p.files.sound = p.files.sound.map { bring($0, "sound") }
        return rep
    }

    /// the sentence shown for a scene: its first narration file (lines starting with # left out), else the text in the .TEL.
    /// A long file (a script, not a sentence) never replaces a sentence that is there.
    static func sentence(_ s: TelScene, root: String) -> String {
        if let n = s.narration.first, (n as NSString).pathExtension.lowercased() != "rtf",
           let raw = try? String(contentsOfFile: resolve(n, root), encoding: .utf8) {
            let t = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }.joined(separator: " ")
            if !t.isEmpty && (s.text.isEmpty || t.count <= max(400, s.text.count * 2)) { return t }
        }
        return s.text
    }
}
