import SwiftUI
import Combine
import AppKit
import ImageIO
import QuickLookThumbnailing
import ServiceManagement

// MARK: - Model

enum ClipKind: String, Codable { case text, link, image, files }

struct ClipItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: ClipKind
    var text: String?
    var rtfFile: String?        // formatted-text copy, so pasting keeps bold/colors/etc.
    var imageFile: String?      // stored copy of an image or screenshot
    var filePaths: [String]?    // files/folders copied in Finder (referenced, not duplicated)
    var screenshot: Bool? = nil
    var date = Date()
    var pinned = false

    var isScreenshot: Bool { screenshot == true }

    // Stable number used to make each card's little bar-art unique
    var seed: Int {
        abs(id.uuidString.utf8.reduce(7) { ($0 &* 31) &+ Int($1) })
    }
}

// MARK: - Thumbnails (fast, cached, downsampled)

enum Thumbs {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 150          // keeps memory flat however long the history gets
        return c
    }()

    private static func key(_ url: URL, preview: Bool) -> NSString {
        ((preview ? "ql:" : "img:") + url.path) as NSString
    }

    static func cached(_ url: URL, preview: Bool = false) -> NSImage? {
        cache.object(forKey: key(url, preview: preview))
    }

    // Downsampled decode (called off the main thread). 640px keeps cards crisp on Retina.
    static func image(at url: URL, maxSize: CGFloat = 640) -> NSImage? {
        let k = key(url, preview: false)
        if let hit = cache.object(forKey: k) { return hit }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: k)
        return img
    }

    // Quick Look preview for PDFs, documents, videos, etc. (nil if the system can't make one)
    static func preview(at url: URL, pointSize: CGSize) async -> NSImage? {
        let k = key(url, preview: true)
        if let hit = cache.object(forKey: k) { return hit }
        let req = QLThumbnailGenerator.Request(fileAt: url, size: pointSize, scale: 2,
                                               representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) else { return nil }
        let img = NSImage(cgImage: rep.cgImage, size: pointSize)
        cache.setObject(img, forKey: k)
        return img
    }
}

// MARK: - Store (watches the clipboard + persists history)

final class ClipStore: ObservableObject {
    @Published var items: [ClipItem] = []
    @Published var lastCapture = Date.distantPast      // drives the wave "pulse"
    @Published var lastWasScreenshot = false

    private let dir: URL
    private let indexURL: URL
    private var lastChange = NSPasteboard.general.changeCount
    private var timer: Timer?
    private let maxItems = 100

