import AppKit
import SwiftUI

/// Shared state between the AppKit follow loop, clipboard/app monitors, and the SwiftUI ghost.
final class GhostHost: ObservableObject {
    @Published var visible = false
    @Published var bubbleOpen = false
    @Published var thinking = false
    @Published var dragTarget = false
    @Published var dragHover = false
    @Published var dodging = false
    @Published var auraOverride: Color?
    @Published var paletteColor: Color = Color(hex: 0x2D7FFF)
    @Published var pulse: CGFloat = 1
    @Published var context: AppContext = .empty
    @Published var pendingCatch: ClipboardCatch?
    weak var window: NSWindow?
    // Written by the follow loop every frame; plain vars so they don't trigger re-renders.
    var velocity = CGVector.zero
    var lastMouse = NSPoint.zero
    var lastMove = Date()
    private var auraResetWork: DispatchWorkItem?

    func effectiveAura(style: BuddyStyle, paletteAura: Bool) -> Color {
        if let auraOverride { return auraOverride }
        if style == .blob || paletteAura { return paletteColor }
        return style.auraColor
    }

    func triggerPulse(color: Color? = nil, hold: TimeInterval = 2.0) {
        if let color {
            auraResetWork?.cancel()
            auraOverride = color
            let work = DispatchWorkItem { [weak self] in self?.auraOverride = nil }
            auraResetWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: work)
        }
        withAnimation(.easeOut(duration: 0.14)) { pulse = 1.22 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            withAnimation(.easeInOut(duration: 0.22)) { self?.pulse = 1 }
        }
    }
}

struct GhostShape: Shape {
    var phase: Double

    func path(in r: CGRect) -> Path {
        var p = Path()
        let rad = r.width / 2
        let amp = r.height * 0.08
        let hem = r.maxY - amp * 1.35
        p.move(to: CGPoint(x: r.minX, y: r.minY + rad))
        p.addArc(center: CGPoint(x: r.midX, y: r.minY + rad), radius: rad,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: r.maxX, y: hem))
        // Three scallops along the hem that ripple with `phase`.
        let seg = r.width / 3
        for i in 0..<3 {
            let x0 = r.maxX - CGFloat(i) * seg, x1 = x0 - seg
            let peak = amp * (1 + 0.3 * sin(phase + Double(i) * 1.3))
            p.addQuadCurve(to: CGPoint(x: x1, y: hem), control: CGPoint(x: (x0 + x1) / 2, y: hem + 2 * peak))
        }
        p.closeSubpath()
        return p
    }
}

/// The ghost character at any size. `glass: false` is for ImageRenderer (app icon), which can't draw the material.
struct GhostFigure: View {
    var look = CGSize.zero
    var blink = false
    var asleep = false
    var phase = 0.0
    var glass = true

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let shape = GhostShape(phase: phase)
            ZStack {
                if glass {
                    GlassBody(shape: shape)
                } else {
                    shape.fill(.white.opacity(0.92))
                }
                HStack(spacing: w * 0.17) {
                    ForEach(0..<2, id: \.self) { _ in
                        if asleep {
                            Rectangle().fill(Theme.ink).frame(width: w * 0.14, height: max(1, w * 0.035))
                        } else {
                            Ellipse().fill(Theme.ink)
                                .frame(width: w * 0.14, height: w * 0.2)
                                .scaleEffect(x: 1, y: blink ? 0.12 : 1)
                                .offset(x: look.width * w * 0.06, y: look.height * w * 0.06)
                        }
                    }
                }
                .offset(x: w * 0.06, y: -g.size.height * 0.1) // eyes sit a little right, like it's glancing ahead
            }
        }
    }
}

/// Sample the iridescent ramp at 0...1.
func iriColor(_ t: Double) -> Color {
    let stops = [0x62B4FF, 0xC8F4FF, 0xF3BDEF, 0xB29CFF].map { RGB(hex: String(format: "%06X", $0))! }
    let x = min(max(t, 0), 1) * Double(stops.count - 1)
    let i = min(Int(x), stops.count - 2), f = x - Double(i)
    let a = stops[i], b = stops[i + 1]
    return Color(red: a.r + (b.r - a.r) * f, green: a.g + (b.g - a.g) * f, blue: a.b + (b.b - a.b) * f)
}

