import SwiftUI

/// Scalloped puff: radius ripples around the rim.
struct BloomShape: Shape {
    var phase: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), base = min(r.width, r.height) / 2 * 0.9
        for i in 0...180 {
            let a = Double(i) / 180 * 2 * .pi
            let rr = base * (1 + 0.07 * cos(8 * a) + 0.015 * sin(a * 3 + phase))
            let pt = CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath()
        return p
    }
}

/// Four-point star with softly pinched sides.
struct SparkShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), R = min(r.width, r.height) / 2
        let tips = (0..<4).map { i -> CGPoint in
            let a = Double(i) * .pi / 2 - .pi / 2
            return CGPoint(x: c.x + R * cos(a), y: c.y + R * sin(a))
        }
        p.move(to: tips[0])
        for i in 0..<4 {
            let next = tips[(i + 1) % 4]
            let mid = CGPoint(x: (tips[i].x + next.x) / 2, y: (tips[i].y + next.y) / 2)
            p.addQuadCurve(to: next, control: CGPoint(x: c.x + (mid.x - c.x) * 0.22, y: c.y + (mid.y - c.y) * 0.22))
        }
        p.closeSubpath()
        return p
    }
}

/// Clear glass body shared by every style: no gradient, just the system material and a thin rim.
struct GlassBody<S: Shape>: View {
    let shape: S
    var body: some View {
        shape.fill(.white.opacity(0.28))
            .glassEffect(.clear, in: shape)
            .overlay(shape.stroke(.white.opacity(0.75), lineWidth: 0.8))
    }
}

struct Eyes: View {
    var width: CGFloat
    var look = CGSize.zero
    var blink = false
    var asleep = false

    var body: some View {
        HStack(spacing: width * 0.17) {
            ForEach(0..<2, id: \.self) { _ in
                if asleep {
                    Rectangle().fill(Theme.ink).frame(width: width * 0.14, height: max(1, width * 0.035))
                } else {
                    Ellipse().fill(Theme.ink)
                        .frame(width: width * 0.14, height: width * 0.2)
                        .scaleEffect(x: 1, y: blink ? 0.12 : 1)
                        .offset(x: look.width * width * 0.06, y: look.height * width * 0.06)
                }
            }
        }
    }
}

/// The cursor buddy in the chosen style. `side` is the nominal size in points.
struct BuddyFigure: View {
    var style: BuddyStyle
    var side: CGFloat = 30
    var look = CGSize.zero
    var blink = false
    var asleep = false
    var phase = 0.0

    var body: some View {
        switch style {
        case .ghost:
            GhostFigure(look: look, blink: blink, asleep: asleep, phase: phase)
                .frame(width: side * 0.93, height: side * 1.1)
        case .blob:
            ZStack {
                GlassBody(shape: BloomShape(phase: phase))
                Eyes(width: side, look: look, blink: blink, asleep: asleep).offset(x: side * 0.08, y: -side * 0.04)
            }
            .frame(width: side, height: side)
            .scaleEffect(1 + 0.03 * sin(phase * 0.7))
        case .pixel:
            DotMatrixGhost(step: max(1.6, side / 14)).frame(width: side * 1.15, height: side * 1.15)
        case .orb:
            ZStack {
                GlassBody(shape: Circle())
                Eyes(width: side * 0.85, look: look, blink: blink, asleep: asleep).offset(y: -side * 0.02)
            }
            .frame(width: side * 0.8, height: side * 0.8)
        case .spark:
            ZStack {
                GlassBody(shape: SparkShape())
                Eyes(width: side * 0.55, look: look, blink: blink, asleep: asleep)
            }
            .frame(width: side, height: side)
            .rotationEffect(.degrees(asleep ? 0 : sin(phase * 0.5) * 8))
        }
    }
}
