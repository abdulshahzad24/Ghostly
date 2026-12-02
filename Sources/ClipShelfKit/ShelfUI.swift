import SwiftUI
import AppKit

// MARK: - Palette (neutral glass with Ghostly's one accent)

enum Palette {
    static let espresso = Color(white: 0.06)
    static let amber    = Color(red: 0.663, green: 0.722, blue: 1.0)
    static let honey    = Color(red: 0.663, green: 0.722, blue: 1.0)
    static let cream    = Color(white: 0.96)
}

// Cheap, cached time formatting (formatting dates inside views is slow)
enum ClipTime {
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
}

extension ClipItem {
    var timeString: String { ClipTime.formatter.string(from: date) }
}

// MARK: - Shared UI state

final class ShelfState: ObservableObject {
    @Published var isOpen = false
}

// MARK: - Filters

enum ClipFilter: String, CaseIterable {
    case all = "All", text = "Text", links = "Links", images = "Images", screenshots = "Screenshots", files = "Files"

    func matches(_ i: ClipItem) -> Bool {
        switch self {
        case .all: return true
        case .text: return i.kind == .text
        case .links: return i.kind == .link
        case .images: return i.kind == .image && !i.isScreenshot
        case .screenshots: return i.isScreenshot
        case .files: return i.kind == .files
        }
    }
}

// Cards drift up and fade in, one after another (short, so opening feels instant)
struct ShelfEntrance: ViewModifier {
    let index: Int
    let isOpen: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isOpen ? 1 : 0)
            .offset(y: isOpen ? 0 : 14)
            .animation(
                .smooth(duration: 0.42)
                    .delay(isOpen ? 0.04 + Double(min(index, 6)) * 0.035 : 0),
                value: isOpen)
    }
}

// Soft press-in feedback for custom buttons
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.smooth(duration: 0.15), value: configuration.isPressed)
    }
}

// A real button: outlined capsule, trash glyph, hover fill, press feedback, dims when there's nothing to clear
struct ClearButton: View {
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let lit = hovering && enabled
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "trash")
                    .font(.system(size: 10, weight: .medium))
                Text("Clear")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundColor(.white.opacity(lit ? 0.95 : 0.72))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(lit ? 0.14 : 0.06)))
            .overlay(Capsule().stroke(Color.white.opacity(lit ? 0.32 : 0.18), lineWidth: 0.7))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.2), value: hovering)
    }
}

// MARK: - App glyph, drawn as outlines (three stacked panels + play mark, from the icon)

struct GlyphPanel: Shape {
    let unit: CGRect          // position inside a 1x1 box
    let radius: CGFloat       // as a fraction of the box width

    func path(in rect: CGRect) -> Path {
        let f = CGRect(x: rect.minX + unit.minX * rect.width,
                       y: rect.minY + unit.minY * rect.height,
                       width: unit.width * rect.width,
                       height: unit.height * rect.height)
        return Path(roundedRect: f, cornerRadius: radius * rect.width, style: .continuous)
    }
}

struct GlyphPlay: Shape {
    func path(in rect: CGRect) -> Path {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        var p = Path()
        p.move(to: pt(0.66, 0.34))
        p.addLine(to: pt(0.66, 0.66))
        p.addLine(to: pt(0.84, 0.50))
        p.closeSubpath()
        return p
    }
}

struct ShelfGlyph: View {
    var size: CGFloat = 24
    private var stroke: StrokeStyle { StrokeStyle(lineWidth: size * 0.055, lineCap: .round, lineJoin: .round) }

