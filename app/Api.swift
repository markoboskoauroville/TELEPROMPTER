import Foundation
import Network

// The local door of Teleprompter (Mantra): JSON over HTTP on 127.0.0.1, port claimed as "teleprompter" in MANTRA_PORTS
// (usually 8967; ~/.config/mantra-ports.json). The same functions as the window, for a session or Queen:
//   GET  /status                       version, episode, line, whole, recording, elapsed, source, magnets, status text
//   GET  /episodes                     every episode of the reels repository
//   GET  /takes[?episode=EP00]         the takes of the open (or named) episode, with the chosen ones
//   POST /open {episode}               open an episode
//   POST /line {line} | {whole:true}   choose a line, or the whole-episode take
//   POST /play                         1 the clip (with the guide voice when it has no sound), or stop
//   POST /record/start, /record/stop   2 the countdown and the take through Sound Recorder (Mantra), Space's stop
//   POST /listen, /take {file}         3 the take over the silent clip; which take
//   POST /approve {dry_run} | {confirm:"spend"}   4 the Higgsfield job (dry_run stops before the paid call)
//   POST /settings {picture_in_take, road, resolution}
//   POST /magnets {on}, /magnets/default, /permission {name}, /front/recorder, /front/patchwork; GET /companions  (the magnet, its default arrangement, the yellow word)
//   POST /magnets {on}                 PatchWork and Sound Recorder stuck to the window, or free
//   POST /source {source}              "patchwork" or an input device's name
/// an optional as JSON: the value, or null
func j(_ v: Any?) -> Any { v ?? NSNull() }

final class Api {
    static let shared = Api()
    private(set) var port: UInt16 = 8967
    private var listener: NWListener?
    private let q = DispatchQueue(label: "api")

