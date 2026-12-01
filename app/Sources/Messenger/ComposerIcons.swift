import SwiftUI

// The composer's icons, drawn after Messenger's own: the SF Symbols are close but not the same shapes.
// Each is a single filled shape, so a theme gradient paints it in one piece. Proportions are measured
// from a screenshot of Messenger's composer (4.5 px per point, field 36 pt tall).

/// Maps points measured on the reference screenshot (a `w`×`h` px box) into `r`.
private struct Grid {
    let r: CGRect, w: CGFloat, h: CGFloat
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width / w, y: r.minY + y * r.height / h) }
    func len(_ v: CGFloat) -> CGFloat { v * r.height / h }
    func rect(_ x: CGFloat, _ y: CGFloat, _ rw: CGFloat, _ rh: CGFloat) -> CGRect {
        CGRect(origin: p(x, y), size: CGSize(width: rw * r.width / w, height: rh * r.height / h))
    }
    func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path {
        let c = p(x, y), rr = len(radius)
        return Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
    }
}

/// A filled circle with the plus cut out (89 px circle, 48 px long and 9 px thick bars).
struct PlusGlyph: Shape {
    func path(in r: CGRect) -> Path {
        let g = Grid(r: r, w: 89, h: 89)
        var cross = Path()
        cross.move(to: g.p(44.5 - 19.5, 44.5)); cross.addLine(to: g.p(44.5 + 19.5, 44.5))
        cross.move(to: g.p(44.5, 44.5 - 19.5)); cross.addLine(to: g.p(44.5, 44.5 + 19.5))
        return g.circle(44.5, 44.5, 44.5)
            .subtracting(cross.strokedPath(StrokeStyle(lineWidth: g.len(9), lineCap: .round)))
    }
}

/// A camera (98×82 px): the body from 12.5 px down, a tapered bump on top and the lens ring cut out
/// a little below the middle.
struct CameraGlyph: Shape {
    func path(in r: CGRect) -> Path {
        let g = Grid(r: r, w: 98, h: 82)
        let top: CGFloat = 12.5
        let body = Path(roundedRect: g.rect(0, top, 98, 82 - top), cornerRadius: g.len(17), style: .continuous)
        var bump = Path()
        bump.move(to: g.p(18, top))
        bump.addArc(tangent1End: g.p(24.5, top), tangent2End: g.p(36, 0), radius: g.len(5))
        bump.addArc(tangent1End: g.p(36, 0), tangent2End: g.p(62, 0), radius: g.len(8))
        bump.addArc(tangent1End: g.p(62, 0), tangent2End: g.p(73.5, top), radius: g.len(8))
        bump.addArc(tangent1End: g.p(73.5, top), tangent2End: g.p(80, top), radius: g.len(5))
        bump.addLine(to: g.p(80, top + 10)); bump.addLine(to: g.p(18, top + 10))
        bump.closeSubpath()
        let ring = g.circle(49, 44, 24.5).subtracting(g.circle(49, 44, 16))
        return body.union(bump).subtracting(ring)
    }
}

/// A picture frame (89×82 px, 10 px border) with the sun and a mountain with a rounded peak.
struct PhotoGlyph: Shape {
    func path(in r: CGRect) -> Path {
        let g = Grid(r: r, w: 89, h: 82)
        let outer = Path(roundedRect: g.rect(0, 0, 89, 82), cornerRadius: g.len(15), style: .continuous)
        let inner = Path(roundedRect: g.rect(10, 10, 69, 62), cornerRadius: g.len(4), style: .continuous)
        // straight slopes rising 0.6 px per px to a peak at (44.3, 37), rounded with a 24 px arc
        var hill = Path()
        hill.move(to: g.p(-10.7, 70))
        hill.addArc(tangent1End: g.p(44.3, 37), tangent2End: g.p(99.3, 70), radius: g.len(24))
        hill.addLine(to: g.p(99.3, 70)); hill.addLine(to: g.p(99.3, 90)); hill.addLine(to: g.p(-10.7, 90))
        hill.closeSubpath()
        return outer.subtracting(inner).union(hill.intersection(inner)).union(g.circle(25.5, 26.5, 8))
    }
}