    init() {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipShelf")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path) // clipboard history is private
        dir = base
        indexURL = base.appendingPathComponent("index.json")
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    var sorted: [ClipItem] {
        items.filter { $0.pinned } + items.filter { !$0.pinned }
    }

    func storedURL(_ file: String?) -> URL? {
        guard let f = file else { return nil }
        return dir.appendingPathComponent(f)
    }

    private func noteCapture(screenshot: Bool) {
        lastWasScreenshot = screenshot
        lastCapture = Date()
    }

    // MARK: Capture

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount

        // Skip things password managers mark as secret
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let secret = [concealed, .init("org.nspasteboard.TransientType"), .init("org.nspasteboard.AutoGeneratedType")]
        if pb.types?.contains(where: secret.contains) == true { return }

        // 1. Files / folders copied in Finder
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            addFiles(urls)
            return
        }
        // 2. Text (plain, rich, or a link)
        if let s = pb.string(forType: .string),
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addText(s, rtf: pb.data(forType: .rtf))
            return
        }
        // 3. Images (copied images, clipboard screenshots)
        if let imgs = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage], let img = imgs.first {
            addImage(img)
        }
    }

    private func isLink(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains(where: { $0.isWhitespace }),
              let u = URL(string: t),
              let scheme = u.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              u.host != nil else { return false }
        return true
    }

    private func addText(_ s: String, rtf: Data?) {
        var pinned = false
        if let i = items.firstIndex(where: { ($0.kind == .text || $0.kind == .link) && $0.text == s }) {
            pinned = items[i].pinned
            removeFiles(items[i])
            items.remove(at: i)
        }
        var rtfName: String? = nil
        if let rtf = rtf {
            let n = UUID().uuidString + ".rtf"
            try? rtf.write(to: dir.appendingPathComponent(n))
            rtfName = n
        }
        let kind: ClipKind = isLink(s) ? .link : .text
        withAnimation(.smooth(duration: 0.4)) {
            items.insert(ClipItem(kind: kind, text: s, rtfFile: rtfName, pinned: pinned), at: 0)
        }
        noteCapture(screenshot: false)
        trim()
        save()
    }

    private func addImage(_ img: NSImage) {
        guard let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let name = UUID().uuidString + ".png"
        try? png.write(to: dir.appendingPathComponent(name))
        withAnimation(.smooth(duration: 0.4)) {
            items.insert(ClipItem(kind: .image, imageFile: name), at: 0)
        }
        noteCapture(screenshot: false)
        trim()
        save()
    }

    private func addFiles(_ urls: [URL]) {
        let paths = urls.map { $0.path }
        var pinned = false
        if let i = items.firstIndex(where: { $0.kind == .files && $0.filePaths == paths }) {
            pinned = items[i].pinned
            items.remove(at: i)
        }
        withAnimation(.smooth(duration: 0.4)) {
            items.insert(ClipItem(kind: .files, filePaths: paths, pinned: pinned), at: 0)
        }
        noteCapture(screenshot: false)
        trim()
        save()
    }

    // Called by the screenshot watcher when a screenshot file is saved to disk
    func addScreenshotFile(_ url: URL) {
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        let name = UUID().uuidString + "." + ext
        let dest = dir.appendingPathComponent(name)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do { try FileManager.default.copyItem(at: url, to: dest) } catch { return }
            DispatchQueue.main.async {
                guard let self = self else { return }
                withAnimation(.smooth(duration: 0.4)) {
                    self.items.insert(ClipItem(kind: .image, imageFile: name, screenshot: true), at: 0)
                }
                self.noteCapture(screenshot: true)
                self.trim()
                self.save()
            }
        }
    }

    // MARK: Actions

    // Put an item back on the clipboard
    func copy(_ item: ClipItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
        case .text, .link:
            if let url = storedURL(item.rtfFile), let d = try? Data(contentsOf: url) {
                pb.setData(d, forType: .rtf)
            }
            pb.setString(item.text ?? "", forType: .string)
        case .image:
            if let url = storedURL(item.imageFile), let img = NSImage(contentsOf: url) {
                pb.writeObjects([img])
            }
        case .files:
            let urls = (item.filePaths ?? []).map { URL(fileURLWithPath: $0) as NSURL }
            pb.writeObjects(urls)
        }
        lastChange = pb.changeCount   // don't re-capture our own write
    }

    func togglePin(_ item: ClipItem) {
        guard let i = items.firstIndex(of: item) else { return }
        withAnimation(.smooth(duration: 0.35)) {
            items[i].pinned.toggle()
        }
        save()
    }

    func delete(_ item: ClipItem) {
        removeFiles(item)
        withAnimation(.smooth(duration: 0.35)) {
            items.removeAll { $0.id == item.id }
        }
        save()
    }

    func clearUnpinned() {
        items.filter { !$0.pinned }.forEach(removeFiles)
        withAnimation(.smooth(duration: 0.4)) {
            items.removeAll { !$0.pinned }
        }
        save()
    }

    // Only deletes ClipShelf's own stored copies, never your original files
    private func removeFiles(_ item: ClipItem) {
        for f in [item.imageFile, item.rtfFile] {
            if let url = storedURL(f) { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func trim() {
        let unpinned = items.filter { !$0.pinned }
        guard unpinned.count > maxItems else { return }
        let drop = Array(unpinned.suffix(unpinned.count - maxItems))
        drop.forEach(removeFiles)
        items.removeAll { x in drop.contains { $0.id == x.id } }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ClipItem].self, from: data) else { return }
        items = decoded
    }
}

// MARK: - Screenshot watcher (screenshots saved to Desktop / your chosen folder)

final class ScreenshotWatcher {
    var onNew: ((URL) -> Void)?
    private let query = NSMetadataQuery()
    private var seen = Set<String>()
    private var observers: [NSObjectProtocol] = []

    static func screenshotFolder() -> URL {
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
            return URL(fileURLWithPath: (loc as NSString).expandingTildeInPath)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    init() {
        query.predicate = NSPredicate(format: "kMDItemIsScreenCapture = 1")
        query.searchScopes = [Self.screenshotFolder().path]

        // Remember screenshots that already exist so we only react to new ones
        observers.append(NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.query.disableUpdates()
            for case let item as NSMetadataItem in self.query.results {
                if let p = item.value(forAttribute: NSMetadataItemPathKey) as? String { self.seen.insert(p) }
            }
            self.query.enableUpdates()
        })

        observers.append(NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidUpdate, object: query, queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let added = note.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem] else { return }
            for item in added {
                guard let p = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                      !self.seen.contains(p) else { continue }
                self.seen.insert(p)
                let url = URL(fileURLWithPath: p)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.onNew?(url)
                }
            }
        })

        query.start()
    }
}

