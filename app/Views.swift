import SwiftUI
import AVKit

// The window, one numbered workflow (interface-as-numbered-workflow): 1 PLAY · 2 RECORD · 3 LISTEN · 4 APPROVE · price.
// Above it the clip (9:16) beside the line to read (large, MA Reader's highlight). One title only: the system title bar.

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

/// a horseshoe magnet, drawn (no symbol font needed): lit when attaching is on, dim when off
struct MagnetGlyph: View {
    let on: Bool
    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height, t = w * 0.26
            var u = Path()
            u.move(to: CGPoint(x: t / 2, y: 0))
            u.addLine(to: CGPoint(x: t / 2, y: h - w / 2))
            let r = (w - t) / 2, cx = w / 2, cy = h - w / 2, k: CGFloat = 0.5523 * r     // the bend: two quarter circles
            u.addCurve(to: CGPoint(x: cx, y: cy + r), control1: CGPoint(x: cx - r, y: cy + k), control2: CGPoint(x: cx - k, y: cy + r))
            u.addCurve(to: CGPoint(x: cx + r, y: cy), control1: CGPoint(x: cx + k, y: cy + r), control2: CGPoint(x: cx + r, y: cy + k))
            u.addLine(to: CGPoint(x: w - t / 2, y: 0))
            c.stroke(u, with: .color(on ? Ink.red : Ink.dim), style: StrokeStyle(lineWidth: t))
            let tip = h * 0.22
            c.fill(Path(CGRect(x: 0, y: 0, width: t, height: tip)), with: .color(on ? .white : Ink.dim.opacity(0.7)))
            c.fill(Path(CGRect(x: w - t, y: 0, width: t, height: tip)), with: .color(on ? .white : Ink.dim.opacity(0.7)))
        }
    }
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
    var body: some View {
        GeometryReader { geo in
            let w = max(300, geo.size.width - 20)
            let videoH = max(200, min(geo.size.height * 0.56, (w * 0.42) * 16 / 9))
            VStack(alignment: .leading, spacing: 8) {
                header
                HStack(alignment: .top, spacing: 14) {
                    if !rig.whole { video.frame(width: videoH * 9 / 16, height: videoH) }
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView { readText(width: rig.whole ? w : max(160, w - videoH * 9 / 16 - 14)) }
                        durations
                    }
                    .frame(height: videoH)
                }
                lineList.frame(maxHeight: .infinity)
                chips
                resolution
                controls
                footer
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

    var header: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(Array(Set(rig.episodes.map(\.series))).sorted(), id: \.self) { s in
                    Section(s.replacingOccurrences(of: "_", with: " ")) {
                        ForEach(rig.episodes.filter { $0.series == s }) { e in
                            Button("\(e.episode)  \(e.title)") { rig.open(e.episode) }
                        }
                    }
                }
            } label: { Text(rig.episode.map { "\($0.episode)  \($0.title)" } ?? "Episode").lineLimit(1) }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Episode")
            Picker("", selection: Binding(get: { rig.whole }, set: { rig.setWhole($0) })) {
                Text("LINE").tag(false)
                Text("WHOLE EPISODE").tag(true)
            }
            .pickerStyle(.segmented).fixedSize()
            .disabled(rig.busy)
            .accessibilityLabel("Line or whole episode")
            Spacer(minLength: 4)
            // the yellow word while a permission is off (kits/permissions, swift-apps.md): a click = enable it
            ForEach(rig.missing, id: \.self) { p in
                Button(action: { rig.openPermission(p) }) {
                    Text(Permissions.word(p)).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Ink.permission)
                }
                .buttonStyle(.plain)
                .help("\(p) is off: a click opens its switch in System Settings")
                .accessibilityLabel("Permission \(p)")
                .accessibilityIdentifier("permission-\(p)")
            }
            // the magnet: lit = windows attach when they touch; click = on / off; hold or its menu: default arrangement
            // v7: a drawn view (a Menu label drops custom drawing on macOS): click = on / off, hold = default arrangement,
            // right click = its menu
            MagnetGlyph(on: rig.snapped).frame(width: 18, height: 18).padding(4).contentShape(Rectangle())
                .onTapGesture { rig.toggleMagnets() }
                .onLongPressGesture(minimumDuration: 0.7) { rig.defaultArrangement() }
                .contextMenu {
                    Button(rig.snapped ? "Magnets off" : "Magnets on") { rig.toggleMagnets() }
                    Button("Default arrangement") { rig.defaultArrangement() }
                }
                .help(rig.snapped ? "Magnets on: Sound Recorder and PatchWork stick to any edge they touch (\(rig.attachedIDs.count) attached). Click: off. Hold: default arrangement."
                                  : "Magnets off: the windows move freely. Click: on. Hold: default arrangement.")
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(rig.snapped ? "Magnets on" : "Magnets off")
                .accessibilityIdentifier("magnets")
                .accessibilityAction { rig.toggleMagnets() }
                .accessibilityAction(named: "Default arrangement") { rig.defaultArrangement() }
        }
    }

    var video: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.black)
            if rig.showing != nil { PlayerPane(player: rig.player) }
            else if let f = rig.frame, let img = NSImage(contentsOfFile: f) {
                // voice first: the start frame as a still until the clip is generated with his take
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Start frame")
            } else {
                Text(rig.lineInfo ? "The start frame of this line is not made yet.\nPLAY reads it with the guide voice." : "")
                    .font(.system(size: 12)).foregroundStyle(Ink.dim).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if rig.phase == .recording {
                Text("● REC").font(.system(size: 14, weight: .heavy, design: .monospaced)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Ink.red)).padding(8)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(rig.phase == .recording ? Ink.red : Color.clear, lineWidth: 4))
        .clipShape(RoundedRectangle(cornerRadius: 4))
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
                                Text(chosen.map { String(format: "✓ %.1f", $0.seconds) } ?? (mine.isEmpty ? "" : "\(mine.count) take\(mine.count == 1 ? "" : "s")"))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(chosen != nil ? Ink.green : Ink.dim).frame(width: 64, alignment: .trailing)
                            }
                            .padding(.vertical, 3).padding(.horizontal, 6)
                            .background(!rig.whole && i == rig.index ? Ink.panel : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(l.id)
                        .accessibilityLabel("Line \(l.id)")
                    }
                }
            }
            .onChange(of: rig.index) { _, _ in if let id = rig.line?.id { withAnimation { sv.scrollTo(id, anchor: .center) } } }
        }
    }

    func readText(width: CGFloat) -> some View {
        let size = max(22, min(52, width / 11))
        let lines: [Line] = rig.whole ? (rig.episode?.lines ?? []) : (rig.line.map { [$0] } ?? [])
        return VStack(alignment: .leading, spacing: size * 0.6) {
            if lines.isEmpty { Text(rig.episode == nil ? "Open an episode." : "This episode has no spoken lines.").foregroundStyle(Ink.dim) }
            ForEach(lines) { l in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(l.id) · \(l.mode.isEmpty ? "shot \(l.shot)" : l.mode) · \(secs(l.target))")
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.dim)
                    Text(lit(l)).font(.system(size: rig.whole ? size * 0.6 : size)).lineSpacing(size * 0.18)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    func lit(_ l: Line) -> AttributedString {
        let words = l.text.split(separator: " ").map(String.init)
        let w = rig.litWord(for: l)
        let current = rig.whole ? (!rig.recording || rig.wholeLine == l.id) : true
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
            else if rig.whole && !current { a.foregroundColor = Ink.dim }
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
        let t = rig.target
        let clipS = rig.whole ? nil : rig.clip?.seconds
        let take = rig.takes.first { $0.file == rig.selected }
        let limit = clipS ?? t ?? .infinity
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text("shot \(secs(t))")
                if let c = clipS { Text("clip \(secs(c))") }
                if let g = rig.whole ? nil : rig.guides[rig.lineID]?.seconds { Text("guide \(secs(g))").foregroundStyle(g > (t ?? .infinity) + 0.25 ? Ink.amber : Ink.dim) }
            }
            if rig.phase == .recording { Text(String(format: "● %.1f s", rig.elapsed)).foregroundStyle(Ink.red) }
            else if let k = take {
                Text("take \(k.take) · \(String(format: "%.2f", k.seconds)) s").foregroundStyle(k.seconds > limit + 0.2 ? Ink.amber : Ink.green)
                if let q = rig.quotes[k.file], let c = q.seconds, q.road != "A" { Text("charged for \(fmt(c)) s (whole seconds, 4 at least)").foregroundStyle(Ink.dim).font(.system(size: 11, design: .monospaced)) }
            }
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
                if let c = rig.clip, c.versions.count > 1 {
                    Text("clip:").font(.system(size: 11)).foregroundStyle(Ink.dim).padding(.leading, 8)
                    ForEach(Array(c.versions.enumerated()), id: \.offset) { i, p in
                        Button(action: { rig.showVersion(p) }) {
                            Text(i == 0 ? "v1 guide" : "v\(i + 1)").font(.system(size: 12, design: .monospaced))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(rig.showing == p ? Ink.green : Ink.dim, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(i == 0 ? "Clip version 1, guide voice" : "Clip version \(i + 1)")
                    }
                }
            }
        }
        .frame(height: rig.lineTakes.isEmpty && (rig.clip?.versions.count ?? 0) < 2 ? 0 : 28)
    }

    var controls: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            step(1, rig.makingGuide ? "MAKING…" : (rig.phase == .playing ? "STOP" : "PLAY"), on: rig.phase == .playing, colour: Ink.orange, id: "play") { rig.togglePlay() }
                .disabled(rig.whole || !(rig.phase == .idle || rig.phase == .playing))
            step(2, rig.phase == .recording ? "STOP" : (rig.phase.isCountdown ? "…" : "RECORD"), on: rig.phase == .recording || rig.phase.isCountdown, colour: Ink.red, id: "record") { rig.record() }
                .disabled(!(rig.phase == .idle || rig.phase == .recording || rig.phase.isCountdown))
            step(3, rig.phase == .listening ? "STOP" : "LISTEN", on: rig.phase == .listening, colour: Ink.green, id: "listen") { rig.listen() }
                .disabled(rig.selected == nil || !(rig.phase == .idle || rig.phase == .listening))
            step(4, rig.approveTitle, on: rig.phase == .sending, colour: Ink.amber, id: "approve") { rig.approve() }
                .disabled(!rig.canApprove)
            Spacer(minLength: 0)
        }
    }

    /// the resolution beside the price (the quotes differ a lot: 480p, 720p, 1080p), remembered
    var resolution: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Text(rig.generateMode ? "first generation, his voice baked in:" : "replace the voice of this clip:").foregroundStyle(Ink.dim)
            Picker("", selection: Binding(get: { rig.res }, set: { rig.setRes($0) })) {
                Text("480p").tag("480p"); Text("720p").tag("720p"); Text("1080p").tag("1080p")
            }
            .pickerStyle(.segmented).fixedSize().disabled(rig.busy)
            .accessibilityLabel("Resolution")
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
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

    var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !rig.magnetText.isEmpty { Text(rig.magnetText).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true) }
            Text(rig.status).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Menu {
                    ForEach(rig.sources, id: \.self) { s in
                        Button(s == PATCHWORK ? "Blue Cat's PatchWork (its own sound)" : s) { rig.setSource(s) }
                    }
                } label: { Text("record from: " + (rig.source == PATCHWORK ? "PatchWork" : rig.source)).lineLimit(1) }
                .menuStyle(.borderlessButton).fixedSize().disabled(rig.busy)
                .accessibilityLabel("Record from")
                Toggle("picture in take", isOn: Binding(get: { rig.pictureInTake }, set: { rig.setPictureInTake($0) }))
                    .toggleStyle(.checkbox).disabled(rig.busy)
                    .help("On: the clip runs silently during the take, so you speak to the lips and the take fits the clip")
                Menu {
                    if rig.generateMode {
                        Button("B · Seedance 2.5 from the start frame (the EP00 test's road)") { rig.setRoad("B") }
                        Button("C · Seedance 2.0 Mini from the start frame (cheapest, unproven)") { rig.setRoad("C") }
                    } else {
                        Button("A · Seedance 2.5 edit, keeps the picture") { rig.setRoad("A") }
                        Button("C · Seedance 2.0 Mini guided by the clip (cheapest, unproven)") { rig.setRoad("C") }
                    }
                } label: { Text("road \(rig.road)").lineLimit(1) }
                .menuStyle(.borderlessButton).fixedSize().disabled(rig.busy)
                .accessibilityLabel("Higgsfield road")
                Spacer()
                Text("Space play/stop · R record · L listen · ← → line · v\(VERSION)").foregroundStyle(Ink.dim)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .font(.system(size: 11))
    }
}
