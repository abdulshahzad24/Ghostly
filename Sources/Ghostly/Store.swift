import AppKit
import ImageIO
import SwiftUI

// MARK: Theme — "Architectural Paper & Signal Blue" tokens from product.md.

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

/// Night-studio look: near-black surfaces, iridescent ghost, retro bevelled controls. Dark only.
enum Theme {
    // Smoked glass: everything is a translucent layer over the blur behind the window.
    static let bg = Color.black.opacity(0.28)
    static let surface2 = Color.white.opacity(0.06)
    static let surface3 = Color.white.opacity(0.12)
    static let line = Color.white.opacity(0.10)
    static let lineStrong = Color.white.opacity(0.28)
    static let text = Color.white.opacity(0.95)
    static let subtext = Color.white.opacity(0.58)
    static let accent = Color(hex: 0xA9B8FF)      // lavender-blue: hovers, selection, drop target
    static let glow = Color(hex: 0x8E5BFF)        // purple aura around the ghost
    static let ink = Color(hex: 0x160F22)         // ghost eyes: deep purple-black
    static let bevel = Color.white.opacity(0.94)
    static let onBevel = Color(hex: 0x1A1A1A)
    /// Iridescent body: sky blue → ice → pink → lavender.
    static let iri: [Color] = [Color(hex: 0x62B4FF), Color(hex: 0xC8F4FF), Color(hex: 0xF3BDEF), Color(hex: 0xB29CFF)]
    static let iriGradient = LinearGradient(colors: iri, startPoint: .topLeading, endPoint: .bottomTrailing)
    static let serifItalic = Font.system(size: 22, weight: .regular, design: .serif).italic()
}

// MARK: Model

/// Where the main window is pointing.
enum Route: Hashable { case board(UUID), palette, history, cursor, shortcuts, settings, account }

struct BoardItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: String
    var x: Double
    var y: Double
    var width: Double
    var text: String? = nil // set for notes; their `file` is empty
}

struct Board: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var items: [BoardItem] = []
    var created = Date()
}

struct ChatTurn: Codable, Equatable { var q: String; var a: String }

/// One "Select & ask" conversation: the captured area and every question asked about it.
struct Chat: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var image: String
    var turns: [ChatTurn] = []
}

final class Store: ObservableObject {
    @Published var route: Route = .palette
    @Published var boards: [Board] { didSet { write(boards, to: "boards.json") } }
    @Published var boardID: UUID { didSet { UserDefaults.standard.set(boardID.uuidString, forKey: "boardID") } }
    @Published var chats: [Chat] { didSet { write(chats, to: "chats.json") } }
    @Published var swatches: [String] { didSet { UserDefaults.standard.set(swatches, forKey: "swatches") } }
    @Published var current = RGB(hex: "#2D7FFF")! { didSet { onColorChanged?(current) } }
    @Published var toast: String?
    var lastOwnPasteboardChange = -1
    var onActivity: ((String, RGB?) -> Void)?
    var onColorChanged: ((RGB) -> Void)?

    let dir: URL
    var imageDir: URL { dir.appendingPathComponent("images") }
    private var cache: [String: NSImage] = [:]

    /// The open board's items; edits flow back into `boards` (and get saved).
    var items: [BoardItem] {
        get { boards[boardIndex].items }
        set { boards[boardIndex].items = newValue }
    }
    var boardIndex: Int { boards.firstIndex { $0.id == boardID } ?? 0 }
    var currentBoard: Board { boards[boardIndex] }

