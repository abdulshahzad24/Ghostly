import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// primary = solid white pill; otherwise a quiet translucent one.
struct BoxButtonStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: primary ? .semibold : .medium))
            .padding(.horizontal, primary ? 14 : 12).frame(height: 28)
            .foregroundStyle(primary ? Theme.onBevel : Theme.text)
            .background(primary ? Theme.bevel : Theme.surface2, in: Capsule())
            .overlay(Capsule().stroke(Theme.line, lineWidth: primary ? 0 : 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// Behind-window blur used by the main window and floating panels.
struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

extension View {
    /// A floating glass card (bubble, answer panel).
    func glassPanel(_ radius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Theme.bg).background(Glass()).clipShape(shape).overlay(shape.stroke(Theme.line, lineWidth: 1))
    }
}

// MARK: Palette inspector

struct PaletteView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let c = store.current
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    Rectangle().fill(c.color).frame(width: 132, height: 132)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                    VStack(alignment: .leading, spacing: 6) {
                        valueRow("HEX", c.hex)
                        valueRow("RGB", c.rgbString)
                        valueRow("HSL", c.hslString)
                        HStack(spacing: 12) {
                            contrastBadge("on white", c.contrast(with: .white), fg: c, bg: .white)
                            contrastBadge("on black", c.contrast(with: .black), fg: c, bg: .black)
                        }
                        .padding(.top, 6)
                    }
                }

                HStack(spacing: 8) {
                    Button { store.pickColor() } label: { Label("Pick from Screen", systemImage: "eyedropper") }
                        .buttonStyle(BoxButtonStyle(primary: true))
                    Button("Save Swatch") { store.saveSwatch(c.hex) }.buttonStyle(BoxButtonStyle())
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("SAVED SWATCHES").font(.system(size: 11, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.subtext)
                        Spacer()
                        if !store.swatches.isEmpty {
                            Button("Copy All") { store.copy(store.swatches.joined(separator: ", ")) }.buttonStyle(BoxButtonStyle())
                        }
                    }
                    if store.swatches.isEmpty {
                        Text("Pick colors from anywhere on screen, or extract them from a moodboard image.")
                            .font(.system(size: 11)).foregroundStyle(Theme.subtext)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(store.swatches, id: \.self) { hex in
                            let rgb = RGB(hex: hex) ?? .black
                            VStack(spacing: 3) {
                                Rectangle().fill(rgb.color).frame(height: 44)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(hex == c.hex ? Theme.accent : Theme.line, lineWidth: hex == c.hex ? 2 : 1))
                                Text(hex).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.subtext)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { store.current = rgb }
                            .help("\(hex) · click to inspect, right-click for more")
                            .contextMenu {
                                Button("Copy HEX") { store.copy(hex) }
                                Button("Copy RGB") { store.copy(rgb.rgbString) }
                                Button("Copy HSL") { store.copy(rgb.hslString) }
                                Divider()
                                Button("Remove", role: .destructive) { store.swatches.removeAll { $0 == hex } }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.subtext).frame(width: 30, alignment: .leading)
            Text(value).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled)
            Spacer(minLength: 0)
            Button { store.copy(value) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.plain).foregroundStyle(Theme.subtext).help("Copy \(value)")
        }
    }

    private func contrastBadge(_ label: String, _ ratio: Double, fg: RGB, bg: RGB) -> some View {
        HStack(spacing: 6) {
            Text("Aa").font(.system(size: 13, weight: .semibold)).foregroundStyle(fg.color)
                .frame(width: 28, height: 22).background(bg.color).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
            VStack(alignment: .leading, spacing: 0) {
                Text(String(format: "%.2f:1", ratio)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text)
                Text("\(label) · \(ratio >= 7 ? "AAA" : ratio >= 4.5 ? "AA" : ratio >= 3 ? "AA large" : "fail")")
                    .font(.system(size: 9)).foregroundStyle(Theme.subtext)
            }
        }
    }
}
