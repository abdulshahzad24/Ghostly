import SwiftUI

/// "Thinking…": two glass ghosts drifting through each other, the front one's eyes searching.
struct ThinkingGhost: View {
    var side: CGFloat = 30
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { ctx in
            let t = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate
            let drift = CGSize(width: cos(t * 2.4) * side * 0.16, height: sin(t * 2.4) * side * 0.12)
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(.white.opacity(0.16 + 0.06 * sin(t * 3))).frame(width: side, height: side).blur(radius: side * 0.35)
                    ghost(t + 1.6).offset(x: -drift.width, y: -drift.height).opacity(0.55)
                    ghost(t)
                        .overlay(Eyes(width: side * 0.8, look: CGSize(width: sin(t * 1.7), height: cos(t * 2.3) * 0.6),
                                      blink: t.truncatingRemainder(dividingBy: 2.6) < 0.12)
                            .offset(y: -side * 0.1))
                        .offset(drift)
                        .scaleEffect(1 + 0.05 * sin(t * 4.8))
                }
                .frame(width: side * 1.4, height: side * 1.4)
                // A highlight sweeping across the word.
                Text("Thinking…").font(.system(size: 14)).foregroundStyle(Theme.subtext)
                    .overlay(Text("Thinking…").font(.system(size: 14)).foregroundStyle(.white)
                        .mask(GeometryReader { g in
                            Capsule().frame(width: g.size.width * 0.35).blur(radius: 8)
                                .offset(x: (t * 0.8).truncatingRemainder(dividingBy: 1.6) * g.size.width - g.size.width * 0.35)
                        }))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Thinking")
    }

    private func ghost(_ t: Double) -> some View {
        let shape = GhostShape(phase: t * 5)
        return shape.fill(.white.opacity(0.5))
            .glassEffect(.clear, in: shape)
            .overlay(shape.stroke(.white.opacity(0.8), lineWidth: 0.8))
            .frame(width: side * 0.82, height: side * 0.96)
    }
}
