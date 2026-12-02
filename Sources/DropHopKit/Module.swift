import AppKit
import SwiftUI

/// DropHop inside Ghostly: shake while dragging a file to open the shelf.
@MainActor public final class DropHopModule {
    private let store = ShelfStore()
    private let monitor = ShakeMonitor()
    private let panel: ShelfPanel

    private var openSize = NSSize(width: 270, height: 360)
    private var closing = false
    /// Where the shelf grows from and shrinks back to.
    public var ghostFrame: (() -> NSRect)?
    public var onVisibility: ((Bool) -> Void)?

    public init() {
        let size = NSSize(width: 270, height: 360)
        panel = ShelfPanel(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.borderless, .resizable, .nonactivatingPanel, .fullSizeContentView],
                           backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ShelfView(store: store, onClose: { NotificationCenter.default.post(name: .dropHopClose, object: nil) }))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.minSize = panelMinSize
        panel.maxSize = panelMaxSize
        NotificationCenter.default.addObserver(forName: .dropHopClose, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isMovableByWindowBackground = true
        panel.appearance = NSAppearance(named: .darkAqua)

        monitor.onShake = { [weak self] in self?.show(near: NSEvent.mouseLocation) }
        monitor.onDragEnd = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let self, self.store.items.isEmpty else { return }
                self.close()
            }
        }
        monitor.start()
    }

    public func toggle() { panel.isVisible && !closing ? close() : open() }
    public func open() { show(near: NSEvent.mouseLocation) }
    public func clear() { store.clear(store.items) }

    private func show(near p: NSPoint) {
        guard !panel.isVisible || closing else { return }
        closing = false
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        var size = openSize
        size.width = min(size.width, vf.width - 20)
        size.height = min(size.height, vf.height - 20)
        var x = p.x + 40
        if x + size.width > vf.maxX - 10 { x = p.x - 40 - size.width }
        x = min(max(x, vf.minX + 10), vf.maxX - size.width - 10)
        let full = NSRect(x: x, y: min(max(p.y - size.height / 2, vf.minY + 10), vf.maxY - size.height - 10),
                          width: size.width, height: size.height)
        panel.alphaValue = 0
        panel.setFrame(ghostFrame?() ?? full, display: false)
        panel.orderFrontRegardless()
        onVisibility?(true)
        animate(to: full, alpha: 1)
    }

    private func close() {
        guard panel.isVisible, !closing else { return }
        closing = true
        openSize = panel.frame.size   // remember a size the user dragged
        onVisibility?(false)
        animate(to: ghostFrame?() ?? panel.frame, alpha: 0) { [weak self] in
            guard let self, self.closing else { return }
            self.closing = false
            self.panel.orderOut(nil)
        }
    }

    private func animate(to frame: NSRect, alpha: CGFloat, then: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.3
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { then?() } })
    }
}