    func start() {
        port = Ports.claim("teleprompter", 8967, health: "/status")
        guard listener == nil, let p = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: p)
        guard let l = try? NWListener(using: params) else { return }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        l.start(queue: q); listener = l
    }

    private func handle(_ c: NWConnection) { c.start(queue: q); read(c, Data()) }

    private func read(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { c.cancel(); return }
            var buf = acc; if let d = data { buf.append(d) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
                let len = head.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") })
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                if buf.count - r.upperBound >= len || done || err != nil { self.answer(c, head, Data(buf[r.upperBound...])); return }
            } else if done || err != nil || buf.count > 1_000_000 { c.cancel(); return }
            self.read(c, buf)
        }
    }

    private func answer(_ c: NWConnection, _ head: String, _ body: Data) {
        let first = head.components(separatedBy: "\r\n").first ?? ""
        let parts = first.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let target = parts.dropFirst().first.map(String.init) ?? "/"
        let comps = URLComponents(string: "http://x" + target)
        let path = comps?.path ?? "/"
        var args = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        for item in comps?.queryItems ?? [] { args[item.name] = item.value }
        let out = DispatchQueue.main.sync { self.call(method, path, args) }
        let json = (try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        let h = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(h.utf8) + json, completion: .contentProcessed { _ in c.cancel() })
    }

    private func takeJSON(_ t: Take) -> [String: Any] {
        ["file": t.file, "line": t.line, "take": t.take, "seconds": t.seconds, "target": j(t.target),
         "peak_dbfs": j(t.peak), "chosen": t.chosen, "date": t.date, "source": t.source]
    }

    private func call(_ method: String, _ path: String, _ a: [String: Any]) -> [String: Any] {
        let r = Rig.shared
        switch path {
        case "/status", "/":
            return ["ok": true, "app": APP_NAME, "version": VERSION, "port": Int(port), "repo": r.repo,
                    "episode": j(r.episode?.episode), "title": j(r.episode?.title),
                    "line": r.lineID, "whole": r.whole, "target": j(r.target),
                    "lines": (r.episode?.lines ?? []).map { (l: Line) -> [String: Any] in ["id": l.id, "shot": l.shot, "text": l.text, "target": j(l.target), "mode": l.mode] },
                    "phase": "\(r.phase)", "recording": r.recording, "elapsed": (r.elapsed * 100).rounded() / 100,
                    "clip": j(r.clip?.path), "clip_seconds": j(r.clip?.seconds), "clip_versions": r.clip?.versions ?? [], "showing": j(r.showing),
                    "selected_take": j(r.selected), "approve": r.approveTitle, "can_approve": r.canApprove,
                    "picture_in_take": r.pictureInTake, "road": r.road, "resolution": r.res,
                    "mode": r.generateMode ? "generate" : "replace", "frame": j(r.frame),
                    "guides": Array(r.guides.keys).sorted(), "source": r.source, "magnets": r.magnetState, "status": r.status,
                    "takes_dir": r.takesDir]
        case "/episodes":
            return ["ok": true, "episodes": r.episodes.map { (e: EpisodeRef) -> [String: Any] in ["episode": e.episode, "title": e.title, "series": e.series, "lines": e.lines,
                                                              "whole_target": j(e.whole_target)] }]
        case "/takes":
            if let ep = a["episode"] as? String, ep != r.episode?.episode {
                // another episode: read its index without opening it
                let file = r.repo + "/takes/\(ep)/TAKES.txt"
                let rows = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n")
                    .filter { !$0.hasPrefix("#") && !$0.hasPrefix("file\t") }.map(String.init)
                return ["ok": true, "episode": ep, "index": file, "rows": rows]
            }
            return ["ok": true, "episode": j(r.episode?.episode), "index": r.takesFile,
                    "takes": r.takes.map(takeJSON), "chosen": r.takes.filter(\.chosen).map(takeJSON)]
        case "/open":
            guard let ep = a["episode"] as? String else { return ["ok": false, "message": "episode is required"] }
            r.open(ep); return ["ok": true, "message": "opening \(ep)"]
        case "/line":
            if (a["whole"] as? Bool) == true { r.setWhole(true); return ["ok": true, "line": WHOLE] }
            guard let id = a["line"] as? String, let i = r.episode?.lines.firstIndex(where: { $0.id == id }) else { return ["ok": false, "message": "no such line"] }
            r.selectLine(i); return ["ok": true, "line": id]
        case "/play":
            r.togglePlay(); return ["ok": true, "phase": "\(r.phase)"]
        case "/record/start":
            guard r.phase == .idle else { return ["ok": false, "message": "busy: \(r.phase)"] }
            r.record(); return ["ok": true, "message": "countdown 5 to 0, then the take; see /status"]
        case "/record/stop":
            guard r.phase == .recording else { return ["ok": false, "message": "not recording (\(r.phase))"] }
            r.stopRecord(); return ["ok": true, "message": "saving; see /takes"]
        case "/listen":
            r.listen(); return ["ok": true, "phase": "\(r.phase)"]
        case "/take":
            guard let f = a["file"] as? String, let t = r.takes.first(where: { $0.file == f }) else { return ["ok": false, "message": "no such take file"] }
            r.selectTake(t); return ["ok": true, "selected": f]
        case "/approve":
            // dry_run: true runs everything up to the paid call and stops (tests); without it this SPENDS the quoted credits
            guard r.canApprove else { return ["ok": false, "message": r.approveTitle] }
            let dry = (a["dry_run"] as? Bool) ?? false
            if !dry && (a["confirm"] as? String) != "spend" { return ["ok": false, "message": "a real APPROVE from the API needs {\"confirm\":\"spend\"}"] }
            r.approve(dryRun: dry, again: dry ? true : nil); return ["ok": true, "message": r.status, "price": r.approveTitle]
        case "/magnets":
            r.magnets((a["on"] as? Bool) ?? !r.snapped); return ["ok": true, "magnets": r.magnetState]
        case "/front/recorder", "/front/patchwork":
            // v8: the buttons SOUND RECORDER and BLUE CAT
            let id = path.hasSuffix("recorder") ? recorderApp.id : patchApp.id
            r.bring(id); return ["ok": true, "message": r.status]
        case "/companions":
            return ["ok": true, "recorder": r.companionState(recorderApp.id), "patchwork": r.companionState(patchApp.id)]
        case "/magnets/default":
            r.defaultArrangement(); return ["ok": true, "magnets": r.magnetState]
        case "/permission":
            // the same as a click on the yellow word: a fresh check, then the system request and the pane
            let p = (a["name"] as? String) ?? "Accessibility"
            r.openPermission(p); return ["ok": true, "missing": r.missing]
        case "/source":
            guard let s = a["source"] as? String else { return ["ok": false, "message": "source is required", "sources": r.sources] }
            r.setSource(s); return ["ok": true, "source": r.source]
        case "/settings":
            if let p = a["picture_in_take"] as? Bool { r.setPictureInTake(p) }
            if let road = a["road"] as? String { r.setRoad(road) }
            if let res = a["resolution"] as? String { r.setRes(res) }
            return ["ok": true, "picture_in_take": r.pictureInTake, "road": r.road, "resolution": r.res]
        default:
            return ["ok": false, "message": "GET /status /episodes /takes; POST /open /line /play /record/start /record/stop /listen /take /approve /magnets /source /settings"]
        }
    }
}
