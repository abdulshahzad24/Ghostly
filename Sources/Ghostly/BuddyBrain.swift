import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: Frontmost App Context

struct AppContext: Equatable {
    enum Category: Equatable {
        case design, browser, code, writing, general
    }

    var name: String?
    var bundleID: String?
    var category: Category = .general

    static let empty = AppContext()

    static func classify(bundleID: String?, name: String?) -> Category {
        let id = (bundleID ?? "").lowercased()
        let n = (name ?? "").lowercased()
        let combined = id + " " + n

        let designKeys = ["figma", "sketch", "adobe", "illustrator", "photoshop", "affinity", "framer", "linearity", "blender", "pixelmator", "rive", "spline", "principle", "zeplin", "canva"]
        if designKeys.contains(where: { combined.contains($0) }) { return .design }

        let browserKeys = ["safari", "chrome", "chromium", "arc", "firefox", "brave", "orion", "edge", "zen", "dia", "opera", "vivaldi", "webkit"]
        if browserKeys.contains(where: { combined.contains($0) }) { return .browser }

        let codeKeys = ["xcode", "vscode", "visual studio", "cursor", "zed", "terminal", "iterm", "ghostty", "warp", "nova", "jetbrains", "intellij", "sublime", "neovim", "alacritty"]
        if codeKeys.contains(where: { combined.contains($0) }) { return .code }

        let writingKeys = ["notes", "notion", "linear", "slack", "discord", "mail", "pages", "obsidian", "bear", "ulysses", "ia writer", "craft", "messages", "word", "docs"]
        if writingKeys.contains(where: { combined.contains($0) }) { return .writing }

        return .general
    }

    static func from(_ app: NSRunningApplication?) -> AppContext {
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return .empty }
        let name = app.localizedName
        let id = app.bundleIdentifier
        return AppContext(name: name, bundleID: id, category: classify(bundleID: id, name: name))
    }

    var aiNote: String? {
        guard let name, !name.isEmpty else { return nil }
        return "Captured while working in \(name)."
    }

    /// Blends the active buddy's default chips with frontmost app context without changing the 2×2 grid.
    static func smartChips(for style: BuddyStyle, category: Category, isText: Bool = false) -> [String] {
        if isText { return style.textChips }
        var chips = style.defaultChips
        switch (style, category) {
        case (.ghost, .design):
            chips[0] = "Critique hierarchy"
        case (.ghost, .code):
            chips[0] = "Explain this UI/code"
        case (.ghost, .writing):
            chips[2] = "Tighten this copy"
        case (.pixel, .code):
            chips[1] = "SwiftUI / CSS fix"
        case (.blob, .browser):
            chips[1] = "Extract brand palette"
        case (.spark, .design):
            chips[2] = "Sharpen UI labels"
        default:
            break
        }
        return chips
    }
}

// MARK: Clipboard Catch

enum ClipboardCatch {
    case image(NSImage)
    case color(RGB, raw: String)
    case text(String)

    var actionLabel: String {
        switch self {
        case .image: return "+ board"
        case .color(let rgb, _): return "\(rgb.hex) +"
        case .text: return "ask spark"
        }
    }

    var bubbleTitle: String {
        switch self {
        case .image: return "Stash copied image"
        case .color(let rgb, _): return "Save \(rgb.hex) to palette"
        case .text: return "Ask Spark about copy"
        }
    }

    var bubbleIcon: String {
        switch self {
        case .image: return "photo.badge.plus"
        case .color: return "paintpalette"
        case .text: return "sparkles"
        }
    }

    var color: RGB? {
        if case .color(let rgb, _) = self { return rgb }
        return nil
    }
}

// MARK: Shake-to-Summon Detector

/// Detects brisk horizontal cursor shakes (≥4 direction reversals in 0.45s) without extra permissions.
/// Fires once when exactly the chord has been held for `delay` without any key being typed.
struct HoldDetector {
    var delay: TimeInterval = 0.35
    private var start: TimeInterval?
    private var spent = false
    private(set) var active = false

    /// `sinceKey`: seconds since the last key press, so ⌥⌘-shortcuts never open anything.
    mutating func feed(down: Bool, sinceKey: TimeInterval, time: TimeInterval) -> Bool? {
        guard down else {
            let was = active
            start = nil; spent = false; active = false
            return was ? false : nil
        }
        let t = start ?? time
        start = t
        if sinceKey < time - t { spent = true }
        guard !active, !spent, time - t >= delay else { return nil }
        active = true
        return true
    }
}

struct ShakeDetector {
    private var lastX: CGFloat?
    private var lastDir: Int = 0
    private var travel: CGFloat = 0
    private var reversals: [TimeInterval] = []
    private var cooldownUntil: TimeInterval = 0

    mutating func reset() {
        lastX = nil; lastDir = 0; travel = 0; reversals.removeAll()
    }