/// A filled microphone (69×89 px): a 32×54 px capsule, the holder arc (10 px thick, centred 38 px down)
/// and the stand.
struct MicGlyph: Shape {
    func path(in r: CGRect) -> Path {
        let g = Grid(r: r, w: 69, h: 89)
        let capsule = Path(roundedRect: g.rect(18.5, 0, 32, 54), cornerRadius: g.len(16), style: .continuous)
        var holder = Path()
        holder.addArc(center: g.p(34.5, 38), radius: g.len(29), startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        holder.move(to: g.p(34.5, 67)); holder.addLine(to: g.p(34.5, 84))
        holder.move(to: g.p(18, 84)); holder.addLine(to: g.p(51, 84))
        return capsule.union(holder.strokedPath(StrokeStyle(lineWidth: g.len(10), lineCap: .round, lineJoin: .round)))
    }
}

/// The GIF button's look: a rounded rectangle with "GIF" cut out of it.
struct GifBadge: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            Text("GIF")
                .font(.system(size: 9.5, weight: .black, design: .rounded))
                .foregroundStyle(.black)
                // the glyphs' own box sits a third of a point up and left of the visual centre
                .offset(x: 0.35, y: 0.35)
                .blendMode(.destinationOut)
        }
        .frame(width: 23, height: 18)
        .compositingGroup()
    }
}

/// The send arrow from the phone app (53×53 px): a dart with rounded points and a shallow notch at the back.
struct SendGlyph: Shape {
    func path(in r: CGRect) -> Path {
        let g = Grid(r: r, w: 53, h: 53)
        // the straight edges' corners (the rounding pulls the outline back inside the 53 px box)
        let pts: [(CGFloat, CGFloat, CGFloat)] = [   // x, y, corner radius
            (-1.7, -3.8, 3.5), (57, 26.5, 4), (-1.7, 56.8, 3.5), (9, 31.5, 1.5), (29, 26.5, 0.5), (9, 21.5, 1.5),
        ]
        var p = Path()
        let n = pts.count
        let mid = { (a: (CGFloat, CGFloat, CGFloat), b: (CGFloat, CGFloat, CGFloat)) in g.p((a.0 + b.0) / 2, (a.1 + b.1) / 2) }
        p.move(to: mid(pts[n - 1], pts[0]))
        for i in 0..<n {
            let c = pts[i], next = pts[(i + 1) % n]
            p.addArc(tangent1End: g.p(c.0, c.1), tangent2End: mid(c, next), radius: g.len(c.2))
        }
        p.closeSubpath()
        return p
    }
}


/// The phone app's "new message" icon: a rounded square open at the top-right corner, with a pencil
/// stroke from its middle out through the gap.
struct ComposeGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            let w = s * 0.095
            ZStack {
                Path { p in
                    let x0 = s * 0.1, y0 = s * 0.14, x1 = s * 0.86, y1 = s * 0.9, r = s * 0.24
                    p.move(to: CGPoint(x: s * 0.5, y: y0))
                    p.addLine(to: CGPoint(x: x0 + r, y: y0))
                    p.addQuadCurve(to: CGPoint(x: x0, y: y0 + r), control: CGPoint(x: x0, y: y0))
                    p.addLine(to: CGPoint(x: x0, y: y1 - r))
                    p.addQuadCurve(to: CGPoint(x: x0 + r, y: y1), control: CGPoint(x: x0, y: y1))
                    p.addLine(to: CGPoint(x: x1 - r, y: y1))
                    p.addQuadCurve(to: CGPoint(x: x1, y: y1 - r), control: CGPoint(x: x1, y: y1))
                    p.addLine(to: CGPoint(x: x1, y: s * 0.54))
                }
                .stroke(style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
                Path { p in
                    p.move(to: CGPoint(x: s * 0.46, y: s * 0.54))
                    p.addLine(to: CGPoint(x: s * 0.9, y: s * 0.1))
                }
                .stroke(style: StrokeStyle(lineWidth: w * 1.15, lineCap: .round))
            }
            .frame(width: s, height: s)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
