import Foundation

// The .TEL project (app/Project.swift) on real files in a temporary folder: new, filing by name, relative paths, Collect
// All, a moved folder, a newer format. Compiled and run by the workflow before the app is built.

var passed = 0, failed = 0
func check(_ ok: Bool, _ what: String) { if ok { passed += 1 } else { failed += 1; print("FAILED: \(what)") } }
let fm = FileManager.default
let base = Tel.clean(NSTemporaryDirectory()) + "/teltest-" + UUID().uuidString
let root = base + "/REEL T - Test", outside = base + "/outside"
func write(_ p: String, _ s: String) {
    try! fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! s.write(toFile: p, atomically: true, encoding: .utf8)
}

let file = try! Tel.create(folder: root, name: "REEL T - Test")
for f in ["prompts", "voice", "video stills", "finals", "sound"] { check(fm.fileExists(atPath: root + "/" + f), "folder \(f)") }
check((try? Tel.create(folder: root, name: "REEL T - Test")) == nil, "never over an existing .TEL")

check(Tel.number(of: "03_gate.txt") == 3, "leading number")
check(Tel.number(of: "scene07 broll.txt") == 7, "scene word")
check(Tel.number(of: "04a_host_food.txt") == 4, "a lettered clip of a scene")
check(Tel.number(of: "REEL1_scene03_gate_MiniMaxH3.mp4") == 3, "scene inside a name")
check(Tel.number(of: "11 takes - 29.11.2026.wav") == nil, "a count is not a scene")
check(Tel.number(of: "29.11.2026.txt") == nil, "a date is not a scene")
check(Tel.number(of: "REEL1_part1_0-28.7.mp3") == nil, "a part is not a scene")

// a project without scenes takes them from the numbered narration files
write(root + "/voice/01_bay.txt", "# comment\nThis bay is real.\n")
write(root + "/voice/02_wipe.txt", "Finished.")
write(root + "/voice/00_WHOLE_NARRATION.txt", "everything")
write(root + "/voice/01a_cut.mp3", "mp3")
write(root + "/prompts/scene02 broll.txt", "a prompt")
write(root + "/video stills/01_bay.png", "png")
write(root + "/sound/takes/02_S2_t01.wav", "wav")
write(root + "/finals/raw/REEL_scene01_take1.mp4", "mp4")
write(root + "/finals/raw/REEL_scene02.mp4.part", "half")
write(root + "/sound/mix.wav", "mix")
var p = try! Tel.load(file)
Tel.rescan(&p, root: root)
check(p.scenes.map(\.id) == ["01", "02"], "scenes from voice/")
check(p.scenes[0].narration == ["voice/01_bay.txt"], "narration filed, relative")
check(p.scenes[0].sound == ["voice/01a_cut.mp3"], "a cut in voice/ is the sentence's sound")
check(Tel.sentence(p.scenes[0], root: root) == "This bay is real.", "the sentence from the narration file")
check(p.scenes[1].prompts == ["prompts/scene02 broll.txt"], "prompt filed")
check(p.scenes[0].still == "video stills/01_bay.png", "still chosen")
check(p.scenes[1].takes.map(\.take) == [1], "take found")
check(p.scenes[0].clips == ["finals/raw/REEL_scene01_take1.mp4"], "clip filed")
check(p.scenes[1].clips.isEmpty, "a half download is not a clip")
check(p.files.voice == ["voice/00_WHOLE_NARRATION.txt"] && p.files.sound == ["sound/mix.wav"], "project files")
let once = p
Tel.rescan(&p, root: root)
check(p == once, "a second rescan changes nothing")
p.scenes[0].line = "S1"; p.scenes[1].line = "S2"; p.episode = "EP00"
check(Tel.match("EP00_S2_start.png", p) == 1, "episode line id")
check(Tel.match("EP01_S2_start.png", p) == nil, "another episode's line id")

// Collect All
write(outside + "/wrong face.png", "outside picture")
write(outside + "/mix.wav", "another mix")
p.scenes[1].stills = [outside + "/wrong face.png"]; p.scenes[1].still = outside + "/wrong face.png"
p.scenes[1].flags = [outside + "/wrong face.png": "wrong face"]
p.scenes[0].sound = [outside + "/mix.wav"]
p.scenes[1].sound = [outside + "/gone.wav"]
let rep = Tel.collect(&p, root: root)
check(p.scenes[1].still == "video stills/wrong face.png" && p.scenes[1].stills == ["video stills/wrong face.png"], "still collected and rewritten")
check(p.scenes[1].flags["video stills/wrong face.png"] == "wrong face", "the warning follows the file")
check(p.scenes[0].sound == ["sound/mix 2.wav"], "sound collected beside the older file")
check((try? String(contentsOfFile: root + "/sound/mix.wav", encoding: .utf8)) == "mix", "never overwritten")
check(rep.missing == [outside + "/gone.wav"], "a missing file is reported")
check(rep.copied.count == 2, "two copies")
check(fm.fileExists(atPath: outside + "/wrong face.png"), "the source stays")

// the folder moves: everything still resolves
p.scenes[1].sound = []
try! Tel.save(p, file)
let moved = base + "/moved/REEL T - Test"
try! fm.createDirectory(atPath: base + "/moved", withIntermediateDirectories: true)
try! fm.moveItem(atPath: root, toPath: moved)
let q = try! Tel.load(moved + "/REEL T - Test.TEL")
check(q == p, "read back as written")
check(Tel.references(q).allSatisfy { !$0.hasPrefix("/") && fm.fileExists(atPath: Tel.resolve($0, moved)) }, "relative paths survive the move")

// a newer format and a foreign file are refused
write(base + "/new.TEL", "{\"format\":\"\(TEL_FORMAT)\",\"version\":99,\"name\":\"x\"}")
check((try? Tel.load(base + "/new.TEL")) == nil, "newer format refused")
write(base + "/other.TEL", "{\"a\":1}")
check((try? Tel.load(base + "/other.TEL")) == nil, "not a project refused")

try? fm.removeItem(atPath: base)
print("project tests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