    mutating func feed(x: CGFloat, time: TimeInterval) -> Bool {
        if time < cooldownUntil { lastX = x; return false }
        guard let prev = lastX else { lastX = x; return false }
        let dx = x - prev
        lastX = x
        guard abs(dx) > 1.5 else { return false }

        let dir = dx > 0 ? 1 : -1
        if lastDir == 0 {
            lastDir = dir
            travel = abs(dx)
            return false
        }
        if dir == lastDir {
            travel += abs(dx)
            return false
        }
        // Direction reversed: only count meaningful sweeps so micro-jitter never triggers.
        if travel >= 32 {
            reversals.append(time)
            reversals.removeAll { time - $0 > 0.45 }
            if reversals.count >= 4 {
                reversals.removeAll()
                lastDir = 0
                travel = 0
                cooldownUntil = time + 1.2
                return true
            }
        }
        lastDir = dir
        travel = abs(dx)
        return false
    }
}

// MARK: Floating Micro-Pill beside the Buddy

enum BuddyPillContent {
    case none
    case catchItem(ClipboardCatch, boardName: String)
    case peek(x: Int, y: Int, color: RGB?, canGrab: Bool)
    case flash(String, RGB?)
}

final class BuddyPillModel: ObservableObject {
    @Published var content: BuddyPillContent = .none
    var isVisible: Bool {
        if case .none = content { return false }
        return true
    }
}

/// Tiny retro-bevel tag anchored beside the cursor buddy; appears only when actionable or peeking.
struct BuddyPillView: View {
    @ObservedObject var model: BuddyPillModel
    let onAction: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        Group {
            switch model.content {
            case .none:
                EmptyView()
            case .catchItem(let item, let boardName):
                HStack(spacing: 0) {
                    Button(action: onAction) {
                        HStack(spacing: 6) {
                            if let rgb = item.color {
                                Rectangle().fill(rgb.color).frame(width: 10, height: 10)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.black.opacity(0.45), lineWidth: 1))
                            } else {
                                Image(systemName: item.bubbleIcon).font(.system(size: 9, weight: .bold))
                            }
                            Text(label(for: item, boardName: boardName))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.onBevel)
                        .padding(.leading, 8).padding(.trailing, 6).frame(height: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Rectangle().fill(Color(hex: 0x6E6E6E).opacity(0.6)).frame(width: 1, height: 12)

                    Button(action: onDismiss) {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Theme.onBevel.opacity(0.75))
                            .frame(width: 20, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .background(Theme.bevel, in: Capsule())
                .fixedSize()

            case .peek(let x, let y, let color, let canGrab):
                HStack(spacing: 6) {
                    if let rgb = color {
                        Rectangle().fill(rgb.color).frame(width: 10, height: 10)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.black.opacity(0.45), lineWidth: 1))
                        Text(rgb.hex).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        Text("·").font(.system(size: 10, design: .monospaced)).opacity(0.55)
                    }
                    if canGrab {
                        Text("click image").font(.system(size: 10, weight: .semibold, design: .monospaced))
                    } else {
                        Text("\(x), \(y)").font(.system(size: 10, weight: .medium, design: .monospaced))
                    }
                }
                .foregroundStyle(Theme.onBevel)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Theme.bevel, in: Capsule())
                .fixedSize()

            case .flash(let msg, let color):
                HStack(spacing: 6) {
                    if let rgb = color {
                        Rectangle().fill(rgb.color).frame(width: 10, height: 10)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.black.opacity(0.45), lineWidth: 1))
                    }
                    Text(msg).font(.system(size: 10, weight: .semibold, design: .monospaced)).lineLimit(1)
                }
                .foregroundStyle(Theme.onBevel)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Theme.bevel, in: Capsule())
                .fixedSize()
            }
        }
        .padding(2)
    }

    private func label(for item: ClipboardCatch, boardName: String) -> String {
        switch item {
        case .image:
            let short = boardName.count > 12 ? String(boardName.prefix(11)) + "…" : boardName
            return "+ \(short)"
        case .color(let rgb, _):
            return "\(rgb.hex) +"
        case .text:
            return "ask spark"
        }
    }
}

// MARK: Drop-to-Feed AppKit Wrapper for the Ghost Panel

/// Hosts the SwiftUI ghost and accepts dropped images from Finder, Safari/Chrome/Arc, Photos, Preview & Figma.
final class GhostDropView: NSView {
    var onHoverChange: (Bool) -> Void = { _ in }
    var onDropImage: (NSImage) -> Void = { _ in }
    var onDropEnded: () -> Void = {}