    var body: some View {
        ZStack {
            GlyphPanel(unit: CGRect(x: 0.03, y: 0.34, width: 0.16, height: 0.32), radius: 0.07)
                .stroke(Color.white.opacity(0.35), style: stroke)
            GlyphPanel(unit: CGRect(x: 0.25, y: 0.24, width: 0.21, height: 0.52), radius: 0.09)
                .stroke(Color.white.opacity(0.62), style: stroke)
            GlyphPanel(unit: CGRect(x: 0.54, y: 0.10, width: 0.42, height: 0.80), radius: 0.14)
                .stroke(Color.white.opacity(0.9),
                        style: stroke)
            GlyphPlay()
                .stroke(Color.white.opacity(0.9), style: stroke)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Shelf

struct ShelfView: View {
    @ObservedObject var store: ClipStore
    @ObservedObject var state: ShelfState
    @State private var filter: ClipFilter = .all
    @Namespace private var ns

    private let shape = RoundedRectangle(cornerRadius: ShelfController.radius)

    private var shown: [ClipItem] { store.sorted.filter { filter.matches($0) } }

    // Only offer categories that actually have something in them (less clutter)
    private var tabs: [ClipFilter] {
        ClipFilter.allCases.filter { f in f == .all || store.items.contains(where: f.matches) }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            chrome
                .opacity(state.isOpen ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: state.isOpen)

            VStack(alignment: .leading, spacing: 0) {
                header
                content
            }
            .padding(.top, 14)
            .opacity(state.isOpen ? 1 : 0)
            .animation(.easeOut(duration: 0.22).delay(state.isOpen ? 0.05 : 0), value: state.isOpen)

            // hairline edge
            shape
                .stroke(.white.opacity(0.16), lineWidth: 0.8)
                .opacity(state.isOpen ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: state.isOpen)
                .allowsHitTesting(false)
        }
        .frame(width: ShelfController.width, height: ShelfController.height, alignment: .topLeading)
        .clipShape(shape)
    }

    // Smoked glass: the window's own blur shows through one flat tint.
    private var chrome: some View { Color.black.opacity(0.22) }

    // Wordmark · tabs · clear. Nothing else.
    private var header: some View {
        HStack(spacing: 0) {
            ShelfGlyph(size: 24)

            Spacer(minLength: 12)

            HStack(spacing: 2) {
                ForEach(tabs, id: \.self) { f in
                    Text(f.rawValue)
                        .font(.system(size: 11.5, weight: filter == f ? .medium : .regular))
                        .foregroundColor(filter == f ? .white : .white.opacity(0.45))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if filter == f {
                                Capsule()
                                    .fill(Color.white.opacity(0.12))
                                    .matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                        .onTapGesture {
                            withAnimation(.smooth(duration: 0.3)) { filter = f }
                        }
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 10) {
                Text("\(store.items.count)")
                    .font(.system(size: 11.5, weight: .light))
                    .foregroundColor(.white.opacity(0.35))
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.35), value: store.items.count)
                ClearButton(enabled: store.items.contains(where: { !$0.pinned })) { store.clearUnpinned() }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 26)
    }

    private var content: some View {
        Group {
            if shown.isEmpty {
                Text(store.items.isEmpty ? "copy something and it lands here"
                                         : "nothing here yet")
                    .font(.system(size: 13, weight: .light))
                    .tracking(0.2)
                    .foregroundColor(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, 20)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { idx, item in
                            CardView(item: item, store: store)
                                .equatable()        // a card only redraws when ITS item changes
                                .modifier(ShelfEntrance(index: idx, isOpen: state.isOpen))
                                .transition(.asymmetric(
                                    insertion: .scale(scale: 0.92).combined(with: .opacity),
                                    removal: .scale(scale: 0.92).combined(with: .opacity)))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
                }
                // soft fade at both edges instead of a hard cut-off
                .mask(
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 22)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 34)
                    }
                )
            }
        }
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Async thumbnail (never decodes images on the main thread)

struct AsyncThumb<Placeholder: View>: View {
    enum Mode { case image(maxSize: CGFloat), preview }

    let url: URL?
    var mode: Mode = .image(maxSize: 640)
    var fill = true                                   // fill the card, or fit inside it like a page
    var pointSize = CGSize(width: 140, height: 150)
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: NSImage?

    var body: some View {
        // The image is an overlay, so it can never change the card's size
        Color.clear
            .overlay {
                if let image = image {
                    if fill {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(nsImage: image).resizable().scaledToFit()
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                            .padding(16)
                    }
                } else {
                    placeholder()
                }
            }
            .clipped()
            .task(id: url) {
                guard let url = url else { return }
                let mode = self.mode, size = pointSize
                if let hit = Thumbs.cached(url, preview: isPreview) { image = hit; return }
                let loaded: NSImage?
                switch mode {
                case .image(let maxSize):
                    loaded = await Task.detached(priority: .userInitiated) {
                        Thumbs.image(at: url, maxSize: maxSize)
                    }.value
                case .preview:
                    loaded = await Thumbs.preview(at: url, pointSize: size)
                }
                withAnimation(.smooth(duration: 0.3)) { image = loaded }
            }
    }

    private var isPreview: Bool {
        if case .preview = mode { return true }
        return false
    }
}

// MARK: - Card

struct CardView: View, Equatable {
    let item: ClipItem
    let store: ClipStore          // plain reference (not observed) so cards don't all redraw on every change
    @State private var hovering = false
    @State private var copied = false

    static let w: CGFloat = 108
    static let h: CGFloat = 112
    private let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    static func == (l: CardView, r: CardView) -> Bool { l.item == r.item }

    private static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "webp"]

    private var caption: String {
        switch item.kind {
        case .text: return "Text"
        case .link: return "Link"
        case .image: return item.isScreenshot ? "Screenshot" : "Image"
        case .files:
            let paths = item.filePaths ?? []
            if paths.count == 1 { return (paths[0] as NSString).lastPathComponent }
            return "\(paths.count) files"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topTrailing) {
                content
                    .frame(width: Self.w, height: Self.h)
                    .background(Color.white.opacity(hovering ? 0.10 : 0.065))
                    .clipShape(shape)
                    .overlay(shape.stroke(Color.white.opacity(hovering ? 0.22 : 0.10), lineWidth: 0.7))

                if item.pinned {
                    Circle()
                        .fill(Palette.honey)
                        .frame(width: 6, height: 6)
                        .shadow(color: Palette.amber.opacity(0.8), radius: 4)
                        .padding(11)
                        .frame(width: Self.w, height: Self.h, alignment: .topLeading)
                        .allowsHitTesting(false)
                }

                if hovering {
                    HStack(spacing: 5) {
                        if item.kind == .link {
                            glassButton("arrow.up.right") {
                                if let t = item.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                                   let u = URL(string: t) { NSWorkspace.shared.open(u) }
                            }
                        }
                        if item.kind == .files {
                            glassButton("folder") {
                                let urls = (item.filePaths ?? []).map { URL(fileURLWithPath: $0) }
                                NSWorkspace.shared.activateFileViewerSelecting(urls)
                            }
                        }
                        glassButton(item.pinned ? "pin.slash" : "pin") { store.togglePin(item) }
                        glassButton("xmark") { store.delete(item) }
                    }
                    .padding(8)
                    .transition(.scale(scale: 0.7, anchor: .topTrailing).combined(with: .opacity))
                }

                if copied {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Color.white.opacity(0.88)
                        VStack(spacing: 5) {
                            Image(systemName: "checkmark").font(.system(size: 20, weight: .light))
                            Text("copied")
                                .font(.system(size: 11, weight: .medium))
                                .tracking(0.4)
                        }
                        .foregroundColor(Palette.espresso)
                    }
                    .frame(width: Self.w, height: Self.h)
                    .clipShape(shape)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            // lift (no glow, no overshoot: calm)
            .scaleEffect(hovering ? 1.025 : 1)
            .shadow(color: .black.opacity(hovering ? 0.35 : 0), radius: 14, y: 6)

            HStack(spacing: 6) {
                Text(caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(item.timeString)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .opacity(0.75)
            }
            .font(.system(size: 10, weight: .regular))
            .foregroundColor(.white.opacity(hovering ? 0.6 : 0.38))
            .padding(.horizontal, 6)
            .frame(width: Self.w)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.28), value: hovering)
        .onTapGesture {
            store.copy(item)
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            withAnimation(.smooth(duration: 0.25)) { copied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                withAnimation(.smooth(duration: 0.3)) { copied = false }
            }
        }
        .onDrag { dragProvider() }
    }

    // MARK: Card faces

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .text:
            Text(tidy(item.text ?? "").prefix(220))
                .font(.system(size: 12.5))
                .lineSpacing(2.5)
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(7)
                .multilineTextAlignment(.leading)
                .padding(15)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .mask(
                    LinearGradient(stops: [.init(color: .black, location: 0.62),
                                           .init(color: .clear, location: 1.0)],
                                   startPoint: .top, endPoint: .bottom)
                )

        case .link:
            linkFace

        case .image:
            AsyncThumb(url: store.storedURL(item.imageFile), mode: .image(maxSize: 640)) {
                Color.clear
            }

        case .files:
            filesFace
        }
    }

    private var linkFace: some View {
        let t = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: t)
        let host = (url?.host ?? t).replacingOccurrences(of: "www.", with: "")
        var rest = url?.path ?? ""
        if rest == "/" { rest = "" }
        let letter = String(host.first.map { String($0) } ?? "•").uppercased()

        return VStack(alignment: .leading, spacing: 0) {
            Text(letter)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Palette.cream)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Palette.amber.opacity(0.22)))
                .overlay(Circle().stroke(Palette.amber.opacity(0.35), lineWidth: 0.6))
            Spacer(minLength: 8)
            Text(host)
                .font(.system(size: 16, weight: .light))
                .tracking(-0.3)
                .foregroundColor(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if !rest.isEmpty {
                Text(rest)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.4))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 3)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder private var filesFace: some View {
        let paths = item.filePaths ?? []
        let first = paths.first ?? ""
        let url = URL(fileURLWithPath: first)
        let ext = url.pathExtension.lowercased()
        let icon = fileIcon(first)

        if paths.count == 1, Self.imageExts.contains(ext) {
            AsyncThumb(url: url, mode: .image(maxSize: 640)) { icon }
        } else if paths.count == 1 {
            // PDFs, docs, videos, etc. get a real Quick Look preview, icon while it loads
            AsyncThumb(url: url, mode: .preview, fill: false,
                       pointSize: CGSize(width: Self.w, height: Self.h)) { icon }
        } else {
            ZStack(alignment: .bottomTrailing) {
                icon
                Text("\(paths.count)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Palette.espresso)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Palette.cream))
                    .padding(12)
            }
        }
    }

    private func fileIcon(_ path: String) -> some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .scaledToFit()
            .frame(width: 54, height: 54)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Collapse tabs / line breaks / big gaps so previews stay tidy
    private func tidy(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func glassButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.ultraThinMaterial))
                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // Drag a card straight into another app
    private func dragProvider() -> NSItemProvider {
        switch item.kind {
        case .text:
            return NSItemProvider(object: (item.text ?? "") as NSString)
        case .link:
            let t = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let u = URL(string: t) { return NSItemProvider(object: u as NSURL) }
            return NSItemProvider(object: t as NSString)
        case .image:
            if let url = store.storedURL(item.imageFile) {
                return NSItemProvider(contentsOf: url) ?? NSItemProvider()
            }
            return NSItemProvider()
        case .files:
            if let p = item.filePaths?.first {
                return NSItemProvider(contentsOf: URL(fileURLWithPath: p)) ?? NSItemProvider()
            }
            return NSItemProvider()
        }
    }
}
