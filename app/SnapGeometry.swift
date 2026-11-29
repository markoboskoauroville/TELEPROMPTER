import CoreGraphics
import Foundation

// SnapGeometry: the arithmetic of the magnets, with no window in it (CoreGraphics only), so CI tests it
// (tests/main.swift beside it). Part of MANTRA_MANIFEST kits/snap-companion, the one shared module. 29.11.2026.
//
// Marko, 29.11.2026: "When I'm moving my windows around, they are snapping and magneting to any edge. This is kind of
// attach, detach magnet. It's free. It's not fixed."
//
// Coordinates are AppKit's: y grows upwards, a frame's maxY is its top edge.
// A link says where a child window sits against its parent: on its left or right (then `along` = how far the child's top
// is below the parent's top) or above / below it (then `along` = child's left edge minus the parent's left edge).
// The host window is the root; links form a tree; placing the tree from the host's frame puts every attached window.

enum SnapSide: String, Codable { case left, right, above, below }

struct SnapLink: Codable, Equatable {
    var child: String
    var parent: String
    var side: SnapSide
    var along: CGFloat
}

/// a window's size now, the smallest it accepts, and whether it can be resized at all
struct SnapWin {
    var size: CGSize
    var min: CGSize
    var resizable: Bool
    init(size: CGSize, min: CGSize? = nil, resizable: Bool = true) {
        self.size = size; self.min = min ?? size; self.resizable = resizable
    }
}

struct SnapArrangement {
    var frames: [String: CGRect]
    var links: [SnapLink]
    var fits: Bool
    var note: String?
}

enum SnapGeometry {
    static let threshold: CGFloat = 24        // closer than this to an edge: it snaps; dragged further: it is free

    /// where the child sits for a link, from the parent's frame and the child's size
    static func frame(for l: SnapLink, parent p: CGRect, size s: CGSize) -> CGRect {
        switch l.side {
        case .right: return CGRect(x: p.maxX, y: p.maxY - l.along - s.height, width: s.width, height: s.height)
        case .left: return CGRect(x: p.minX - s.width, y: p.maxY - l.along - s.height, width: s.width, height: s.height)
        case .below: return CGRect(x: p.minX + l.along, y: p.minY - s.height, width: s.width, height: s.height)
        case .above: return CGRect(x: p.minX + l.along, y: p.maxY, width: s.width, height: s.height)
        }
    }

    /// the nearest edge of another window within the threshold: the snapped frame and the link; nil = free
    static func snap(_ id: String, frame m: CGRect, to others: [String: CGRect], threshold t: CGFloat = threshold) -> (CGRect, SnapLink)? {
        var best: (CGFloat, SnapLink)?
        for (oid, o) in others.sorted(by: { $0.key < $1.key }) where oid != id {
            let overlapY = min(m.maxY, o.maxY) - max(m.minY, o.minY)
            let overlapX = min(m.maxX, o.maxX) - max(m.minX, o.minX)
            var cands: [(CGFloat, SnapSide)] = []
            if overlapY > 0 {
                cands.append((abs(m.minX - o.maxX), .right))
                cands.append((abs(m.maxX - o.minX), .left))
            }
            if overlapX > 0 {
                cands.append((abs(m.maxY - o.minY), .below))
                cands.append((abs(m.minY - o.maxY), .above))
            }
            for (d, side) in cands where d <= t {
                var along: CGFloat
                switch side {
                case .left, .right:
                    along = o.maxY - m.maxY
                    if abs(along) <= t { along = 0 }                                  // tops level
                    else if abs((o.maxY - along - m.height) - o.minY) <= t { along = o.height - m.height }   // bottoms level
                case .above, .below:
                    along = m.minX - o.minX
                    if abs(along) <= t { along = 0 }                                  // left edges level
                    else if abs(m.maxX - o.maxX) <= t { along = o.width - m.width }   // right edges level
                }
                if best == nil || d < best!.0 { best = (d, SnapLink(child: id, parent: oid, side: side, along: along)) }
            }
        }
        guard let b = best, let p = others[b.1.parent] else { return nil }
        return (frame(for: b.1, parent: p, size: m.size), b.1)
    }

    /// every window reachable from `root` through the links
    static func group(_ root: String, _ links: [SnapLink]) -> Set<String> {
        var seen: Set<String> = [root], todo = [root]
        while let p = todo.popLast() {
            for l in links where l.parent == p && !seen.contains(l.child) { seen.insert(l.child); todo.append(l.child) }
        }
        return seen
    }

    /// the frames of `root`'s subtree, placed from the root's frame (sizes as they are)
    static func place(root: String, frame: CGRect, sizes: [String: CGSize], links: [SnapLink]) -> [String: CGRect] {
        var out: [String: CGRect] = [root: frame], todo = [root]
        while let p = todo.popLast() {
            guard let pf = out[p] else { continue }
            for l in links where l.parent == p && out[l.child] == nil {
                guard let s = sizes[l.child] else { continue }
                out[l.child] = self.frame(for: l, parent: pf, size: s); todo.append(l.child)
            }
        }
        return out
    }