    private static let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        var types: [NSPasteboard.PasteboardType] = [
            .fileURL, .URL, .tiff, .png, .html,
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.image"),
            NSPasteboard.PasteboardType("public.heic"),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            NSPasteboard.PasteboardType("com.compuserve.gif"),
        ]
        types.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        registerForDraggedTypes(types)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAccept(sender.draggingPasteboard) else { return [] }
        onHoverChange(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onHoverChange(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onHoverChange(false)
        onDropEnded()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHoverChange(false)
        let pb = sender.draggingPasteboard

        // 1. Local image files (Finder, Desktop, etc.) — supports multi-file drop
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let imgs = urls.filter { isImageURL($0) }.compactMap { loadImage(fromFileURL: $0) }
            if !imgs.isEmpty {
                imgs.forEach { onDropImage($0) }
                return true
            }
        }

        // 2. File promises (Safari, Photos, Preview, Mail)
        if let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver], !receivers.isEmpty {
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("GhostlyDrops", isDirectory: true)
            try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            for receiver in receivers {
                receiver.receivePromisedFiles(atDestination: dest, options: [:], operationQueue: Self.promiseQueue) { [weak self] url, error in
                    guard error == nil, let img = loadImage(fromFileURL: url) else { return }
                    DispatchQueue.main.async { self?.onDropImage(img) }
                }
            }
            return true
        }

        // 3. Raw image bytes (PNG, TIFF, JPEG, WebP, HEIC, GIF)
        if let img = loadRawImage(from: pb) {
            onDropImage(img)
            return true
        }

        // 4. Web image URL (Chrome, Safari, Arc, Firefox) or `<img src="...">` inside HTML
        if let remoteURL = extractRemoteImageURL(from: pb) {
            URLSession.shared.dataTask(with: remoteURL) { [weak self] data, _, _ in
                guard let data, let img = NSImage(data: data) else { return }
                DispatchQueue.main.async { self?.onDropImage(img) }
            }.resume()
            return true
        }

        return false
    }

    private func canAccept(_ pb: NSPasteboard) -> Bool {
        pasteboardHasDroppableImage(pb)
    }
}

private func loadImage(fromFileURL url: URL) -> NSImage? {
    if let img = NSImage(contentsOf: url), img.isValid { return img }
    if let data = try? Data(contentsOf: url), let img = NSImage(data: data) { return img }
    return nil
}

private func loadRawImage(from pb: NSPasteboard) -> NSImage? {
    let rawTypes: [NSPasteboard.PasteboardType] = [
        .png,
        NSPasteboard.PasteboardType("public.jpeg"),
        NSPasteboard.PasteboardType("org.webmproject.webp"),
        NSPasteboard.PasteboardType("public.heic"),
        NSPasteboard.PasteboardType("com.compuserve.gif"),
        .tiff,
        NSPasteboard.PasteboardType("public.image"),
    ]
    for t in rawTypes {
        if let data = pb.data(forType: t), let img = NSImage(data: data) { return img }
    }
    if let img = NSImage(pasteboard: pb) { return img }
    return nil
}

func extractRemoteImageURL(from pb: NSPasteboard) -> URL? {
    if let html = pb.string(forType: .html), let src = firstImgSrc(in: html), let url = URL(string: src),
       let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
        return url
    }
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
        for u in urls where !u.isFileURL {
            if let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" { return u }
        }
    }
    if let s = pb.string(forType: .URL), let u = URL(string: s),
       let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" {
        return u
    }
    return nil
}

func firstImgSrc(in html: String) -> String? {
    guard let imgRange = html.range(of: "<img", options: .caseInsensitive) else { return nil }
    let tail = html[imgRange.lowerBound...]
    guard let srcRange = tail.range(of: "src=", options: .caseInsensitive) else { return nil }
    var rest = tail[srcRange.upperBound...].drop(while: { $0 == " " || $0 == "\t" })
    guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
    rest = rest.dropFirst()
    guard let end = rest.firstIndex(of: quote) else { return nil }
    return String(rest[..<end]).replacingOccurrences(of: "&amp;", with: "&")
}

func isImageURL(_ url: URL) -> Bool {
    if url.isFileURL, let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
        return type.conforms(to: .image)
    }
    let ext = url.pathExtension.lowercased()
    return ["png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "tif", "bmp", "svg", "avif"].contains(ext)
}

func pasteboardHasDroppableImage(_ pb: NSPasteboard) -> Bool {
    let types = Set(pb.types ?? [])
    let directImageTypes: [NSPasteboard.PasteboardType] = [
        .tiff, .png,
        NSPasteboard.PasteboardType("public.jpeg"),
        NSPasteboard.PasteboardType("public.image"),
        NSPasteboard.PasteboardType("public.heic"),
        NSPasteboard.PasteboardType("org.webmproject.webp"),
        NSPasteboard.PasteboardType("com.compuserve.gif"),
        NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
    ]
    if directImageTypes.contains(where: { types.contains($0) }) { return true }

    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
       urls.contains(where: { isImageURL($0) }) {
        return true
    }

    if let html = pb.string(forType: .html), firstImgSrc(in: html) != nil {
        return true
    }

    if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
       urls.contains(where: { !$0.isFileURL && isImageURL($0) }) {
        return true
    }

    return false
}

func dragPasteboardHasImage() -> Bool {
    pasteboardHasDroppableImage(NSPasteboard(name: .drag))
}
