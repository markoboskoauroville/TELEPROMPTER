import CoreGraphics
import Foundation

// The magnets' geometry, tested in CI (never compiled on the Mac):
//   swiftc kits/snap-companion/SnapGeometry.swift kits/snap-companion/tests/main.swift -o snaptest && ./snaptest
// An app that vendors SnapGeometry.swift copies this file to its tests/ folder and runs it before its build.

var failed = 0, passed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1; print("ok    \(what)") } else { failed += 1; print("FAIL  \(what)") }
}
func near(_ a: CGRect?, _ b: CGRect, _ t: CGFloat = 0.01) -> Bool {
    guard let a else { return false }
    return abs(a.minX - b.minX) < t && abs(a.minY - b.minY) < t && abs(a.width - b.width) < t && abs(a.height - b.height) < t
}

let host = CGRect(x: 100, y: 100, width: 600, height: 800)        // top edge at y 900

// 1. snap on each of the four edges
let r = SnapGeometry.snap("w", frame: CGRect(x: 712, y: 595, width: 300, height: 300), to: ["host": host])
check(r?.1.side == .right && near(r?.0, CGRect(x: 700, y: 600, width: 300, height: 300)), "right edge: flush, tops level")
let l = SnapGeometry.snap("w", frame: CGRect(x: -190, y: 400, width: 300, height: 300), to: ["host": host])
check(l?.1.side == .left && l?.0.maxX == 100, "left edge: flush")
let b = SnapGeometry.snap("w", frame: CGRect(x: 110, y: -190, width: 300, height: 300), to: ["host": host])
check(b?.1.side == .below && near(b?.0, CGRect(x: 100, y: -200, width: 300, height: 300)), "bottom edge: flush, left edges level")
let a = SnapGeometry.snap("w", frame: CGRect(x: 350, y: 915, width: 300, height: 200), to: ["host": host])
check(a?.1.side == .above && a?.0.minY == 900 && a?.0.minX == 350, "top edge: flush, keeps its place along the edge")
let a2 = SnapGeometry.snap("w", frame: CGRect(x: 405, y: 910, width: 300, height: 200), to: ["host": host])
check(a2?.1.side == .above && a2?.0.maxX == 700, "top edge: right edges level when near")

// 2. detach: further than the threshold, or no overlap along the edge
check(SnapGeometry.snap("w", frame: CGRect(x: 760, y: 600, width: 300, height: 300), to: ["host": host]) == nil, "60 pt away: free")
check(SnapGeometry.snap("w", frame: CGRect(x: 705, y: 950, width: 300, height: 300), to: ["host": host]) == nil, "beside but above the top: free")

// 3. group move: the host moves, every attached window follows; a freed window stays
var links = [SnapLink(child: "rec", parent: "host", side: .right, along: 0),
             SnapLink(child: "patch", parent: "rec", side: .below, along: 0)]
let sizes = ["rec": CGSize(width: 620, height: 520), "patch": CGSize(width: 620, height: 480)]
var f = SnapGeometry.place(root: "host", frame: host, sizes: sizes, links: links)
check(near(f["rec"], CGRect(x: 700, y: 380, width: 620, height: 520)) && near(f["patch"], CGRect(x: 700, y: -100, width: 620, height: 480)), "placed: recorder right, PatchWork under it")
let moved = host.offsetBy(dx: 250, dy: -40)
f = SnapGeometry.place(root: "host", frame: moved, sizes: sizes, links: links)
check(near(f["rec"], CGRect(x: 950, y: 340, width: 620, height: 520)) && near(f["patch"], CGRect(x: 950, y: -140, width: 620, height: 480)), "group moves with the host")
links = SnapGeometry.unlink(links, child: "rec")
check(SnapGeometry.group("host", links) == ["host"], "recorder detached: it and PatchWork leave the group")
check(SnapGeometry.group("rec", links) == ["rec", "patch"], "PatchWork stays on the detached recorder")
links = SnapGeometry.relink(links, SnapLink(child: "rec", parent: "patch", side: .above, along: 0))
check(links.count == 1, "no loop: a window cannot hang on its own child")
links = SnapGeometry.relink(links, SnapLink(child: "rec", parent: "host", side: .left, along: 0))
check(SnapGeometry.group("host", links) == ["host", "rec", "patch"], "attached again on the other side")

// 4. Marko's default arrangement fits the screen
let tp = SnapWin(size: CGSize(width: 1013, height: 944), min: CGSize(width: 440, height: 520))
let recorder = SnapWin(size: CGSize(width: 1089, height: 944), min: CGSize(width: 600, height: 520))
let patchwork = SnapWin(size: CGSize(width: 620, height: 480), resizable: false)
let benq = CGRect(x: 0, y: 0, width: 2560, height: 1415)
let d1 = SnapGeometry.defaultArrangement(visible: benq, host: tp, top: recorder, bottom: patchwork)
let f1 = Array(d1.frames.values)
check(d1.fits && SnapGeometry.inside(f1, benq) && !SnapGeometry.overlapping(f1), "2560 x 1415: inside, no overlap")
check(abs((d1.frames["recorder"]!.height + d1.frames["patchwork"]!.height) - d1.frames["host"]!.height) < 0.5
      || d1.frames["recorder"]!.height + d1.frames["patchwork"]!.height <= d1.frames["host"]!.height, "2560 x 1415: the column is no taller than the host")
check(d1.frames["recorder"]!.minX == d1.frames["host"]!.maxX && d1.frames["recorder"]!.maxY == d1.frames["host"]!.maxY
      && d1.frames["patchwork"]!.maxY == d1.frames["recorder"]!.minY, "2560 x 1415: recorder right of the host, PatchWork under it")
let mac = CGRect(x: 0, y: 0, width: 1512, height: 982)
let d2 = SnapGeometry.defaultArrangement(visible: mac, host: tp, top: recorder, bottom: patchwork)
check(SnapGeometry.inside(Array(d2.frames.values), mac), "1512 x 982: everything inside the screen")
print("      1512 x 982 with the recorder's minimum 520 pt: fits=\(d2.fits) \(d2.note ?? "")")
let smallRec = SnapWin(size: CGSize(width: 720, height: 540), min: CGSize(width: 600, height: 400))
let d3 = SnapGeometry.defaultArrangement(visible: mac, host: tp, top: smallRec, bottom: patchwork)
check(d3.fits && SnapGeometry.inside(Array(d3.frames.values), mac) && !SnapGeometry.overlapping(Array(d3.frames.values)), "1512 x 982, a recorder that shrinks to 400 pt: inside, no overlap")
let remoteRec = SnapWin(size: CGSize(width: 783, height: 580), min: CGSize(width: 600, height: 440))   // Sound Recorder in remote mode (v24+)
let d5 = SnapGeometry.defaultArrangement(visible: CGRect(x: 0, y: 0, width: 1512, height: 982), host: tp, top: remoteRec, bottom: patchwork)
check(d5.fits && SnapGeometry.inside(Array(d5.frames.values), CGRect(x: 0, y: 0, width: 1512, height: 982)) && !SnapGeometry.overlapping(Array(d5.frames.values)), "1512 x 982, Sound Recorder in remote mode (min 440 pt): the column fits, no overlap")
let offset = CGRect(x: 2560, y: 180, width: 1512, height: 982)    // a second screen right of the main one
let d4 = SnapGeometry.defaultArrangement(visible: offset, host: tp, top: smallRec, bottom: patchwork)
check(d4.fits && SnapGeometry.inside(Array(d4.frames.values), offset), "a screen not at the origin: inside it")

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
