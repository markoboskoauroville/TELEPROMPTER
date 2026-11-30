import Foundation
import Network

// The local door of Teleprompter (Mantra): JSON over HTTP on 127.0.0.1, port claimed as "teleprompter" in MANTRA_PORTS
// (usually 8967; ~/.config/mantra-ports.json). The same functions as the window, for a session or Queen:
//   GET  /status                       version, episode, line, phase, frame, takes approved, the GENERATE price, settings,
//                                      Sound Recorder's door functions, remote mode, magnets, status text
//   GET  /episodes, /takes[?episode=], /companions
//   POST /open {episode} (changes his episode: only when asked); /reload (his episode read again in place, same line)
//   POST /frame {episode, shot?, path} | {episode, shot?, previous: true}   a picture as the live frame (never moves him)
//   POST /line {line, play?} (a click on a line: its guide plays at once)
//   POST /play, /pause, /repeat {on?}      the three player controls
//   POST /record/start (countdown, then the take through Sound Recorder's door), /record/stop (= Space: saves the take)
//   POST /listen, /take {file}, /approve {file?}    the take of the line, its approval
//   POST /key {key}                    the window's keys (down up left space escape r l a [ ]) through the same handler
//   POST /take/import {line, path}, /take/delete {file}   a WAV as the next take (tests), a take to the Trash
//   POST /stitch                       the approved takes joined (takes.export or tools/stitch_takes.py) and quoted
//   POST /generate {dry_run:true} | {confirm:"spend"}   the clip from Higgsfield (dry_run stops before the paid call)
//   GET  /project; POST /project/new {path, from_episode?}, /project/open {path}, /project/save, /project/rescan,
//        /project/collect, /project/add {scene?, kind, path}, /project/close      v20: .TEL projects
//   POST /settings {resolution, road, source, guide_voice, countdown}
//   POST /magnets {on}, /magnets/default, /permission {name}, /front/recorder, /front/patchwork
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
            return ["ok": true, "app": APP_NAME, "version": VERSION, "port": Int(port), "repo": r.repo, "project": j(r.projectFile), "still_warning": j(r.stillWarning),
                    "episode": j(r.episode?.episode), "title": j(r.episode?.title), "line": r.lineID, "target": j(r.line?.target),
                    "lines": (r.episode?.lines ?? []).map { (l: Line) -> [String: Any] in ["id": l.id, "shot": l.shot, "text": l.text, "target": j(l.target), "mode": l.mode] },
                    "phase": "\(r.phase)", "recording": r.recording, "elapsed": (r.elapsed * 100).rounded() / 100, "repeat": r.loop,
                    "frame": j(r.frame), "frame_row": j(r.frameRow), "frame_size": r.frameSize, "frame_note": r.frameNote, "repo_note": r.repoNote, "showing": j(r.showing), "clips": r.clips,
                    "selected_take": j(r.selected), "approved": r.approvedCount, "all_approved": r.allApproved,
                    "generate": r.generateTitle, "can_generate": r.canGenerate,
                    "settings": ["resolution": r.res, "road": r.road, "source": r.source, "guide_voice": r.guideVoice, "countdown": r.countdownLength],
                    "recorder_door": Array(r.doorFunctions).sorted(), "remote_on": r.remoteOn,
                    "guides": Array(r.guides.keys).sorted(), "magnets": r.magnetState, "status": r.status, "takes_dir": r.takesDir]
        case "/project":
            return r.projectJSON
        case "/project/new":
            guard let path = a["path"] as? String else { return ["ok": false, "message": "path (the new project folder) is required"] }
            let ok = r.newProject(folder: (path as NSString).expandingTildeInPath, fromEpisode: (a["from_episode"] as? Bool) ?? false)
            return ["ok": ok, "message": r.status]
        case "/project/open":
            guard let path = a["path"] as? String else { return ["ok": false, "message": "path (a .TEL) is required"] }
            let ok = r.openProject((path as NSString).expandingTildeInPath); return ["ok": ok, "message": r.status]
        case "/project/save":
            let ok = r.saveProject(); return ["ok": ok, "message": r.status]
        case "/project/rescan":
            let ok = r.rescanProject(); return ["ok": ok, "message": r.status]
        case "/project/collect":
            let ok = r.collectAll(); return ["ok": ok, "message": r.status]
        case "/project/add":
            guard let file = a["path"] as? String, let kind = a["kind"] as? String else { return ["ok": false, "message": "kind (stills, sound, prompts, voice, finals) and path are required"] }
            let ok = r.addToScene((a["scene"] as? String) ?? r.lineID, kind, (file as NSString).expandingTildeInPath); return ["ok": ok, "message": r.status]
        case "/project/close":
            r.closeProject(); return ["ok": true, "message": r.status]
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
            // a click on a line: its guide plays at once ({"play": false} only selects it)
            guard let id = a["line"] as? String, let i = r.episode?.lines.firstIndex(where: { $0.id == id }) else { return ["ok": false, "message": "no such line"] }
            r.selectLine(i, play: (a["play"] as? Bool) ?? true); return ["ok": true, "line": id]
        case "/play":
            r.play(); return ["ok": true, "phase": "\(r.phase)"]
        case "/pause":
            r.pause(); return ["ok": true, "phase": "\(r.phase)"]
        case "/repeat":
            if let on = a["on"] as? Bool { if on != r.loop { r.toggleRepeat() } } else { r.toggleRepeat() }
            return ["ok": true, "repeat": r.loop]
        case "/record/start":
            guard r.phase == .idle || r.phase == .playing || r.phase == .paused else { return ["ok": false, "message": "busy: \(r.phase)"] }
            r.record(); return ["ok": true, "message": "countdown \(r.countdownLength) to 0, then the take; see /status"]
        case "/record/stop":
            guard r.phase == .recording else { return ["ok": false, "message": "not recording (\(r.phase))"] }
            r.stopRecord(); return ["ok": true, "message": "saving; see /takes"]
        case "/listen":
            r.listen(); return ["ok": true, "phase": "\(r.phase)"]
        case "/take":
            guard let f = a["file"] as? String, let t = r.takes.first(where: { $0.file == f }) else { return ["ok": false, "message": "no such take file"] }
            r.selectTake(t); return ["ok": true, "selected": f]
        case "/approve":
            // the selected take (or {"file"}) becomes the line's approved take; no spending here
            if let f = a["file"] as? String, let t = r.takes.first(where: { $0.file == f }) { r.selectTake(t) }
            r.approve(); return ["ok": true, "approved": r.approvedCount, "status": r.status]
        case "/stitch":
            r.stitchAndQuote(); return ["ok": true, "message": "stitching and quoting; see /status generate"]
        case "/generate":
            // dry_run: true runs everything up to the paid call and stops (tests); a real one SPENDS the price on the button
            guard r.canGenerate else { return ["ok": false, "message": r.generateTitle] }
            let dry = (a["dry_run"] as? Bool) ?? false
            if !dry && (a["confirm"] as? String) != "spend" { return ["ok": false, "message": "a real GENERATE from the API needs {\"confirm\":\"spend\"}"] }
            r.generate(dryRun: dry); return ["ok": true, "message": r.status, "price": r.generateTitle]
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
        case "/key":
            // v15: the window's keys through the same handler: down, up, left, space, escape, r, l, a, [, ]
            let k = (a["key"] as? String ?? "").lowercased()
            let codes: [String: UInt16] = ["down": 125, "up": 126, "left": 123, "space": 49, "escape": 53, "esc": 53]
            let ok = AppDelegate.handle(keyCode: codes[k] ?? 0xFFFF, chars: codes[k] == nil ? k : "")
            return ["ok": ok, "phase": "\(r.phase)", "line": r.lineID, "selected_take": j(r.selected), "status": r.status]
        case "/take/import":
            // v15: a WAV taken in as the next take of a sentence (copied): tests without a microphone
            guard let id = a["line"] as? String, let path = a["path"] as? String, let f = r.importTake(line: id, path: path) else { return ["ok": false, "message": "line and path (a WAV) required, and the app idle"] }
            return ["ok": true, "file": f]
        case "/take/delete":
            guard let f = a["file"] as? String, let t = r.takes.first(where: { $0.file == f }) else { return ["ok": false, "message": "no such take file"] }
            r.deleteTake(t); return ["ok": true, "status": r.status]
        case "/frame":
            // v14: a picture as the live frame of an episode row ({episode, shot?, path}) or the one before ({previous: true});
            // the episode and line he is on never change; his own episode refreshes in place
            guard let ep = (a["episode"] as? String) ?? r.episode?.episode else { return ["ok": false, "message": "episode is required"] }
            let row = a["shot"] as? String
            if (a["previous"] as? Bool) == true { r.previousPicture(episode: ep, row: row); return ["ok": true, "message": "going back; see /status status"] }
            guard let path = a["path"] as? String else { return ["ok": false, "message": "path (a picture) or previous: true is required"] }
            r.setPicture(path, episode: ep, row: row); return ["ok": true, "message": "setting; see /status status"]
        case "/reload":
            // v14: his episode read again where he is (texts, frames, takes), the line kept; /open is only for changing episode
            r.pullRepo { r.refreshInPlace() }; return ["ok": true, "message": "pulling and refreshing in place"]
        case "/settings":
            if let v = a["resolution"] as? String { r.setRes(v) }
            if let v = a["road"] as? String { r.setRoad(v) }
            if let v = a["source"] as? String { r.setSource(v) }
            if let v = a["guide_voice"] as? String { r.setGuideVoice(v) }
            if let v = a["countdown"] as? Int { r.setCountdown(v) }
            return ["ok": true, "resolution": r.res, "road": r.road, "source": r.source, "guide_voice": r.guideVoice, "countdown": r.countdownLength]
        default:
            return ["ok": false, "message": "GET /status /episodes /takes /companions; POST /open /reload /frame /line /play /pause /repeat /record/start /record/stop /listen /take /approve /stitch /generate /settings /magnets /magnets/default /permission /front/recorder /front/patchwork"]
        }
    }
}
