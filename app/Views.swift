import SwiftUI
import AVKit

// v10 window: the still image (never goes away) with three controls under it (play, pause, repeat) beside the line to read
// (large, MA Reader's highlight); the lines (a click plays that line's guide at once); the takes of the line; the workflow
// 1 RECORD · 2 LISTEN · 3 APPROVE and, once every line is approved, 4 GENERATE CLIP with its price. Secondary settings sit
// behind the quiet gear. One title only: the system title bar.

enum Ink {
    static let ground = Color(red: 0.10, green: 0.10, blue: 0.11)
    static let panel = Color(red: 0.16, green: 0.16, blue: 0.17)
    static let text = Color(white: 0.93)
    static let dim = Color(white: 0.58)
    static let orange = Color(red: 0.843, green: 0.467, blue: 0.341)   // #D77757
    static let green = Color(red: 0.30, green: 0.80, blue: 0.45)
    static let amber = Color(red: 0.98, green: 0.72, blue: 0.20)
    static let red = Color(red: 0.886, green: 0.231, blue: 0.306)      // #e23b4e, MA Reader's word
    static let yellow = Color(red: 1.0, green: 0.851, blue: 0.231)     // #ffd93b, MA Reader's sentence
    static let yellowInk = Color(red: 0.063, green: 0.071, blue: 0.039) // #10120a
    static let permission = Color(red: 0.91, green: 0.639, blue: 0.239)  // #E8A33D, the permission word (swift-apps.md)
}

func secs(_ v: Double?) -> String { v.map { String(format: "%.1f s", $0) } ?? "–" }

struct PlayerPane: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        v.setAccessibilityLabel("Clip")
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
}

struct PrompterView: View {
    @EnvironmentObject var rig: Rig
    @State private var gearOpen = false