/// The ghost rasterised into twinkling "+" marks that dissolve below the hem.
struct DotMatrixGhost: View {
    var step: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { c, size in
                let r = CGRect(x: size.width * 0.14, y: 0, width: size.width * 0.72, height: size.height * 0.82)
                let body = GhostShape(phase: reduceMotion ? 0 : t * 2).path(in: r)
                let w = r.width, ew = w * 0.08, eh = w * 0.12, ecy = r.midY - r.height * 0.1
                let ecx = [r.midX + w * 0.06 - w * 0.085 - ew, r.midX + w * 0.06 + w * 0.085 + ew]
                let arm = step * 0.8, thick = max(1, step * 0.28)
                for y in stride(from: step / 2, to: size.height, by: step) {
                    for x in stride(from: step / 2, to: size.width, by: step) {
                        let seed = sin(Double(x) * 12.9898 + Double(y) * 78.233) * 43758.5453
                        let rnd = seed - seed.rounded(.down)
                        let p = CGPoint(x: x, y: y)
                        let inEye = ecx.contains { pow((p.x - $0) / ew, 2) + pow((p.y - ecy) / eh, 2) <= 1 }
                        var opacity: Double
                        if body.contains(p) && !inEye { opacity = 0.95 }
                        else if y > r.maxY - 8, abs(x - r.midX) < w * 0.55, rnd > 0.82 { opacity = 0.35 * (1 - (y - r.maxY) / (size.height - r.maxY + 1)) }
                        else { continue }
                        let twinkle = rnd > 0.92 && sin(t * 2.5 + rnd * 40) > 0.55
                        let col = twinkle ? Color.white : iriColor(Double((x - r.minX) / w + (y - r.minY) / r.height) / 2)
                        c.fill(Path(CGRect(x: x - arm / 2, y: y - thick / 2, width: arm, height: thick)), with: .color(col.opacity(opacity)))
                        c.fill(Path(CGRect(x: x - thick / 2, y: y - arm / 2, width: thick, height: arm)), with: .color(col.opacity(opacity)))
                    }
                }
            }
        }
    }
}

/// The live buddy that rides beside the cursor. Normally click-through; wakes on drags, clipboard, or ⌃⌥G.
struct GhostView: View {
    @ObservedObject var host: GhostHost
    @ObservedObject var prefs = Prefs.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !host.visible)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let asleep = prefs.sleepWhenIdle && !host.bubbleOpen && !host.thinking && !host.dragTarget
                && Date().timeIntervalSince(host.lastMove) > 90
            let lean = (reduceMotion || host.dragTarget) ? 0 : max(-22, min(22, host.velocity.dx * 1.4))
            let bob = reduceMotion ? 0 : sin(t * (asleep ? 0.9 : host.thinking ? 4.2 : 2.2)) * (asleep ? 1 : 2)
            let dodgeAlpha: Double = (host.dodging && !host.bubbleOpen && !host.dragTarget && !host.thinking) ? (prefs.style == .orb ? 0.28 : 0.42) : 1.0

            ZStack {
                if host.dragTarget {
                    Rectangle()
                        .fill(host.dragHover ? Theme.accent.opacity(0.20) : Color.black.opacity(0.32))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(
                                host.dragHover ? Theme.accent : Theme.accent.opacity(0.8),
                                style: StrokeStyle(lineWidth: host.dragHover ? 2 : 1.25, dash: [4, 3])
                            )
                        )
                        .frame(width: 72, height: 72)
                }

                BuddyFigure(style: prefs.style, side: 22 * prefs.size, look: lookVector(),
                            blink: !asleep && t.truncatingRemainder(dividingBy: 4.3) < 0.13,
                            asleep: asleep, phase: reduceMotion ? 0 : t * (host.thinking ? 5.5 : 3))
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .scaleEffect(host.dragHover ? 1.14 : host.pulse)
                    .rotationEffect(.degrees(lean), anchor: .top)
                    .offset(y: bob)

                if host.thinking && !reduceMotion {
                    Canvas { c, size in
                        let cx = size.width / 2, cy = size.height / 2
                        for i in 0..<3 {
                            let a = t * 2.8 + Double(i) * (.pi * 2 / 3)
                            let px = cx + cos(a) * 22, py = cy + sin(a) * 22
                            let col = iriColor(Double(i) / 2.0)
                            c.fill(Path(CGRect(x: px - 2.5, y: py - 0.5, width: 5, height: 1)), with: .color(col.opacity(0.85)))
                            c.fill(Path(CGRect(x: px - 0.5, y: py - 2.5, width: 1, height: 5)), with: .color(col.opacity(0.85)))
                        }
                    }
                    .frame(width: 84, height: 84)
                }

                if asleep {
                    let z = t.truncatingRemainder(dividingBy: 2)
                    Text("z").font(.system(size: 9, weight: .bold, design: .serif).italic())
                        .foregroundStyle(Theme.iri[2])
                        .offset(x: 16, y: -16 - CGFloat(z) * 5).opacity(1 - z / 2)
                }
            }
            .opacity(dodgeAlpha)
            .animation(.easeInOut(duration: 0.18), value: host.dodging)
            .animation(.easeInOut(duration: 0.14), value: host.dragTarget)
            .animation(.easeInOut(duration: 0.12), value: host.dragHover)
        }
        .frame(width: 84, height: 84)
        .allowsHitTesting(false)
    }

    /// Eyes track the cursor (which sits just up-left of the ghost while following).
    private func lookVector() -> CGSize {
        let m = NSEvent.mouseLocation
        if m != host.lastMouse { host.lastMouse = m; host.lastMove = Date() }
        guard let f = host.window?.frame else { return .zero }
        let dx = m.x - f.midX, dy = f.midY - m.y, d = hypot(dx, dy)
        guard d > 1 else { return .zero }
        let k = min(1, d / 120) / d
        return CGSize(width: dx * k, height: dy * k)
    }
}