// MARK: - Panel: glass shelf that grows out of the ghost

final class ShelfPanel: NSPanel {
    // Allow the window to sit over the menu bar / notch region
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
}

// Makes the very first click register even though the app isn't active
final class FirstMouseHost: NSHostingView<ShelfView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Centred under the ghost, flipped above it near the bottom edge, always on screen.
func floatingFrame(near g: NSRect, size: NSSize, in vf: NSRect) -> NSRect {
    let x = min(max(g.midX - size.width / 2, vf.minX + 8), vf.maxX - size.width - 8)
    var y = g.minY - 12 - size.height
    if y < vf.minY + 8 { y = g.maxY + 12 }
    return NSRect(x: x, y: min(y, vf.maxY - size.height - 8), width: size.width, height: size.height)
}

final class ShelfController {
    static let width: CGFloat = 540
    static let height: CGFloat = 194
    static let radius: CGFloat = 24

    private let panel: ShelfPanel
    private let state = ShelfState()
    private var visible = false
    private var outsideTicks = 0
    private var generation = 0
    private var timer: Timer?
    private let effect = NSVisualEffectView()
    private var held = false
    private var entered = false
    var ghostFrame: (() -> NSRect)?
    var onFloating: ((Bool) -> Void)?

    // Stretchable rounded mask so the system blur follows the shape while it morphs
    private static func maskImage(radius r: CGFloat) -> NSImage {
        let edge = r * 2 + 2
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        img.resizingMode = .stretch
        return img
    }

    init(store: ClipStore) {
        panel = ShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))

        // Layer 1: real behind-window blur = the "glass"
        effect.frame = container.bounds
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.maskImage = Self.maskImage(radius: Self.radius)
        effect.autoresizingMask = [.width, .height]
        container.addSubview(effect)

        // Layer 2: SwiftUI content, fixed size and pinned top-center,
        // so the window "reveals" it as it grows
        let host = FirstMouseHost(rootView: ShelfView(store: store, state: state))
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        container.addSubview(host)

        panel.contentView = container

        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func frame(centerX: CGFloat, top: CGFloat, w: CGFloat, h: CGFloat) -> NSRect {
        NSRect(x: centerX - w / 2, y: top - h, width: w, height: h)
    }

    private func tick() {
        let m = NSEvent.mouseLocation

        guard visible else { return }
        // Stays while held, or until the cursor has visited and left.
        if panel.frame.insetBy(dx: -12, dy: -12).contains(m) { entered = true; outsideTicks = 0 }
        else if entered && !held { outsideTicks += 1; if outsideTicks > 5 { hide() } }
    }

    func toggle() { visible ? hide() : showFromGhost() }

    func hold(_ on: Bool) {
        held = on
        if on { showFromGhost() }
        else if visible && !entered { hide() }
    }

    /// The ghost morphs into the shelf, right where it is.
    private func showFromGhost() {
        guard !visible, let from = ghostFrame?(),
              let screen = NSScreen.screens.first(where: { NSMouseInRect(NSPoint(x: from.midX, y: from.midY), $0.frame, false) }) ?? NSScreen.main
        else { return }
        let full = floatingFrame(near: from, size: NSSize(width: Self.width, height: Self.height), in: screen.visibleFrame)
        present(from: from, to: full)
    }

    private func present(from start: NSRect, to full: NSRect) {
        guard !visible else { return }
        visible = true
        outsideTicks = 0
        entered = false
        generation += 1

        panel.alphaValue = 0
        panel.setFrame(start, display: false)
        panel.orderFrontRegardless()
        state.isOpen = true
        onFloating?(true)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.34
            // long, soft ease-out: no overshoot, so the blur never jitters at the edges
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
            panel.animator().setFrame(full, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard visible else { return }
        visible = false
        generation += 1
        let g = generation
        state.isOpen = false
        onFloating?(false)

        let back = ghostFrame?() ?? panel.frame
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.26
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0.0, 0.55, 1.0)
            panel.animator().setFrame(back, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self = self, self.generation == g else { return }
            self.panel.orderOut(nil)
        })
    }
}