    init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ghostly", isDirectory: true)
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("images"), withIntermediateDirectories: true)
        func load<T: Decodable>(_ name: String, as: T.Type) -> T? {
            (try? Data(contentsOf: dir.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        var boards = load("boards.json", as: [Board].self) ?? []
        if boards.isEmpty {
            // First run of multi-board Ghostly: carry the old single board over.
            boards = [Board(name: "My Moodboard", items: load("board.json", as: [BoardItem].self) ?? [])]
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) // captures are private
        self.boards = boards
        let saved = UserDefaults.standard.string(forKey: "boardID").flatMap(UUID.init)
        boardID = boards.contains { $0.id == saved } ? saved! : boards[0].id
        chats = load("chats.json", as: [Chat].self) ?? []
        swatches = UserDefaults.standard.stringArray(forKey: "swatches") ?? []
        write(boards, to: "boards.json")
    }

    private func write<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        do { try data.write(to: dir.appendingPathComponent(name), options: .atomic) } catch { flash("Couldn't save \(name)") }
    }

    // MARK: Boards

    func showMoodboard() { route = .board(boardID) }

    func openBoard(_ id: UUID) { boardID = id; route = .board(id) }

    func newBoard() {
        let b = Board(name: "Board \(boards.count + 1)")
        boards.append(b)
        openBoard(b.id)
    }

    func renameBoard(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let i = boards.firstIndex(where: { $0.id == id }) else { return }
        boards[i].name = n
    }

    func deleteBoard(_ id: UUID) {
        guard boards.count > 1, let i = boards.firstIndex(where: { $0.id == id }) else { flash("Keep at least one board"); return }
        boards[i].items.forEach { deleteFile($0.file) }
        boards.remove(at: i)
        if boardID == id { openBoard(boards[0].id) }
    }

    // MARK: Chats

    /// Saves a turn of a Select & ask conversation, creating the chat (and its image) on the first turn.
    func record(chat id: UUID, image: CGImage, q: String, a: String) {
        if let i = chats.firstIndex(where: { $0.id == id }) {
            chats[i].turns.append(ChatTurn(q: q, a: a))
            return
        }
        let name = "chat-" + UUID().uuidString + ".png"
        if let rep = downsampled(NSImage(cgImage: image, size: .zero), maxSide: 1200),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: imageDir.appendingPathComponent(name))
        }
        chats.insert(Chat(id: id, image: name, turns: [ChatTurn(q: q, a: a)]), at: 0)
    }

    /// Saves a turn of a text-only Spark conversation into Ask history.
    func recordText(chat id: UUID, q: String, a: String) {
        if let i = chats.firstIndex(where: { $0.id == id }) {
            chats[i].turns.append(ChatTurn(q: q, a: a))
            return
        }
        chats.insert(Chat(id: id, image: "", turns: [ChatTurn(q: q, a: a)]), at: 0)
    }

    func chatImage(_ c: Chat) -> NSImage? { c.image.isEmpty ? nil : image(file: c.image) }

    func deleteChat(_ id: UUID) {
        guard let c = chats.first(where: { $0.id == id }) else { return }
        deleteFile(c.image)
        chats.removeAll { $0.id == id }
    }

    func clearChats() { chats.map(\.id).forEach(deleteChat) }

    private func deleteFile(_ file: String) {
        guard !file.isEmpty else { return } // "" would resolve to the images folder and delete everything in it
        cache[file] = nil
        try? FileManager.default.removeItem(at: imageDir.appendingPathComponent(file))
    }

    func flash(_ message: String) {
        toast = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.toast == message { self?.toast = nil }
        }
    }

    // MARK: Moodboard

    func image(for item: BoardItem) -> NSImage? { image(file: item.file) }

    func image(file: String) -> NSImage? {
        guard !file.isEmpty else { return nil }
        if let img = cache[file] { return img }
        let img = NSImage(contentsOf: imageDir.appendingPathComponent(file))
        cache[file] = img
        return img
    }

    /// Downsamples to ≤1600px and stores a PNG copy so the board survives the source moving.
    func add(_ image: NSImage, at point: CGPoint) {
        // Materialize CGImage on the calling thread so AppKit representations (WebP/HEIC/PDF/pasteboard) never fail off-main.
        guard let cg = materializeCGImage(from: image) else {
            flash("Couldn't read image")
            return
        }
        addCGImage(cg, at: point)
    }

    func addCGImage(_ cg: CGImage, at point: CGPoint? = nil) {
        let target: CGPoint
        if let point {
            target = point
        } else {
            let idx = items.count
            let col = idx % 4, row = idx / 4
            target = CGPoint(x: 180 + Double(col) * 70, y: 160 + Double(row) * 70)
        }
        DispatchQueue.global(qos: .utility).async { [imageDir] in
            guard let rep = downsampled(cgImage: cg, maxSide: 1600),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            let name = UUID().uuidString + ".png"
            do { try png.write(to: imageDir.appendingPathComponent(name)) } catch { return }
            let width = min(260, Double(rep.pixelsWide))
            DispatchQueue.main.async {
                self.items.append(BoardItem(file: name, x: target.x - width / 2, y: target.y - width / 2, width: width))
                self.flash("Added to \(self.currentBoard.name)")
                self.onActivity?("+ \(self.currentBoard.name)", nil)
            }
        }
    }

    /// Staggers a quick-captured image onto the current board so multiple catches don't pile directly on top of each other.
    func addQuick(_ image: NSImage) {
        guard let cg = materializeCGImage(from: image) else {
            flash("Couldn't read image")
            return
        }
        addCGImage(cg, at: nil)
    }

    /// ⌘V: every image on the clipboard (files or pixels); plain text becomes a note.
    func paste(at point: CGPoint? = nil) {
        let pb = NSPasteboard.general
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        var images = urls.filter(isImageURL).compactMap { NSImage(contentsOf: $0) }
        if images.isEmpty, urls.isEmpty { images = (pb.readObjects(forClasses: [NSImage.self]) as? [NSImage]) ?? [] }
        if !images.isEmpty {
            for (i, img) in images.enumerated() {
                if let p = point { add(img, at: CGPoint(x: p.x + Double(i) * 24, y: p.y + Double(i) * 24)) } else { addQuick(img) }
            }
        } else if urls.isEmpty, let text = pb.string(forType: .string), !text.isEmpty {
            addNote(String(text.prefix(2000)), at: point ?? CGPoint(x: 260, y: 220))
        } else {
            flash("No image on clipboard")
        }
    }

    @discardableResult func addNote(_ text: String = "", at p: CGPoint) -> UUID {
        let item = BoardItem(file: "", x: p.x, y: p.y, width: 200, text: text)
        items.append(item)
        return item.id
    }

    func setNote(_ id: UUID, _ text: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].text != text else { return }
        items[i].text = text
    }

    func move(_ ids: Set<UUID>, by d: CGSize) {
        var moved = items.filter { ids.contains($0.id) }
        for i in moved.indices { moved[i].x += d.width; moved[i].y += d.height }
        items = items.filter { !ids.contains($0.id) } + moved // dragged items come to front
    }

    func resize(_ ids: Set<UUID>, by k: Double) {
        items = items.map { var it = $0; if ids.contains(it.id) { it.width = min(1200, max(60, it.width * k)) }; return it }
    }

    func remove(_ ids: Set<UUID>) {
        let gone = items.filter { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        gone.forEach { deleteFile($0.file) }
    }

    func clearBoard() { remove(Set(items.map(\.id))) }

    /// Copies get their own image file, so removing one never breaks the other.
    func duplicate(_ ids: Set<UUID>) -> Set<UUID> {
        let copies: [BoardItem] = items.filter { ids.contains($0.id) }.compactMap { item in
            var c = item
            c.id = UUID(); c.x += 24; c.y += 24
            if !item.file.isEmpty {
                c.file = UUID().uuidString + ".png"
                do { try FileManager.default.copyItem(at: imageDir.appendingPathComponent(item.file), to: imageDir.appendingPathComponent(c.file)) }
                catch { return nil }
            }
            return c
        }
        items.append(contentsOf: copies)
        return Set(copies.map(\.id))
    }

    /// Lays the selection (or the whole board) out in rows of four.
    func tidy(_ ids: Set<UUID>) {
        let chosen = ids.isEmpty ? Set(items.map(\.id)) : ids
        var x = 40.0, y = 40.0, row = 0.0, col = 0
        items = items.map { item in
            guard chosen.contains(item.id) else { return item }
            var it = item
            let size = image(for: item)?.size
            let height = size.map { it.width * $0.height / max(1, $0.width) } ?? 90
            if col == 4 { x = 40; y += row + 24; row = 0; col = 0 }
            it.x = x; it.y = y
            x += it.width + 24; row = max(row, height); col += 1
            return it
        }
    }

    func copyItems(_ ids: Set<UUID>) {
        let chosen = items.filter { ids.contains($0.id) }
        let objects: [NSPasteboardWriting] = chosen.compactMap { item in
            if let t = item.text { return t as NSString }
            return image(for: item)
        }
        guard !objects.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(objects)
        lastOwnPasteboardChange = NSPasteboard.general.changeCount
        flash("Copied \(plural(objects.count, "item"))")
    }

    func extractPalette(_ item: BoardItem) {
        if let img = image(for: item) { addPalette(from: img) }
    }

    func addPalette(from img: NSImage) {
        let colors = dominantColors(of: img)
        for c in colors.reversed() where !swatches.contains(c.hex) { swatches.insert(c.hex, at: 0) }
        if let first = colors.first { current = first }
        route = .palette
        flash("Extracted \(colors.count) colors")
        onActivity?("+\(colors.count) colors", colors.first)
    }

    // MARK: Palette

    func pickColor() {
        NSColorSampler().show { [weak self] color in
            guard let self, let color else { return }
            self.current = RGB(color)
            self.saveSwatch(self.current.hex)
            self.route = .palette
            self.onActivity?(self.current.hex, self.current)
        }
    }

    func saveClipboardColor(_ rgb: RGB) {
        current = rgb
        saveSwatch(rgb.hex)
        flash("Saved \(rgb.hex)")
        onActivity?("saved \(rgb.hex)", rgb)
    }

    func saveSwatch(_ hex: String) {
        if !swatches.contains(hex) { swatches.insert(hex, at: 0) }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        lastOwnPasteboardChange = NSPasteboard.general.changeCount
        flash("Copied \(text)")
    }
}

func materializeCGImage(from image: NSImage) -> CGImage? {
    var rect = NSRect(origin: .zero, size: image.size)
    if let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) { return cg }
    if let tiff = image.tiffRepresentation,
       let src = CGImageSourceCreateWithData(tiff as CFData, nil),
       let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
        return cg
    }
    let w = max(1, Int(image.size.width)), h = max(1, Int(image.size.height))
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
}

func downsampled(cgImage cg: CGImage, maxSide: CGFloat) -> NSBitmapImageRep? {
    let scale = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
    let w = max(1, Int(CGFloat(cg.width) * scale)), h = max(1, Int(CGFloat(cg.height) * scale))
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage().map { NSBitmapImageRep(cgImage: $0) }
}

func downsampled(_ image: NSImage, maxSide: CGFloat) -> NSBitmapImageRep? {
    guard let cg = materializeCGImage(from: image) else { return nil }
    return downsampled(cgImage: cg, maxSide: maxSide)
}