// MARK: Command bubble (⌃⌥G)

struct BubbleView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var host: GhostHost
    @ObservedObject var prefs = Prefs.shared
    let open: (Route?) -> Void
    let pick: () -> Void
    let select: () -> Void
    let measure: () -> Void
    let acceptCatch: () -> Void
    let hide: () -> Void
    let close: () -> Void

    private var subtitle: String {
        let mode = prefs.style.role.lowercased()
        if let app = host.context.name, !app.isEmpty {
            return "\(mode) · in \(app)"
        }
        return "\(mode) · what are we making?"
    }

    var body: some View {
        VStack(spacing: 0) {
            DotMatrixGhost(step: 3.5).frame(width: 120, height: 116).padding(.top, 18)

            VStack(spacing: 5) {
                Text("\(Text(prefs.name.isEmpty ? "Hey, I'm " : "Hey \(prefs.name.split(separator: " ").first ?? ""), I'm ").font(.system(size: 22, weight: .medium)))\(Text("\(prefs.style.title).").font(Theme.serifItalic))")
                    .tracking(-0.6).foregroundStyle(Theme.text)
                Button {
                    let all = BuddyStyle.allCases
                    if let idx = all.firstIndex(of: prefs.style) {
                        prefs.style = all[(idx + 1) % all.count]
                    }
                } label: {
                    Text(subtitle)
                        .font(.system(size: 11)).tracking(-0.2).foregroundStyle(Theme.subtext)
                }
                .buttonStyle(.plain)
                .help("Click to cycle buddy mode")
            }
            .padding(.top, 6).padding(.bottom, 16)

            Rectangle().fill(Theme.line).frame(height: 1)

            if let pending = host.pendingCatch {
                BubbleRow(icon: pending.bubbleIcon, title: pending.bubbleTitle, key: "\r", keyLabel: "↩", action: acceptCatch) {
                    if let rgb = pending.color {
                        Rectangle().fill(rgb.color).frame(width: 10, height: 10)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.lineStrong, lineWidth: 1))
                    } else {
                        Text("just copied")
                    }
                }
                Rectangle().fill(Theme.line).frame(height: 1)
            }

            BubbleRow(icon: "square.grid.2x2", title: store.currentBoard.name, key: "1", action: { open(.board(store.boardID)) }) {
                Text(store.items.isEmpty ? "empty" : "\(store.items.count) image\(store.items.count == 1 ? "" : "s")")
            }
            BubbleRow(icon: "swatchpalette", title: "Palette", key: "2", action: { open(.palette) }) {
                if store.swatches.isEmpty { Text("no swatches") } else {
                    HStack(spacing: 2) {
                        ForEach(store.swatches.prefix(5), id: \.self) { hex in
                            Rectangle().fill((RGB(hex: hex) ?? .black).color).frame(width: 10, height: 10)
                        }
                    }
                }
            }
            BubbleRow(icon: "eyedropper", title: "Pick a color", key: "3", action: pick) { Text("anywhere") }
            BubbleRow(icon: "viewfinder", title: "Select & ask", key: "4", action: select) { Text(selectKeyLabel) }
            BubbleRow(icon: "ruler", title: "Measure", key: "5", action: measure) { Text("px") }
            Rectangle().fill(Theme.line).frame(height: 1)

            HStack(spacing: 10) {
                Button("Open Ghostly") { open(nil) }.buttonStyle(BoxButtonStyle(primary: true))
                Spacer()
                Text(hotKeyLabel).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext)
                Button("hide", action: hide).buttonStyle(.plain)
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext).underline()
            }
            .padding(12)
        }
        .frame(width: 300)
        .glassPanel()
        .environment(\.colorScheme, .dark)
        .onExitCommand(perform: close)
    }
}

