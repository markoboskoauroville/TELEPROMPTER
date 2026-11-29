import SwiftUI

// MagnetGlyph: THE magnet control of every app that takes kits/snap-companion (one module, copy unchanged). 29.11.2026.
//
// Marko, 29.11.2026, on Teleprompter (Mantra) v7: "The magnet is not good. You need to write this also in the manifest. I
// don't want these red colours, and this too much emphasis on the element of the magnet, which is totally unimportant.
// Make one outline symbol. When the magnet is on, it becomes filled with white. When it's off, it's just outline."
//
// One small monochrome horseshoe, drawn as a closed band: OFF = the outline only, in the app's ordinary text colour;
// ON = the same shape filled white. No red, no coloured tips, no glow, no size beyond the other small controls (16-18 pt).
// Behaviour around it (the app's view): click = on / off, hold = default arrangement, right click = its menu; an
// Accessibility button "Magnets on" / "Magnets off", id `magnets`, with the action "Default arrangement".
struct MagnetGlyph: View {
    let on: Bool
    var ink: Color = .primary          // the app's ordinary text colour
    var body: some View {
        Canvas { c, size in
            let p = MagnetGlyph.band(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
            if on { c.fill(p, with: .color(.white)) }
            c.stroke(p, with: .color(on ? .white : ink), lineWidth: 1.2)
        }
        .accessibilityHidden(true)
    }

    /// the horseshoe as one closed outline: the outer U, across the right tip, back along the inner U, across the left tip
    static func band(in r: CGRect) -> Path {
        let w = r.width, h = r.height, t = w * 0.3                 // the band's thickness
        let ro = w / 2, ri = ro - t, cx = r.midX, cy = r.maxY - ro   // outer and inner radius, the bend's centre
        let ko = 0.5523 * ro, ki = 0.5523 * ri
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: cy))
        p.addCurve(to: CGPoint(x: cx, y: cy + ro), control1: CGPoint(x: r.minX, y: cy + ko), control2: CGPoint(x: cx - ko, y: cy + ro))
        p.addCurve(to: CGPoint(x: r.maxX, y: cy), control1: CGPoint(x: cx + ko, y: cy + ro), control2: CGPoint(x: r.maxX, y: cy + ko))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: cy))
        p.addCurve(to: CGPoint(x: cx, y: cy + ri), control1: CGPoint(x: r.maxX - t, y: cy + ki), control2: CGPoint(x: cx + ki, y: cy + ri))
        p.addCurve(to: CGPoint(x: r.minX + t, y: cy), control1: CGPoint(x: cx - ki, y: cy + ri), control2: CGPoint(x: r.minX + t, y: cy + ki))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.minY))
        p.closeSubpath()
        _ = h
        return p
    }
}