    /// a new link for `child`: replaces its old one; refused when the parent hangs below the child (no loops)
    static func relink(_ links: [SnapLink], _ l: SnapLink) -> [SnapLink] {
        if group(l.child, links).contains(l.parent) { return links }
        return links.filter { $0.child != l.child } + [l]
    }
    static func unlink(_ links: [SnapLink], child: String) -> [SnapLink] { links.filter { $0.child != child } }

    static func inside(_ frames: [CGRect], _ v: CGRect) -> Bool {
        frames.allSatisfy { v.insetBy(dx: -0.5, dy: -0.5).contains($0) }
    }
    static func overlapping(_ frames: [CGRect]) -> Bool {
        for i in frames.indices { for j in frames.indices where j > i { let r = frames[i].intersection(frames[j]); if !r.isNull && r.width > 0.5 && r.height > 0.5 { return true } } }
        return false
    }

    /// Marko's default (29.11.2026): the host on the left; on its right a column, `top` (Sound Recorder) above `bottom`
    /// (PatchWork), the column no taller than the host, everything inside the visible frame `v`. The host is resized
    /// rather than anything pushed off the screen; a window that cannot shrink decides the minimum. When the column cannot
    /// fit, the three stand in a row; when nothing fits, the column is pressed into the screen and `fits` is false.
    static func defaultArrangement(visible v: CGRect, host: SnapWin, top: SnapWin, bottom: SnapWin,
                                   ids: (host: String, top: String, bottom: String) = ("host", "recorder", "patchwork"),
                                   margin: CGFloat = 6) -> SnapArrangement {
        let a = v.insetBy(dx: margin, dy: margin)
        let bottomW = bottom.resizable ? max(bottom.min.width, bottom.size.width) : bottom.size.width
        let bottomH = bottom.resizable ? max(bottom.min.height, Swift.min(bottom.size.height, a.height - top.min.height)) : bottom.size.height
        let topW = top.resizable ? max(top.min.width, bottomW) : top.size.width
        var topH = top.resizable ? max(top.min.height, top.size.height) : top.size.height
        let colW = max(topW, bottomW)
        if topH + bottomH > a.height && top.resizable { topH = max(top.min.height, a.height - bottomH) }
        let colH = topH + bottomH
        let links = [SnapLink(child: ids.top, parent: ids.host, side: .right, along: 0),
                     SnapLink(child: ids.bottom, parent: ids.top, side: .below, along: 0)]
        let hostWmax = a.width - colW
        if colH <= a.height && hostWmax >= host.min.width {
            let hostH = Swift.min(a.height, max(host.min.height, colH))
            let hostW = Swift.min(hostWmax, max(host.min.width, host.size.width))
            let x0 = max(a.minX, a.midX - (hostW + colW) / 2)
            let h = CGRect(x: x0, y: a.maxY - hostH, width: hostW, height: hostH)
            let f = place(root: ids.host, frame: h, sizes: [ids.top: CGSize(width: topW, height: topH), ids.bottom: CGSize(width: bottomW, height: bottomH)], links: links)
            return SnapArrangement(frames: f, links: links, fits: inside(Array(f.values), v), note: nil)
        }
        // the row: host | top | bottom, tops level
        let rowLinks = [SnapLink(child: ids.top, parent: ids.host, side: .right, along: 0),
                        SnapLink(child: ids.bottom, parent: ids.top, side: .right, along: 0)]
        let rowW = a.width - topW - bottomW
        let rowTopH = top.resizable ? Swift.min(a.height, max(top.min.height, top.size.height)) : top.size.height
        if rowW >= host.min.width && max(rowTopH, bottomH) <= a.height {
            let hostH = Swift.min(a.height, max(host.min.height, max(rowTopH, bottomH)))
            let hostW = Swift.min(rowW, max(host.min.width, host.size.width))
            let x0 = max(a.minX, a.midX - (hostW + topW + bottomW) / 2)
            let h = CGRect(x: x0, y: a.maxY - hostH, width: hostW, height: hostH)
            let f = place(root: ids.host, frame: h, sizes: [ids.top: CGSize(width: topW, height: rowTopH), ids.bottom: CGSize(width: bottomW, height: bottomH)], links: rowLinks)
            return SnapArrangement(frames: f, links: rowLinks, fits: inside(Array(f.values), v), note: "the column did not fit this screen: the three stand in a row")
        }
        // nothing fits: the column, its foot pressed up into the screen (the bottom window covers the top one's foot)
        let hostW = max(host.min.width, Swift.min(host.size.width, hostWmax))
        let hostH = Swift.min(a.height, max(host.min.height, Swift.min(colH, a.height)))
        let x0 = max(a.minX, Swift.min(a.maxX - hostW - colW, a.midX - (hostW + colW) / 2))
        let h = CGRect(x: x0, y: a.maxY - hostH, width: hostW, height: hostH)
        var f = place(root: ids.host, frame: h, sizes: [ids.top: CGSize(width: topW, height: topH), ids.bottom: CGSize(width: bottomW, height: bottomH)], links: links)
        if var b = f[ids.bottom], b.minY < a.minY { b.origin.y = a.minY; f[ids.bottom] = b }
        return SnapArrangement(frames: f, links: links, fits: false,
                               note: String(format: "Sound Recorder and PatchWork need %.0f pt of height together; this screen has %.0f: PatchWork covers the foot of Sound Recorder.", colH, a.height))
    }
}
