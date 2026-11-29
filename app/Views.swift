import SwiftUI

// The window: 1 the episode and the line, 2 the text to read (large, lit like MA Reader), 3 LISTEN · RECORD · CHOOSE.
// One title only: the system title bar carries "Teleprompter (Mantra)"; nothing in the page repeats it.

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
}

func secs(_ v: Double?) -> String { v.map { String(format: "%.1f s", $0) } ?? "–" }

struct PrompterView: View {
    @EnvironmentObject var rig: Rig
    var body: some View {
        GeometryReader { geo in
            let w = max(300, geo.size.width - 32)
            VStack(alignment: .leading, spacing: 12) {
                header
                lineList.frame(maxHeight: min(200, geo.size.height * 0.28))
                Divider().background(Ink.dim)
                ScrollView { readText(width: w).frame(width: w, alignment: .leading) }
                    .frame(maxHeight: .infinity)
                durations
                takeChips
                controls
                footer
            }
            .padding(16)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .background(Ink.ground)
        .foregroundStyle(Ink.text)
        .onAppear { rig.loadEpisodes() }
    }

    // 1 the episode, line or whole, the magnets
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
            } label: {
                Text(rig.episode.map { "\($0.episode)  \($0.title)" } ?? "Episode").lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Episode")
            Picker("", selection: $rig.whole) {
                Text("LINE").tag(false)
                Text("WHOLE EPISODE").tag(true)
            }
            .pickerStyle(.segmented).fixedSize()
            .disabled(rig.recording)
            .accessibilityLabel("Line or whole episode")
            Spacer(minLength: 4)
            Button(action: { rig.toggleMagnets() }) {
                Text("MAGNETS").font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(rig.snapped ? Ink.green : Ink.dim)
            }
            .buttonStyle(.plain)
            .help("Blue Cat's PatchWork on the left, Sound Recorder (Mantra) on the right, stuck to this window as one piece")
            .accessibilityLabel(rig.snapped ? "Magnets on" : "Magnets off")
            .accessibilityIdentifier("magnets")
        }
    }

    var lineList: some View {
        ScrollViewReader { sv in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array((rig.episode?.lines ?? []).enumerated()), id: \.element.id) { i, l in
                        let mine = rig.takes.filter { $0.line == l.id }
                        let chosen = mine.first { $0.chosen }
                        Button(action: { rig.select(i) }) {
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

    // 2 the text, large, the sentence yellow and the word red
    func readText(width: CGFloat) -> some View {
        let size = max(24, min(56, width / 13))
        let lines: [Line] = rig.whole ? (rig.episode?.lines ?? []) : (rig.line.map { [$0] } ?? [])
        return VStack(alignment: .leading, spacing: size * 0.6) {
            if lines.isEmpty { Text(rig.episode == nil ? "Open an episode." : "This episode has no spoken lines.").foregroundStyle(Ink.dim) }
            ForEach(lines) { l in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(l.id) · \(l.mode.isEmpty ? "shot \(l.shot)" : l.mode) · \(secs(l.target))")
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.dim)
                    Text(lit(l)).font(.system(size: rig.whole ? size * 0.62 : size, weight: .regular)).lineSpacing(size * 0.18)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    func lit(_ l: Line) -> AttributedString {
        let words = l.text.split(separator: " ").map(String.init)
        let w = rig.litWord(for: l)
        let current = rig.whole ? (!rig.recording || rig.wholeLine == l.id) : true
        // the sentence around the lit word (or the whole line while it is the one to read)
        var s0 = 0, s1 = words.count - 1
        if let w {
            s0 = w; while s0 > 0, !(words[s0 - 1].hasSuffix(".") || words[s0 - 1].hasSuffix("?") || words[s0 - 1].hasSuffix("!")) { s0 -= 1 }
            s1 = w; while s1 < words.count - 1, !(words[s1].hasSuffix(".") || words[s1].hasSuffix("?") || words[s1].hasSuffix("!")) { s1 += 1 }
        }
        var out = AttributedString()
        for (i, word) in words.enumerated() {
            var a = AttributedString(word)
            if i == w {
                a.backgroundColor = Ink.red; a.foregroundColor = .white
            } else if w != nil && i >= s0 && i <= s1 {
                a.backgroundColor = Ink.yellow; a.foregroundColor = Ink.yellowInk
            } else if rig.whole && !current {
                a.foregroundColor = Ink.dim
            }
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
        let last = rig.lineTakes.last
        let over = (last?.seconds ?? 0) > (t ?? .infinity) + 0.3
        let guide = rig.whole ? nil : rig.guides[rig.lineID]?.seconds
        return HStack(spacing: 14) {
            Text("target \(secs(t))")
            if let g = guide { Text("guide \(secs(g))").foregroundStyle(g > (t ?? .infinity) + 0.25 ? Ink.amber : Ink.dim) }
            if rig.recording { Text(String(format: "● %.1f s", rig.elapsed)).foregroundStyle(rig.elapsed > (t ?? .infinity) ? Ink.red : Ink.red.opacity(0.85)) }
            else if let l = last { Text("last take \(secs(l.seconds))").foregroundStyle(over ? Ink.amber : Ink.green) }
        }
        .font(.system(size: 13, design: .monospaced))
    }

    var takeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(rig.lineTakes) { t in
                    let over = t.seconds > (t.target ?? .infinity) + 0.3
                    Button(action: { rig.playTake(t) }) {
                        Text("\(rig.playingTake == t.file ? "▶ " : "")take \(t.take) · \(String(format: "%.2f", t.seconds)) s\(t.chosen ? " ✓" : "")")
                            .font(.system(size: 12, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).stroke(t.chosen ? Ink.green : (over ? Ink.amber : Ink.dim), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Choose this take") { rig.choose(t.file) } }
                    .accessibilityLabel("Take \(t.take) of \(t.line)")
                }
            }
        }
        .frame(height: rig.lineTakes.isEmpty ? 0 : 28)
    }

    // 3 the workflow: LISTEN, RECORD, CHOOSE
    var controls: some View {
        HStack(spacing: 18) {
            Spacer(minLength: 0)
            step(1, rig.makingGuide ? "MAKING…" : (rig.hasGuide || rig.whole ? (rig.guidePlaying ? "STOP" : "LISTEN") : "MAKE GUIDE"),
                 on: rig.guidePlaying, colour: Ink.orange, id: "listen") { rig.toggleGuide() }
                .disabled(rig.recording || rig.whole)
            step(2, rig.recording ? "STOP" : (rig.starting ? "…" : "RECORD"), on: rig.recording, colour: Ink.red, id: "record") { rig.toggleRecord() }
            step(3, "CHOOSE", on: rig.lineTakes.contains { $0.chosen }, colour: Ink.green, id: "choose") { rig.choose() }
                .disabled(rig.recording || rig.lineTakes.isEmpty)
            Spacer(minLength: 0)
        }
    }

    func step(_ n: Int, _ word: String, on: Bool, colour: Color, id: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Text("\(n)").font(.system(size: 13, weight: .bold)).frame(width: 24, height: 24)
                    .background(Circle().fill(on ? colour : Ink.panel)).foregroundStyle(on ? Color.black : Ink.text)
                Text(word).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(on ? colour : Ink.text)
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
            HStack(spacing: 10) {
                Menu {
                    ForEach(rig.sources, id: \.self) { s in
                        Button(s == PATCHWORK ? "Blue Cat's PatchWork (its own sound)" : s) { rig.setSource(s) }
                    }
                } label: {
                    Text("record from: " + (rig.source == PATCHWORK ? "PatchWork" : rig.source)).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(rig.recording)
                .accessibilityLabel("Record from")
                Spacer()
                Text("Space listen · R record · C choose · ← → line · ↑ ↓ episode · v\(VERSION)").foregroundStyle(Ink.dim)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .font(.system(size: 11))
    }
}