    var body: some View {
        GeometryReader { geo in
            let w = max(300, geo.size.width - 20)
            let stillH = max(200, min(geo.size.height * 0.56, (w * 0.42) * 16 / 9))
            VStack(alignment: .leading, spacing: 8) {
                header
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 6) {
                        still.frame(width: stillH * 9 / 16, height: stillH - 34)
                        transport
                    }
                    .frame(width: stillH * 9 / 16, height: stillH)
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView { readText(width: max(160, w - stillH * 9 / 16 - 14)) }
                        durations
                    }
                    .frame(height: stillH)
                }
                lineList.frame(maxHeight: .infinity)
                controls
                if rig.project == nil { generateButton } else { projectRow }
                Text(rig.status).font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                keyLine
                if !rig.magnetText.isEmpty { Text(rig.magnetText).font(.system(size: 11)).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .overlay(countdownOverlay)
        }
        .background(Ink.ground)
        .foregroundStyle(Ink.text)
        .onAppear { rig.loadEpisodes() }
    }

    // MARK: v16, the keys on the screen, always (Marko 29.11.2026: "Please always write on the screen keyboard shortcuts so I
    // can refresh my memory"): exactly the keys that work now; narrower windows drop the words before the keys

    var keyPairs: [(String, String)] {
        switch rig.phase {
        case .recording: return [("Space", "stop and save"), ("Esc Esc", "throw the take away")]
        case .saving: return [("", "saving the take…")]
        case .countdown: return [("Space", "stop the countdown"), ("Esc", "stop the countdown")]
        case .stitching, .generating: return [("", "working: the keys wait")]
        case .listening: return [("Space", "pause"), ("L", "stop"), ("↓", "next"), ("↑", "previous"), ("[ ]", "takes")]
        case .playing: return [("Space", "pause"), ("←", "repeat"), ("↓", "next"), ("↑", "previous"), ("R", "record"), ("L", "listen"), ("A", "approve"), ("[ ]", "takes")]
        case .paused: return [("Space", "play"), ("←", "repeat"), ("↓", "next"), ("↑", "previous"), ("R", "record"), ("L", "listen"), ("A", "approve"), ("[ ]", "takes")]
        case .idle: return [("↓", "next"), ("↑", "previous"), ("←", "repeat"), ("Space", "play"), ("R", "record"), ("L", "listen"), ("A", "approve"), ("[ ]", "takes")]
        }
    }

    var keyLine: some View {
        let full = keyPairs.map { $0.0.isEmpty ? $0.1 : "\($0.0) \($0.1)" }.joined(separator: " · ")
        let keys = keyPairs.map { $0.0.isEmpty ? $0.1 : $0.0 }.joined(separator: " ")
        return ViewThatFits(in: .horizontal) {
            Text(full).lineLimit(1).fixedSize()
            Text(keys).lineLimit(1).fixedSize()
            Text(keys).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Ink.dim)
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityLabel("Keys: " + full)
        .accessibilityIdentifier("keys")
    }

    // MARK: the top row

    var header: some View {
        HStack(spacing: 10) {
            Menu {
                projectMenuItems
                Divider()
                // v14: every episode file of the three series, read from the reels repo (a new one appears by itself);
                // an episode without spoken lines is shown but cannot be opened
                ForEach(Array(Set(rig.episodes.map(\.series))).sorted(), id: \.self) { s in
                    Section(seriesName(s)) {
                        ForEach(rig.episodes.filter { $0.series == s }) { e in
                            Button("\(seriesName(s)) · \(e.episode) \(e.title)" + (e.lines == 0 ? " (no script yet)" : "")) { rig.choose(e.episode) }
                                .disabled(e.lines == 0)
                        }
                    }
                }
            } label: { Text(rig.project.map { "Project · \($0.name)" } ?? rig.episode.map { "\(seriesName($0.series)) · \($0.episode) \($0.title)" } ?? "Episode").lineLimit(1) }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(rig.busy)
            .accessibilityLabel("Episode")
            Spacer(minLength: 4)
            if !rig.repoNote.isEmpty { Text(rig.repoNote).font(.system(size: 11)).foregroundStyle(Ink.dim).help("The reels repository could not be pulled or pushed; the pictures still work here") }
            ForEach(rig.missing, id: \.self) { p in
                Button(action: { rig.openPermission(p) }) {
                    Text(Permissions.word(p)).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.permission)
                }
                .buttonStyle(.plain)
                .help("\(p) is off: a click opens its switch in System Settings")
                .accessibilityLabel("Permission \(p)")
                .accessibilityIdentifier("permission-\(p)")
            }
            ViewThatFits(in: .horizontal) {
                companionButtons(["SOUND RECORDER", "BLUE CAT"])
                companionButtons(["RECORDER", "BLUE CAT"])
                companionButtons(["REC", "BC"])
            }
            // the gear: the less important settings (quiet, the weight of the magnet: mantra-design-language.md)
            Button(action: { gearOpen.toggle() }) {
                Image(systemName: "gearshape").font(.system(size: 13, weight: .regular)).foregroundStyle(Ink.text)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $gearOpen, arrowEdge: .bottom) { gear }
            .help("Settings: resolution, road, input, guide voice, countdown")
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("settings")
            MagnetGlyph(on: rig.snapped, ink: Ink.text).frame(width: 13, height: 15).padding(4).contentShape(Rectangle())
                .onTapGesture { rig.toggleMagnets() }
                .onLongPressGesture(minimumDuration: 0.7) { rig.defaultArrangement() }
                .contextMenu {
                    Button(rig.snapped ? "Magnets off" : "Magnets on") { rig.toggleMagnets() }
                    Button("Default arrangement") { rig.defaultArrangement() }
                }
                .help(rig.snapped ? "Magnets on (\(rig.attachedIDs.count) attached). Click: off. Hold: default arrangement."
                                  : "Magnets off. Click: on. Hold: default arrangement.")
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(rig.snapped ? "Magnets on" : "Magnets off")
                .accessibilityIdentifier("magnets")
                .accessibilityAction { rig.toggleMagnets() }
                .accessibilityAction(named: "Default arrangement") { rig.defaultArrangement() }
        }
    }

    func companionButtons(_ words: [String]) -> some View {
        HStack(spacing: 10) {
            ForEach(Array(zip([recorderApp.id, patchApp.id], words)), id: \.0) { id, w in
                Button(action: { rig.bring(id) }) {
                    Text(w).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.dim).lineLimit(1).fixedSize()
                }
                .buttonStyle(.plain)
                .help(id == patchApp.id ? "Bring Blue Cat's PatchWork to the front (starts it if needed)" : "Bring Sound Recorder (Mantra) to the front (starts it if needed)")
                .accessibilityLabel(id == patchApp.id ? "Bring Blue Cat's PatchWork to the front" : "Bring Sound Recorder to the front")
                .accessibilityIdentifier("front-" + id)
            }
        }
    }

    var gear: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.system(size: 13, weight: .semibold))
            row("Resolution") {
                Picker("", selection: Binding(get: { rig.res }, set: { rig.setRes($0) })) {
                    Text("480p").tag("480p"); Text("720p").tag("720p"); Text("1080p").tag("1080p")
                }.pickerStyle(.segmented).fixedSize()
            }
            row("Generation") {
                Picker("", selection: Binding(get: { rig.road }, set: { rig.setRoad($0) })) {
                    Text("Seedance 2.5").tag("B"); Text("Seedance 2.0 Mini (cheaper, unproven)").tag("C")
                }.pickerStyle(.menu).fixedSize()
            }
            row("Record from") {
                Picker("", selection: Binding(get: { rig.source }, set: { rig.setSource($0) })) {
                    ForEach(Array(Set(rig.sources + [rig.source])).sorted(), id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.menu).fixedSize()
            }
            row("Guide voice") {
                Picker("", selection: Binding(get: { rig.guideVoice }, set: { rig.setGuideVoice($0) })) {
                    ForEach(VOICES, id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.menu).fixedSize()
            }
            row("Countdown") {
                Picker("", selection: Binding(get: { rig.countdownLength }, set: { rig.setCountdown($0) })) {
                    Text("3").tag(3); Text("5").tag(5); Text("10").tag(10)
                }.pickerStyle(.segmented).fixedSize()
            }
            Text("Keys: ↓ next sentence · ↑ previous · ← this sentence again · Space pause / play, while recording stop and save · R record (countdown) · L listen · A approve · [ ] takes · Esc stop the countdown, twice: throw a take away")
                .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            Text("Sound Recorder: " + (rig.doorFunctions.contains("remote.on") ? (rig.remoteOn ? "remote mode on" : "remote mode ready") : "no remote mode in this version")
                 + (rig.doorFunctions.contains("takes.export") ? ", joins the takes itself" : ", the takes are joined here"))
                .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 380)
        .disabled(rig.busy)
    }

    func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack { Text(label).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 96, alignment: .leading); content() }
    }

    // MARK: the still and its three controls

    var still: some View {
        ZStack {
            Rectangle().fill(Color.black)
            if rig.showing != nil { PlayerPane(player: rig.player) }
            else if let f = rig.frame, let img = NSImage(contentsOfFile: f) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).accessibilityLabel("Reference frame")
            } else {
                Text(rig.frameNote.isEmpty ? "" : rig.frameNote).font(.system(size: 11)).foregroundStyle(Ink.dim)
                    .multilineTextAlignment(.center).padding(10)
            }
            if rig.showing == nil && !rig.frameSize.isEmpty {
                VStack { Spacer(); Text(rig.frameSize).font(.system(size: 10)).foregroundStyle(Ink.dim).padding(4) }
            }
            if rig.showing == nil, let w = rig.stillWarning {
                VStack { Spacer(); Text(w.uppercased()).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(Ink.permission)
                    .multilineTextAlignment(.center).padding(6).background(Color.black.opacity(0.75)).padding(6) }
            }
            if rig.phase == .recording {
                VStack { HStack {
                    Text("● REC").font(.system(size: 14, weight: .heavy, design: .monospaced)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Ink.red)).padding(8)
                    Spacer() }; Spacer() }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(rig.phase == .recording ? Ink.red : Color.clear, lineWidth: 4))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        // v14: a picture dropped on the still becomes the frame (as the camera does)
        .onDrop(of: [.fileURL], isTargeted: nil) { items in
            guard !rig.busy, let item = items.first else { return false }
            _ = item.loadObject(ofClass: URL.self) { u, _ in
                if let u, NSImage(contentsOf: u) != nil { DispatchQueue.main.async { rig.setPicture(u.path) } }
            }
            return true
        }
    }

    /// play, pause, repeat: and that's all (Marko, 29.11.2026)
    var transport: some View {
        HStack(spacing: 22) {
            tButton("play.fill", on: rig.phase == .playing, label: "Play", id: "play") { rig.play() }.help("Play (Space); ← from the beginning")
            tButton("pause.fill", on: rig.phase == .paused, label: "Pause", id: "pause") { rig.pause() }.help("Pause (Space)")
            tButton("repeat", on: rig.loop, label: rig.loop ? "Repeat on" : "Repeat off", id: "repeat") { rig.toggleRepeat() }.help("Repeat the sentence (← plays it again from the beginning)")
            // v14: the camera (quiet, the weight of the gear): another picture for this frame; right click: the picture before
            Button(action: { rig.choosePicture() }) {
                Image(systemName: "camera").font(.system(size: 13, weight: .regular)).foregroundStyle(Ink.dim).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Choose another picture…") { rig.choosePicture() }
                Button("Previous picture") { rig.previousPicture() }
            }
            .help("Another picture for this frame (also by dropping it on the picture). Right click: the picture before.")
            .accessibilityLabel("Choose another picture")
            .accessibilityIdentifier("camera")
            if !rig.clips.isEmpty {
                Button(action: { rig.showing == nil ? rig.showClip(rig.clips.last!) : rig.showStill() }) {
                    Text(rig.showing == nil ? "CLIP" : "STILL").font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.dim)
                }
                .buttonStyle(.plain)
                .contextMenu { ForEach(rig.clips, id: \.self) { c in Button((c as NSString).lastPathComponent) { rig.showClip(c) } } }
                .help(rig.showing == nil ? "Show the generated clip in the player (right click: choose one)" : "Back to the still image")
                .accessibilityIdentifier("clip-or-still")
            }
        }
        .frame(height: 28)
        .disabled(rig.recording || rig.phase.isCountdown || rig.phase == .generating)
    }

    func tButton(_ symbol: String, on: Bool, label: String, id: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 14, weight: .regular)).foregroundStyle(on ? Color.white : Ink.dim).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder var countdownOverlay: some View {
        if case .countdown(let n) = rig.phase {
            ZStack {
                Color.black.opacity(0.45)
                Text("\(n)").font(.system(size: 220, weight: .heavy, design: .rounded))
                    .foregroundStyle(n == 0 ? Ink.red : .white)
                    .accessibilityLabel("Countdown \(n)")
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: the lines

    var lineList: some View {
        ScrollViewReader { sv in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array((rig.episode?.lines ?? []).enumerated()), id: \.element.id) { i, l in
                        let mine = rig.takes.filter { $0.line == l.id }
                        let chosen = mine.first { $0.chosen }
                        Button(action: { rig.selectLine(i) }) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(l.id).font(.system(size: 12, weight: .bold, design: .monospaced)).frame(width: 38, alignment: .leading)
                                Text(l.text).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text(secs(l.target)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.dim)
                                takeMenu(l, mine, chosen).frame(minWidth: 96, alignment: .trailing)
                            }
                            .padding(.vertical, 3).padding(.horizontal, 6)
                            .background(i == rig.index ? Ink.panel : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(l.id)
                        .accessibilityLabel("Line \(l.id)")
                        .accessibilityIdentifier("line-\(l.id)")
                    }
                }
            }
            .onChange(of: rig.index) { _, _ in if let id = rig.line?.id { withAnimation { sv.scrollTo(id, anchor: .center) } } }
        }
    }

    /// v15: the takes of one sentence under ONE control: how many and which is selected; its drop down lists them
    /// (number, length, time, ✓ on the approved one), chooses one, or moves one to the Trash
    @ViewBuilder func takeMenu(_ l: Line, _ mine: [Take], _ chosen: Take?) -> some View {
        if mine.isEmpty {
            Text("").frame(width: 96)   // the same width with or without takes
        } else {
            let sorted = mine.sorted { $0.take < $1.take }
            let sel = sorted.first { $0.file == rig.selected } ?? chosen ?? sorted.last!
            Menu {
                ForEach(sorted) { t in
                    Button("take \(t.take) · \(String(format: "%.2f", t.seconds)) s · \(t.date.split(separator: " ").last.map(String.init) ?? "")\(t.chosen ? "  ✓ approved" : "")") { rig.selectTake(t) }
                }
                Divider()
                Menu("Move a take to the Trash") {
                    ForEach(sorted) { t in Button("take \(t.take)\(t.chosen ? " (the approved one)" : "")") { rig.deleteTake(t) } }
                }
            } label: {
                Text("\(chosen != nil ? "✓ " : "")t\(sel.take) of \(mine.count)")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(chosen != nil ? Ink.green : Ink.dim)
            }
            .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
            .disabled(rig.recording || rig.phase.isCountdown)
            .help("The takes of \(l.id): choose one for L (listen) and A (approve); [ ] step through them")
            .accessibilityLabel("Takes of \(l.id)")
            .accessibilityIdentifier("takes-\(l.id)")
        }
    }

    func readText(width: CGFloat) -> some View {
        let size = max(22, min(52, width / 11))
        return VStack(alignment: .leading, spacing: 4) {
            if let l = rig.line {
                Text("\(l.id) · \(l.mode.isEmpty ? "shot \(l.shot)" : l.mode) · \(secs(l.target))\(rig.makingGuide == l.id ? " · making the guide…" : "")")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.dim)
                Text(lit(l)).font(.system(size: size)).lineSpacing(size * 0.18).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(rig.episode == nil ? "Open an episode." : "This episode has no spoken lines.").foregroundStyle(Ink.dim)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    func lit(_ l: Line) -> AttributedString {
        let words = l.text.split(separator: " ").map(String.init)
        let w = rig.litWord(for: l)
        let end: (String) -> Bool = { $0.hasSuffix(".") || $0.hasSuffix("?") || $0.hasSuffix("!") }
        var s0 = 0, s1 = words.count - 1
        if let w {
            s0 = w; while s0 > 0, !end(words[s0 - 1]) { s0 -= 1 }
            s1 = w; while s1 < words.count - 1, !end(words[s1]) { s1 += 1 }
        }
        var out = AttributedString()
        for (i, word) in words.enumerated() {
            var a = AttributedString(word)
            if i == w { a.backgroundColor = Ink.red; a.foregroundColor = .white }
            else if w != nil && i >= s0 && i <= s1 { a.backgroundColor = Ink.yellow; a.foregroundColor = Ink.yellowInk }
            out += a
            if i < words.count - 1 {
                var sp = AttributedString(" ")
                if w != nil && i >= s0 && i < s1 && i != w && i + 1 != w { sp.backgroundColor = Ink.yellow }
                out += sp
            }
        }
        return out
    }

    var durations: some View {
        let t = rig.line?.target
        let take = rig.takes.first { $0.file == rig.selected }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text("shot \(secs(t))")
                if let g = rig.guides[rig.lineID]?.seconds { Text("guide \(secs(g))").foregroundStyle(g > (t ?? .infinity) + 0.25 ? Ink.amber : Ink.dim) }
            }
            if rig.phase == .recording { Text(String(format: "● %.1f s", rig.elapsed)).foregroundStyle(Ink.red) }
            else if let k = take { Text("take \(k.take) · \(String(format: "%.2f", k.seconds)) s\(k.chosen ? " ✓" : "")").foregroundStyle(k.chosen ? Ink.green : Ink.text) }
        }
        .font(.system(size: 13, design: .monospaced))
    }

    var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(rig.lineTakes) { t in
                    let on = rig.selected == t.file
                    Button(action: { rig.selectTake(t) }) {
                        Text("take \(t.take) · \(String(format: "%.2f", t.seconds)) s\(t.chosen ? " ✓" : "")")
                            .font(.system(size: 12, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Ink.panel : Color.clear))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Ink.orange : Ink.dim, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Take \(t.take) of \(t.line)")
                }
            }
        }
        .frame(height: rig.lineTakes.isEmpty ? 0 : 28)
    }

    // MARK: the workflow

    var controls: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            step(1, rig.phase == .recording ? "STOP · Space" : (rig.phase.isCountdown ? "…" : "RECORD · R"), on: rig.phase == .recording || rig.phase.isCountdown, colour: Ink.red, id: "record") { rig.record() }
                .help("R: countdown, then record this sentence; Space stops and saves; Esc twice throws the take away")
                .disabled(!(rig.phase == .idle || rig.phase == .playing || rig.phase == .paused || rig.phase == .recording || rig.phase.isCountdown))
            step(2, rig.phase == .listening ? "STOP · L" : "LISTEN · L", on: rig.phase == .listening, colour: Ink.green, id: "listen") { rig.listen() }
                .help("L: the selected take of this sentence; Space pauses")
                .disabled(rig.selected == nil || rig.recording || rig.phase.isCountdown || rig.phase == .generating)
            step(3, "APPROVE · A", on: rig.lineTakes.contains { $0.chosen && $0.file == rig.selected }, colour: Ink.green, id: "approve") { rig.approve() }
                .help("A: this take becomes the sentence's approved one")
                .disabled(rig.selected == nil || rig.busy)
            Spacer(minLength: 0)
        }
    }

    var generateButton: some View {
        HStack {
            Spacer(minLength: 0)
            step(4, rig.generateTitle, on: rig.phase == .generating, colour: Ink.amber, id: "generate") { rig.generate() }
                .disabled(!rig.canGenerate)
            Spacer(minLength: 0)
        }
    }

    func step(_ n: Int, _ word: String, on: Bool, colour: Color, id: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Text("\(n)").font(.system(size: 13, weight: .bold)).frame(width: 24, height: 24)
                    .background(Circle().fill(on ? colour : Ink.ground)).foregroundStyle(on ? Color.black : Ink.text)
                Text(word).font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(on ? colour : Ink.text)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Ink.panel))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(word.capitalized)
        .accessibilityIdentifier(id)
    }
}
