import AppKit

/// Export / import of every moodboard: a folder with one subfolder per board plus a manifest that keeps the layout.
struct BoardArchive: Codable {
    var version = 1
    var boards: [Board]
}

/// A name from an imported manifest may only ever be a plain file name (no paths, no "..").
func isPlainFileName(_ s: String) -> Bool {
    !s.isEmpty && !s.hasPrefix(".") && !s.contains("/") && !s.contains("\\") && !s.contains("\0")
}

func folderName(_ s: String) -> String {
    let t = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return t.isEmpty ? "Board" : String(t.prefix(60))
}

extension Store {
    static let manifestName = "ghostly-boards.json"

    /// Writes into a new, never-existing subfolder of `parent`, so nothing is ever overwritten.
    @discardableResult func exportBoards(to parent: URL) throws -> URL {
        let fm = FileManager.default
        var root = parent.appendingPathComponent("Ghostly Moodboards")
        var n = 2
        while fm.fileExists(atPath: root.path) { root = parent.appendingPathComponent("Ghostly Moodboards \(n)"); n += 1 }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for (b, board) in boards.enumerated() {
            let dir = root.appendingPathComponent("\(b + 1) \(folderName(board.name))")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for item in board.items where !item.file.isEmpty {
                try fm.copyItem(at: imageDir.appendingPathComponent(item.file), to: dir.appendingPathComponent(item.file))
            }
        }
        try JSONEncoder().encode(BoardArchive(boards: boards)).write(to: root.appendingPathComponent(Self.manifestName))
        return root
    }

    /// Adds the archived boards as new boards; existing ones are left alone. Returns the number of boards added.
    @discardableResult func importArchive(at root: URL) throws -> Int {
        let fm = FileManager.default
        let manifest = root.appendingPathComponent(Self.manifestName)
        let archive = try JSONDecoder().decode(BoardArchive.self, from: Data(contentsOf: manifest))
        let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter(\.hasDirectoryPath)
        var added: [Board] = []
        for (b, board) in archive.boards.prefix(200).enumerated() {
            guard let dir = folders.first(where: { $0.lastPathComponent.hasPrefix("\(b + 1) ") }) else { continue }
            var copy = Board(name: String(board.name.prefix(60)))
            for var item in board.items.prefix(2000) {
                guard [item.x, item.y, item.width].allSatisfy(\.isFinite) else { continue }
                item.id = UUID()
                item.width = min(1200, max(60, item.width))
                if !item.file.isEmpty {
                    guard isPlainFileName(item.file) else { continue }
                    let src = dir.appendingPathComponent(item.file)
                    // regular files only: a symlink could pull any file on the Mac into the board
                    guard (try? src.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                          let img = NSImage(contentsOf: src), let cg = materializeCGImage(from: img),
                          let png = downsampled(cgImage: cg, maxSide: 1600)?.representation(using: .png, properties: [:]) else { continue }
                    item.file = UUID().uuidString + ".png" // re-encoded under our own name
                    try png.write(to: imageDir.appendingPathComponent(item.file))
                } else if item.text == nil { continue }
                copy.items.append(item)
            }
            added.append(copy)
        }
        boards.append(contentsOf: added)
        return added.count
    }

    func chooseExport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            NSWorkspace.shared.activateFileViewerSelecting([try exportBoards(to: url)])
            flash("Exported \(plural(boards.count, "board"))")
        } catch { flash("Export failed: \(error.localizedDescription)") }
    }

    /// Accepts an exported folder, or any pile of image files (added to the open board).
    func chooseImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        var images = 0
        for url in panel.urls {
            if url.hasDirectoryPath {
                if FileManager.default.fileExists(atPath: url.appendingPathComponent(Self.manifestName).path) {
                    do { flash("Imported \(plural(try importArchive(at: url), "board"))") }
                    catch { flash("Import failed: \(error.localizedDescription)") }
                } else {
                    let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                    for f in files where isImageURL(f) { if let i = NSImage(contentsOf: f) { addQuick(i); images += 1 } }
                }
            } else if let i = NSImage(contentsOf: url) { addQuick(i); images += 1 }
        }
        if images > 0 { flash("Importing \(plural(images, "image"))") }
    }
}
