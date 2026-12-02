import AppKit

/// ClipShelf inside Ghostly: clipboard history that grows out of the ghost beside the cursor.
/// Keeps its data in ~/Library/Application Support/ClipShelf, so history from the standalone app carries over.
public final class ClipShelfModule {
    private let store = ClipStore()
    private let controller: ShelfController
    private let screenshots = ScreenshotWatcher()

    public init() {
        controller = ShelfController(store: store)
        screenshots.onNew = { [weak store] in store?.addScreenshotFile($0) }
    }

    /// Where the shelf grows from and shrinks back to.
    public var ghostFrame: (() -> NSRect)? { didSet { controller.ghostFrame = ghostFrame } }
    public var onFloating: ((Bool) -> Void)? { didSet { controller.onFloating = onFloating } }
    public func toggle() { controller.toggle() }
    public func hold(_ on: Bool) { controller.hold(on) }

    public func clearUnpinned() { store.clearUnpinned() }
}

/// Self-check: the floating shelf stays on screen and flips above the ghost near the bottom.
public func clipShelfSelfCheck() {
    let vf = NSRect(x: 0, y: 0, width: 1000, height: 700), size = NSSize(width: 540, height: 194)
    for at in [NSPoint(x: 0, y: 0), NSPoint(x: 999, y: 699), NSPoint(x: 500, y: 400)] {
        precondition(vf.contains(floatingFrame(near: NSRect(origin: at, size: .zero), size: size, in: vf)))
    }
    precondition(floatingFrame(near: NSRect(x: 500, y: 50, width: 26, height: 26), size: size, in: vf).minY > 50)
}