struct BubbleRow<Detail: View>: View {
    let icon: String
    let title: String
    let key: Character
    var keyLabel: String? = nil
    let action: () -> Void
    @ViewBuilder let detail: () -> Detail
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 12)).frame(width: 18)
                    .foregroundStyle(hover ? Theme.accent : Theme.subtext)
                Text(title).font(.system(size: 13)).tracking(-0.2).foregroundStyle(Theme.text).lineLimit(1)
                Spacer()
                detail().font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.subtext)
                Text(keyLabel ?? String(key)).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.subtext)
                    .frame(width: 16, height: 16).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.lineStrong, lineWidth: 1))
            }
            .padding(.horizontal, 14).frame(height: 38)
            .background(hover ? Theme.surface2 : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(key), modifiers: [])
        .onHover { hover = $0 }
        .animation(.easeInOut(duration: 0.12), value: hover)
    }
}

// MARK: Icons

/// 1024×1024 app icon: iridescent ghost glowing on a deep purple-black tile.
struct AppIconView: View {
    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 185, style: .continuous)
        ZStack {
            // Colour rings sampled from the owner's reference: dark hollow, violet, pale lilac rim.
            tile.fill(RadialGradient(stops: [.init(color: Color(hex: 0x140F20), location: 0.000),
                                             .init(color: Color(hex: 0x140F20), location: 0.244),
                                             .init(color: Color(hex: 0x181325), location: 0.293),
                                             .init(color: Color(hex: 0x18112B), location: 0.341),
                                             .init(color: Color(hex: 0x1D133D), location: 0.390),
                                             .init(color: Color(hex: 0x261858), location: 0.439),
                                             .init(color: Color(hex: 0x332079), location: 0.488),
                                             .init(color: Color(hex: 0x472D9D), location: 0.537),
                                             .init(color: Color(hex: 0x5D3FBD), location: 0.585),
                                             .init(color: Color(hex: 0x7656D7), location: 0.634),
                                             .init(color: Color(hex: 0x8E6FE7), location: 0.683),
                                             .init(color: Color(hex: 0xA689F0), location: 0.732),
                                             .init(color: Color(hex: 0xB89EF2), location: 0.780),
                                             .init(color: Color(hex: 0xC5B2F2), location: 0.829),
                                             .init(color: Color(hex: 0xCFC4F4), location: 0.878),
                                             .init(color: Color(hex: 0xEDE4F8), location: 1.000)],
                                     center: UnitPoint(x: 0.5, y: 0.47), startRadius: 0, endRadius: 545))
            HStack(spacing: 52) {
                ForEach(0..<2, id: \.self) { _ in
                    Ellipse().fill(Color(hex: 0xD6E4FF))
                        .frame(width: 40, height: 58)
                        .shadow(color: Color(hex: 0xB4C2FF), radius: 12)
                        .shadow(color: Color(hex: 0x7B5CFF).opacity(0.8), radius: 36)
                }
            }
            .offset(y: -25)
        }
        .frame(width: 824, height: 824)
        .frame(width: 1024, height: 1024)
    }
}

/// Menu bar template: ghost silhouette with eyes cut out.
struct MenuBarGhost: View {
    var body: some View {
        ZStack {
            GhostShape(phase: 0).fill(.black)
            HStack(spacing: 3) {
                Ellipse().frame(width: 2.6, height: 3.8)
                Ellipse().frame(width: 2.6, height: 3.8)
            }
            .offset(y: -2)
            .blendMode(.destinationOut)
        }
        .compositingGroup()
        .frame(width: 14, height: 16)
        .padding(1)
    }
}

@MainActor func exportIconset(to dir: String) {
    let url = URL(fileURLWithPath: dir)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    for s in [16, 32, 128, 256, 512] {
        for k in [1, 2] {
            let r = ImageRenderer(content: AppIconView())
            r.scale = CGFloat(s * k) / 1024
            guard let cg = r.cgImage,
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                fatalError("icon render failed at \(s)@\(k)x")
            }
            try! png.write(to: url.appendingPathComponent("icon_\(s)x\(s)\(k == 2 ? "@2x" : "").png"))
        }
    }
}
