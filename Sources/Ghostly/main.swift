import AppKit
import OSLog
import SwiftUI
import Carbon.HIToolbox
import ClipShelfKit
import DropHopKit
import ServiceManagement

// Global hotkeys (rebindable in Ghostly → Shortcuts): summon the bubble, and select & ask.

/// Borderless panels can't become key by default; the bubble needs keyboard input (1/2/3, esc).
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Click-to-grab trace (no screen contents): log show --last 5m --predicate 'subsystem == "app.ghostly.desktop"'
private let grabLog = Logger(subsystem: "app.ghostly.desktop", category: "grab")

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static weak var shared: AppDelegate?
    let store = Store()
    var clipShelf: ClipShelfModule?
    var dropHop: DropHopModule?
    let host = GhostHost()
    let pillModel = BuddyPillModel()
    var ghostPanel: NSPanel!
    var pillPanel: NSPanel!
    var bubblePanel: KeyPanel!
    var bubbleHostView: NSView!
    var mainWindow: NSWindow!
    var statusItem: NSStatusItem!
    var hotKeyRefs: [EventHotKeyRef?] = []
    let ask = Ask()
    var resultPanel: KeyPanel!
    var resultTop = NSPoint.zero
    var overlays: [KeyPanel] = []
    var grabPanels: [NSPanel] = []
    var snapPanel: NSPanel?
    var loginItem: NSMenuItem!
    var followTimer: Timer?
    var clipboardTimer: Timer?
    var pos = NSEvent.mouseLocation // ghost window center

    private var shakeDetector = ShakeDetector()
    private var clipHold = HoldDetector()
    private var morphed: Set<String> = [] // shelves the ghost has currently turned into
    private var lastPasteboardChange = NSPasteboard.general.changeCount
    private var lastDragChangeCount = NSPasteboard(name: .drag).changeCount
    private var dragActive = false
    private var dragReleaseDeadline: TimeInterval?
    private var pillDismissWork: DispatchWorkItem?
    private var catchExpireWork: DispatchWorkItem?
    private var peekStartTime: TimeInterval?
    private var peekActive = false
    private var lastPeekSampleTime: TimeInterval = 0
    private var lastPeekColor: RGB?
    private var peekSampling = false
    private var grabInProgress = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildGhost()
        buildPill()
        buildBubble()
        buildResult()
        buildMain()
        buildMainMenu()
        buildStatusItem()
        wireReactivity()
        installHotKeyHandler()
        registerHotKeys()
        Prefs.shared.onHotkeysChanged = { [weak self] in self?.registerHotKeys() }
        Self.shared = self
        grabLog.notice("launched, screen access \(CGPreflightScreenCaptureAccess(), privacy: .public)")
        startShelves()
        if Prefs.shared.ghostOn { showGhost() }
    }

    /// Skips a shelf whose standalone app is already running, so nothing is recorded twice.
    private func startShelves() {
        let d = UserDefaults.standard
        func running(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
        if d.object(forKey: "clipShelfOn") as? Bool ?? true, !running("com.shahzad.clipshelf") { clipShelf = ClipShelfModule() }
        if d.object(forKey: "dropHopOn") as? Bool ?? true, !running("com.local.drophop") { dropHop = DropHopModule() }
        let origin: () -> NSRect = { [weak self] in
            let c = self.flatMap { $0.host.visible ? $0.pos : nil } ?? NSEvent.mouseLocation
            return NSRect(x: c.x - 13, y: c.y - 13, width: 26, height: 26)
        }
        clipShelf?.ghostFrame = origin
        dropHop?.ghostFrame = origin
        clipShelf?.onFloating = { [weak self] on in self?.morph("clip", on) }
        dropHop?.onVisibility = { [weak self] on in self?.morph("drop", on) }
    }

    private func morph(_ name: String, _ on: Bool) {
        if on { morphed.insert(name) } else { morphed.remove(name) }
        guard host.visible else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; ghostPanel.animator().alphaValue = morphed.isEmpty ? 1 : 0 }
    }

    private func wireReactivity() {
        ask.store = store
        ask.onNeedLogin = { [weak self] in self?.store.route = .account; self?.showMain() }
        host.paletteColor = store.current.color
        host.context = AppContext.from(NSWorkspace.shared.frontmostApplication)

        ask.onThinkingChanged = { [weak self] thinking in
            self?.host.thinking = thinking
        }
        store.onColorChanged = { [weak self] rgb in
            self?.host.paletteColor = rgb.color
        }
        store.onActivity = { [weak self] msg, rgb in
            guard let self else { return }
            self.host.triggerPulse(color: rgb?.color ?? Theme.accent)
            if self.host.visible && !self.host.bubbleOpen {
                self.showPillFlash(msg, color: rgb)
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                let ctx = AppContext.from(app)
                if ctx != .empty { self.host.context = ctx }
            }
        }

        let clipTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollClipboard() }
        }
        RunLoop.main.add(clipTimer, forMode: .common)
        clipboardTimer = clipTimer
    }

    // MARK: Ghost — a tiny click-through window that rides beside the cursor on every Space.

    func buildGhost() {
        ghostPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 84, height: 84),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ghostPanel.isOpaque = false
        ghostPanel.backgroundColor = .clear
        ghostPanel.hasShadow = false
        ghostPanel.ignoresMouseEvents = true
        ghostPanel.level = .statusBar
        ghostPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ghostPanel.hidesOnDeactivate = false
        host.window = ghostPanel

        let dropContainer = GhostDropView(frame: NSRect(x: 0, y: 0, width: 84, height: 84))
        dropContainer.onHoverChange = { [weak self] hovering in
            self?.host.dragHover = hovering
        }
        dropContainer.onDropImage = { [weak self] img in
            guard let self else { return }
            self.endDragTarget()
            self.store.addQuick(img)
        }
        dropContainer.onDropEnded = { [weak self] in
            self?.endDragTarget()
        }
        let hosting = NSHostingView(rootView: GhostView(host: host))
        hosting.frame = dropContainer.bounds
        hosting.autoresizingMask = [.width, .height]
        dropContainer.addSubview(hosting)
        ghostPanel.contentView = dropContainer

        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(timer, forMode: .common) // keep following while menus are open
        followTimer = timer
    }

    // MARK: Floating micro-pill (retro-bevel tag beside the ghost for catches, flashes & live peek)

    func buildPill() {
        pillPanel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        pillPanel.isOpaque = false
        pillPanel.backgroundColor = .clear
        pillPanel.hasShadow = true
        pillPanel.level = .statusBar
        pillPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        pillPanel.hidesOnDeactivate = false
        pillPanel.ignoresMouseEvents = true
        let vc = NSHostingController(rootView: BuddyPillView(
            model: pillModel,
            onAction: { [weak self] in self?.acceptPendingCatch() },
            onDismiss: { [weak self] in self?.dismissPill(clearCatch: true) }
        ))
        vc.sizingOptions = .preferredContentSize
        pillPanel.contentViewController = vc
    }

    private func positionPill() {
        guard pillPanel.isVisible else { return }
        let g = ghostPanel.frame
        let s = pillPanel.frame.size
        guard s.width > 0, s.height > 0 else { return }
        let vf = ghostPanel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let x = min(max(g.midX - s.width / 2, vf.minX + 6), vf.maxX - s.width - 6)
        var y = g.minY - s.height - 2
        if y < vf.minY + 6 { y = g.maxY + 2 }
        pillPanel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func showPill(_ content: BuddyPillContent, interactive: Bool, autoDismiss: TimeInterval?) {
        pillDismissWork?.cancel()
        pillModel.content = content
        pillPanel.ignoresMouseEvents = !interactive
        if let vc = pillPanel.contentViewController {
            pillPanel.setContentSize(vc.view.fittingSize)
        }
        if !pillPanel.isVisible {
            pillPanel.orderFrontRegardless()
        }
        positionPill()
        if let delay = autoDismiss {
            let work = DispatchWorkItem { [weak self] in
                self?.dismissPill(clearCatch: false)
            }
            pillDismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func showPillFlash(_ text: String, color: RGB?) {
        guard !peekActive else { return }
        showPill(.flash(text, color), interactive: false, autoDismiss: 1.8)
    }

    private func dismissPill(clearCatch: Bool) {
        pillDismissWork?.cancel()
        pillModel.content = .none
        pillPanel.ignoresMouseEvents = true
        pillPanel.orderOut(nil)
        if clearCatch {
            catchExpireWork?.cancel()
            host.pendingCatch = nil
        }
    }

    // MARK: Clipboard Catcher

    private func pollClipboard() {
        let pb = NSPasteboard.general
        let cc = pb.changeCount
        guard cc != lastPasteboardChange else { return }
        lastPasteboardChange = cc
        guard cc != store.lastOwnPasteboardChange else { return }
        guard Prefs.shared.reactToClipboard, host.visible else { return }

        // 1. Copied image or image file URL
        if let img = copiedImage(from: pb) {
            if Prefs.shared.style.autoCatchImages {
                store.addQuick(img)
                return
            }
            presentCatch(.image(img))
            return
        }

        // 2. Copied CSS / HEX / RGB color
        if let str = pb.string(forType: .string) {
            if let rgb = RGB.parseColor(from: str) {
                presentCatch(.color(rgb, raw: str))
                return
            }
            // 3. In Spark mode, catch short-to-medium copied text for instant UX copy help
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if Prefs.shared.style == .spark,
               trimmed.count >= 12, trimmed.count <= 900,
               !trimmed.lowercased().hasPrefix("http://"), !trimmed.lowercased().hasPrefix("https://") {
                presentCatch(.text(trimmed))
            }
        }
    }

    private func copiedImage(from pb: NSPasteboard) -> NSImage? {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for u in urls where isImageURL(u) {
                if let img = NSImage(contentsOf: u) { return img }
            }
        }
        let types = pb.types ?? []
        if types.contains(.png) || types.contains(.tiff), let img = NSImage(pasteboard: pb) {
            return img
        }
        return nil
    }

    private func presentCatch(_ item: ClipboardCatch) {
        host.pendingCatch = item
        host.triggerPulse(color: item.color?.color ?? Prefs.shared.style.auraColor, hold: 3.5)
        if !host.bubbleOpen && !peekActive {
            showPill(.catchItem(item, boardName: store.currentBoard.name), interactive: true, autoDismiss: 7.0)
        }
        catchExpireWork?.cancel()
        let expire = DispatchWorkItem { [weak self] in self?.host.pendingCatch = nil }
        catchExpireWork = expire
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: expire)
    }

    private func acceptPendingCatch() {
        guard let item = host.pendingCatch else { dismissPill(clearCatch: true); return }
        dismissPill(clearCatch: true)
        closeBubble()
        switch item {
        case .image(let img):
            store.addQuick(img)
        case .color(let rgb, _):
            store.saveClipboardColor(rgb)
        case .text(let snippet):
            ask.startText(snippet, context: host.context)
            showResult(near: ghostPanel.frame)
        }
    }

    // MARK: Drag-to-Feed helper

    private func endDragTarget() {
        dragReleaseDeadline = nil
        guard dragActive || host.dragTarget else { return }
        dragActive = false
        host.dragTarget = false
        host.dragHover = false
        ghostPanel.ignoresMouseEvents = true
    }

    // MARK: Hold + Click Image Grab (directly saves any clicked/dragged image to the active moodboard)

    private func showGrabOverlays() {
        guard grabPanels.isEmpty else { return }
        grabLog.notice("overlay shown, screen access \(CGPreflightScreenCaptureAccess(), privacy: .public)")
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .popUpMenu // below ghostPanel/pillPanel (.statusBar), above normal apps
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            let view = GrabOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onClick = { [weak self] pt in self?.performGrabClick(at: pt, on: screen) }
            view.onDragRect = { [weak self] rect in self?.performGrabRect(rect, on: screen) }
            view.onCancel = { [weak self] in self?.hideGrabOverlays() }
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            grabPanels.append(panel)
        }
    }

    private func hideGrabOverlays() {
        guard !grabPanels.isEmpty else { return }
        grabPanels.forEach { $0.orderOut(nil) }
        grabPanels.removeAll()
    }

    private func performGrabClick(at screenPoint: NSPoint, on screen: NSScreen) {
        grabLog.notice("click received, screen access \(CGPreflightScreenCaptureAccess(), privacy: .public)")
        hideGrabOverlays()
        dismissPill(clearCatch: false)
        peekActive = false
        peekStartTime = nil
        host.auraOverride = nil

        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            showPillFlash("allow Screen Recording", color: nil)
            return
        }
        guard !grabInProgress else { return }
        grabInProgress = true
        host.triggerPulse(color: Theme.accent, hold: 1.4)

        Task { @MainActor [weak self] in
            defer { self?.grabInProgress = false }
            do {
                let res = try await grabImageAtClick(screenPoint, on: screen)
                self?.flashSnapFrame(res.screenRect)
                self?.store.addCGImage(res.image)
                grabLog.notice("saved \(res.image.width, privacy: .public)x\(res.image.height, privacy: .public)")
            } catch {
                grabLog.error("capture failed: \(String(describing: error), privacy: .public)")
                self?.showPillFlash("capture failed", color: nil)
            }
        }
    }

    private func performGrabRect(_ rect: NSRect, on screen: NSScreen) {
        grabLog.notice("click received, screen access \(CGPreflightScreenCaptureAccess(), privacy: .public)")
        hideGrabOverlays()
        dismissPill(clearCatch: false)
        peekActive = false
        peekStartTime = nil
        host.auraOverride = nil

        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            showPillFlash("allow Screen Recording", color: nil)
            return
        }
        guard !grabInProgress else { return }
        grabInProgress = true
        host.triggerPulse(color: Theme.accent, hold: 1.4)

        Task { @MainActor [weak self] in
            defer { self?.grabInProgress = false }
            do {
                let cg = try await captureScreen(rect, on: screen)
                self?.flashSnapFrame(rect)
                self?.store.addCGImage(cg)
            } catch {
                self?.showPillFlash("capture failed", color: nil)
            }
        }
    }

    private func flashSnapFrame(_ rect: NSRect) {
        snapPanel?.orderOut(nil)
        let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = SnapFlashView(frame: NSRect(origin: .zero, size: rect.size))
        p.setFrame(rect, display: true)
        p.alphaValue = 1
        p.orderFrontRegardless()
        snapPanel = p
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak p] in
            MainActor.assumeIsolated {
                p?.orderOut(nil)
                if self?.snapPanel === p { self?.snapPanel = nil }
            }
        })
    }

    /// Eases the ghost toward a spot just below-right of the cursor, flipping sides near screen edges.
    func follow() {
        let now = Date().timeIntervalSinceReferenceDate
        let m = NSEvent.mouseLocation
        let down = (NSEvent.pressedMouseButtons & 1) != 0

        // Shake → DropHop, hold ⌥⌘ → ClipShelf. Both work even while the ghost is switched off.
        let chord = NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command, .option]
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        if let on = clipHold.feed(down: chord && !down, sinceKey: sinceKey, time: now) { clipShelf?.hold(on) }
        if Prefs.shared.shakeToSummon && overlays.isEmpty && grabPanels.isEmpty && !down {
            if shakeDetector.feed(x: m.x, time: now) { dropHop?.open() }
        } else {
            shakeDetector.reset()
        }

        guard host.visible else { host.velocity = .zero; return }
        let screen = NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main
        let f = screen?.frame ?? .zero
        let dragging = (NSEvent.pressedMouseButtons & 1) != 0

        // 1. Hold modifier → Live Peek + Click-to-Grab any image directly to moodboard
        handleLivePeekAndGrab(mouse: m, screen: screen, now: now, dragging: dragging)

        // 2. Drag-to-Feed: detect active image drag and park buddy as a drop pocket.
        // Keep `ignoresMouseEvents = false` briefly after mouse-up so WindowServer finishes delivering `performDragOperation`.
        if Prefs.shared.dropToFeed && dragging && !host.bubbleOpen && !resultPanel.isVisible && grabPanels.isEmpty {
            dragReleaseDeadline = nil
            let overOwnMain = NSApp.isActive && mainWindow.isVisible && NSMouseInRect(m, mainWindow.frame, false)
            if !dragActive && !overOwnMain {
                let dragCC = NSPasteboard(name: .drag).changeCount
                if dragCC != lastDragChangeCount {
                    lastDragChangeCount = dragCC
                    if dragPasteboardHasImage() {
                        dragActive = true
                        host.dragTarget = true
                        ghostPanel.ignoresMouseEvents = false
                        // Park within easy reach of the cursor so you can drop straight onto it.
                        let parkDx: CGFloat = m.x + 120 > f.maxX ? -82 : 82
                        let parkDy: CGFloat = m.y - 120 < f.minY ? 72 : -72
                        pos = NSPoint(
                            x: min(max(m.x + parkDx, f.minX + 48), f.maxX - 48),
                            y: min(max(m.y + parkDy, f.minY + 48), f.maxY - 48)
                        )
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0.18
                            ghostPanel.animator().setFrameOrigin(NSPoint(x: pos.x - 42, y: pos.y - 42))
                        }
                        showPillFlash("drop → \(store.currentBoard.name)", color: nil)
                    }
                }
            }
        } else if dragActive {
            if dragReleaseDeadline == nil {
                dragReleaseDeadline = now + 0.45
            } else if let deadline = dragReleaseDeadline, now >= deadline {
                endDragTarget()
            }
        }

        if host.dragTarget {
            host.velocity = .zero
            positionPill()
            return
        }

        guard !host.bubbleOpen else { host.velocity = .zero; positionPill(); return }

        // 4. Smart typing dodge (step aside and dim slightly over text cursors)
        let isIBeam = Prefs.shared.dodgeWhileTyping && !peekActive && NSCursor.currentSystem == NSCursor.iBeam
        if host.dodging != isIBeam { host.dodging = isIBeam }

        let edgePad: CGFloat = isIBeam ? 86 : 70
        let stepX: CGFloat = isIBeam ? 46 : 30
        let dx: CGFloat = m.x + edgePad > f.maxX ? -stepX : stepX
        let dy: CGFloat = m.y - 70 < f.minY ? 30 : -30
        let k: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0.18
        let next = NSPoint(x: pos.x + (m.x + dx - pos.x) * k, y: pos.y + (m.y + dy - pos.y) * k)
        host.velocity = CGVector(dx: next.x - pos.x, dy: next.y - pos.y)
        if abs(host.velocity.dx) + abs(host.velocity.dy) > 0.05 {
            pos = next
            ghostPanel.setFrameOrigin(NSPoint(x: pos.x - 42, y: pos.y - 42))
        }
        positionPill()
    }

    private func handleLivePeekAndGrab(mouse m: NSPoint, screen: NSScreen?, now: TimeInterval, dragging: Bool) {
        let wantPeek = Prefs.shared.peekOnHold
        let wantGrab = Prefs.shared.grabOnHoldClick
        guard wantPeek || wantGrab else {
            hideGrabOverlays()
            return
        }
        let mods = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let targetMods = Prefs.shared.grabModifier.flags
        let holding = mods == targetMods && !host.bubbleOpen && !resultPanel.isVisible && overlays.isEmpty && !dragActive

        if !holding {
            // If user started dragging inside grab overlay, let mouseUp finish before closing.
            if !(dragging && !grabPanels.isEmpty) {
                peekStartTime = nil
                hideGrabOverlays()
                if peekActive {
                    peekActive = false
                    lastPeekColor = nil
                    host.auraOverride = nil
                    dismissPill(clearCatch: false)
                }
            }
            return
        }

        if peekStartTime == nil { peekStartTime = now }
        guard let start = peekStartTime, now - start >= 0.22 else { return }
        peekActive = true

        if wantGrab && grabPanels.isEmpty && !grabInProgress {
            showGrabOverlays()
        }

        showPill(.peek(x: Int(m.x.rounded()), y: Int(m.y.rounded()), color: lastPeekColor, canGrab: wantGrab), interactive: false, autoDismiss: nil)

        if wantPeek, let screen, CGPreflightScreenCaptureAccess(), !peekSampling, now - lastPeekSampleTime >= 0.16 {
            lastPeekSampleTime = now
            peekSampling = true
            Task { @MainActor [weak self] in
                let rgb = await samplePixel(at: m, on: screen)
                guard let self else { return }
                self.peekSampling = false
                guard self.peekActive else { return }
                self.lastPeekColor = rgb
                self.host.auraOverride = rgb?.color
                let cur = NSEvent.mouseLocation
                self.showPill(.peek(x: Int(cur.x.rounded()), y: Int(cur.y.rounded()), color: rgb, canGrab: wantGrab), interactive: false, autoDismiss: nil)
            }
        }
    }

    func showGhost() {
        host.visible = true
        pos = NSEvent.mouseLocation
        ghostPanel.setFrameOrigin(NSPoint(x: pos.x - 42, y: pos.y - 42))
        ghostPanel.alphaValue = 0
        ghostPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; ghostPanel.animator().alphaValue = morphed.isEmpty ? 1 : 0 }
    }

    @objc func hideGhost() {
        closeBubble()
        dismissPill(clearCatch: false)
        hideGrabOverlays()
        endDragTarget()
        host.visible = false
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; ghostPanel.animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if self?.host.visible == false { self?.ghostPanel.orderOut(nil) }
            }
        })
    }

    @objc func toggleGhost() {
        Prefs.shared.ghostOn = !host.visible
        host.visible ? hideGhost() : showGhost()
    }

    // MARK: Command bubble — opens beside the ghost; esc or clicking away closes it.

    func buildBubble() {
        bubblePanel = KeyPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        bubblePanel.isOpaque = false
        bubblePanel.backgroundColor = .clear
        bubblePanel.hasShadow = true
        bubblePanel.appearance = NSAppearance(named: .darkAqua)
        bubblePanel.level = .statusBar
        bubblePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bubblePanel.hidesOnDeactivate = false
        let view = NSHostingView(rootView: BubbleView(
            open: { [weak self] route in
                self?.closeBubble()
                if let route { self?.store.route = route }
                self?.showMain()
            },
            pick: { [weak self] in self?.closeBubble(); self?.store.pickColor() },
            select: { [weak self] in self?.closeBubble(); self?.startSelect() },
            measure: { [weak self] in self?.closeBubble(); self?.startMeasure() },
            acceptCatch: { [weak self] in self?.acceptPendingCatch() },
            hide: { [weak self] in self?.toggleGhost() },
            close: { [weak self] in self?.closeBubble() }
        ).environmentObject(store).environmentObject(host))
        bubbleHostView = view
        bubblePanel.contentView = view
        bubblePanel.setContentSize(view.fittingSize)
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: bubblePanel,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeBubble() }
        }
    }

    @objc func toggleBubble() {
        if bubblePanel.isVisible { closeBubble(); return }
        if !host.visible { showGhost() }
        hideGrabOverlays()
        dismissPill(clearCatch: false)
        host.bubbleOpen = true
        bubblePanel.setContentSize(bubbleHostView.fittingSize)
        let g = ghostPanel.frame, s = bubblePanel.frame.size
        let vf = ghostPanel.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
        var x = g.maxX - 6
        if x + s.width > vf.maxX { x = g.minX - s.width + 6 }
        let y = min(max(g.maxY - s.height - 8, vf.minY), vf.maxY - s.height)
        bubblePanel.setFrameOrigin(NSPoint(x: x, y: y))
        NSApp.activate(ignoringOtherApps: true)
        bubblePanel.makeKeyAndOrderFront(nil)
    }

    func closeBubble() {
        guard bubblePanel.isVisible else { return }
        bubblePanel.orderOut(nil)
        host.bubbleOpen = resultPanel.isVisible // ghost stays parked while an answer is open
        if !Prefs.shared.ghostOn && !resultPanel.isVisible { hideGhost() }
    }

    // MARK: Ghostly Select & Quick Measure

    func buildResult() {
        resultPanel = KeyPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        resultPanel.isOpaque = false
        resultPanel.backgroundColor = .clear
        resultPanel.hasShadow = true
        resultPanel.level = .statusBar
        resultPanel.appearance = NSAppearance(named: .darkAqua)
        resultPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        resultPanel.hidesOnDeactivate = false
        resultPanel.isMovableByWindowBackground = true
        // Remember where the user dragged it, so a growing answer doesn't snap it back.
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: resultPanel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons & 1 != 0 else { return }
                self.resultTop = NSPoint(x: self.resultPanel.frame.minX, y: self.resultPanel.frame.maxY)
            }
        }
        let vc = NSHostingController(rootView: ResultView(ask: ask, close: { [weak self] in self?.closeResult() }).environmentObject(store))
        vc.sizingOptions = .preferredContentSize
        resultPanel.contentViewController = vc
        // The panel grows as answers stream in; keep its top edge pinned so it grows downward.
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: resultPanel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.resultPanel.isVisible else { return }
                let vf = self.resultPanel.screen?.visibleFrame ?? .zero
                let top = max(self.resultTop.y, vf.minY + self.resultPanel.frame.height)
                self.resultPanel.setFrameTopLeftPoint(NSPoint(x: self.resultTop.x, y: top))
            }
        }
    }

    @objc func startSelect() {
        closeBubble()
        hideGrabOverlays()
        dismissPill(clearCatch: false)
        guard overlays.isEmpty else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            ask.fail("Ghostly needs Screen Recording permission to see what you select. Allow Ghostly under Privacy & Security → Screen & System Audio Recording, then quit and reopen Ghostly.")
            showResult(near: ghostPanel.frame)
            return
        }
        let ctx = host.context
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            let view = SelectView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onDone = { [weak self] rect in self?.finishSelect(rect, on: screen, context: ctx) }
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            overlays.append(panel)
            panel.orderFrontRegardless()
            if NSMouseInRect(mouse, screen.frame, false) { panel.makeKey(); panel.makeFirstResponder(view) }
        }
        NSApp.activate(ignoringOtherApps: true)
        overlays.first { NSMouseInRect(mouse, $0.frame, false) }?.makeKeyAndOrderFront(nil)
    }

    func finishSelect(_ rect: NSRect?, on screen: NSScreen, context: AppContext) {
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        guard let rect else { return }
        Task { @MainActor in
            do {
                ask.start(try await captureScreen(rect, on: screen), context: context)
            } catch {
                ask.fail("I couldn't capture that area: \(error.localizedDescription). Check that Ghostly is allowed under Privacy & Security → Screen & System Audio Recording.")
            }
            showResult(near: rect)
        }
    }

    @objc func startMeasure() {
        closeBubble()
        hideGrabOverlays()
        dismissPill(clearCatch: false)
        guard overlays.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            let view = MeasureView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onDone = { [weak self] rect in self?.finishMeasure(rect) }
            panel.contentView = view
            panel.setFrame(screen.frame, display: true)
            overlays.append(panel)
            panel.orderFrontRegardless()
            if NSMouseInRect(mouse, screen.frame, false) { panel.makeKey(); panel.makeFirstResponder(view) }
        }
        NSApp.activate(ignoringOtherApps: true)
        overlays.first { NSMouseInRect(mouse, $0.frame, false) }?.makeKeyAndOrderFront(nil)
    }

    private func finishMeasure(_ rect: NSRect?) {
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        guard let rect else { return }
        let dims = "\(Int(rect.width)) × \(Int(rect.height)) px"
        store.copy(dims)
        host.triggerPulse(color: Theme.iri[0])
        showPillFlash("copied \(dims)", color: nil)
    }

    /// Parks the ghost at the selection's top-right corner and opens the answer panel beside it.
    func showResult(near rect: NSRect) {
        if !host.visible { showGhost() }
        host.bubbleOpen = true
        pos = NSPoint(x: rect.maxX + 4, y: rect.maxY - 4)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ghostPanel.animator().setFrameOrigin(NSPoint(x: pos.x - 42, y: pos.y - 42))
        }
        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main!
        let vf = screen.visibleFrame, w: CGFloat = 360
        var x = rect.maxX + 36
        if x + w > vf.maxX { x = rect.minX - w - 12 }
        x = min(max(x, vf.minX + 8), vf.maxX - w - 8)
        resultTop = NSPoint(x: x, y: min(rect.maxY, vf.maxY - 8))
        resultPanel.setFrameTopLeftPoint(resultTop)
        NSApp.activate(ignoringOtherApps: true)
        resultPanel.makeKeyAndOrderFront(nil)
    }

    func continueChat(_ c: Chat) {
        ask.resume(c)
        showResult(near: NSRect(origin: NSEvent.mouseLocation, size: .zero))
    }

    func closeResult() {
        resultPanel.orderOut(nil)
        if !Prefs.shared.ghostOn { hideGhost() }
        host.bubbleOpen = bubblePanel.isVisible
    }

    // MARK: Main app window — boards, palette, history, cursor, shortcuts, settings, account.

    func buildMain() {
        mainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        mainWindow.title = "Ghostly"
        mainWindow.titleVisibility = .hidden
        mainWindow.titlebarAppearsTransparent = true
        mainWindow.appearance = NSAppearance(named: .darkAqua)
        mainWindow.isOpaque = false
        mainWindow.backgroundColor = .clear
        mainWindow.isReleasedWhenClosed = false
        mainWindow.minSize = NSSize(width: 780, height: 520)
        mainWindow.delegate = self
        mainWindow.contentView = NSHostingView(rootView: MainView().environmentObject(store).environmentObject(host))
        mainWindow.center()
        mainWindow.setFrameAutosaveName("GhostlyMain")
    }

    /// Ghostly shows in the Dock only while its window is open; otherwise it lives in the menu bar.
    @objc func showMain() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(nil)
    }

    @objc func showSettings() { store.route = .settings; showMain() }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) == mainWindow { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMain(); return false
    }

    /// Standard menus so ⌘Q/⌘W/⌘, and copy-paste in text fields work while the window is up.
    func buildMainMenu() {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title); items.forEach(m.addItem); item.submenu = m; main.addItem(item)
        }
        func item(_ t: String, _ a: Selector?, _ k: String, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.target = target; return i
        }
        submenu("Ghostly", [
            item("About Ghostly", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Settings…", #selector(showSettings), ",", target: self),
            .separator(),
            item("Hide Ghostly", #selector(NSApplication.hide(_:)), "h"),
            item("Quit Ghostly", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z"), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = main
    }

    // MARK: Menu bar

    func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let r = ImageRenderer(content: MenuBarGhost())
        r.scale = 2
        if let img = r.nsImage { img.isTemplate = true; statusItem.button?.image = img }

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Summon Ghostly", action: #selector(toggleBubble), keyEquivalent: "")
        menu.addItem(withTitle: "Select Area & Ask", action: #selector(startSelect), keyEquivalent: "")
        menu.addItem(withTitle: "Turn Ghost On / Off", action: #selector(toggleGhost), keyEquivalent: "")
        menu.addItem(withTitle: "Open Ghostly…", action: #selector(showMain), keyEquivalent: "")
        menu.addItem(withTitle: "Pick Color from Screen", action: #selector(pickColor), keyEquivalent: "")
        menu.addItem(withTitle: "Measure Spacing", action: #selector(startMeasure), keyEquivalent: "")
        menu.addItem(withTitle: "Save Clipboard to Moodboard", action: #selector(clipboardToBoard), keyEquivalent: "")
        menu.addItem(withTitle: "ClipShelf", action: #selector(showClipShelf), keyEquivalent: "")
        menu.addItem(withTitle: "DropHop Shelf", action: #selector(showDropHop), keyEquivalent: "")
        menu.addItem(.separator())
        loginItem = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Ghostly", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        statusItem.menu = menu
    }

    @objc func pickColor() { store.pickColor() }
    @objc func clipboardToBoard() {
        store.paste()
        if !host.visible { NSSound(named: "Pop")?.play() } // no ghost to confirm it
    }
    @objc func showClipShelf() { clipShelf?.toggle() }
    @objc func showDropHop() { dropHop?.toggle() }

    @objc func toggleLogin() {
        // Only works when run from the .app bundle (build.sh), not `swift run`.
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert(); a.messageText = "Couldn't change Launch at Login"
            a.informativeText = error.localizedDescription; a.runModal()
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    // MARK: Hotkey (Carbon RegisterEventHotKey needs no Accessibility permission)

    func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            MainActor.assumeIsolated {
                let actions = [me.toggleBubble, me.startSelect, me.toggleGhost, me.clipboardToBoard, me.showClipShelf, me.showDropHop]
                if (1...actions.count).contains(Int(hk.id)) { actions[Int(hk.id) - 1]() }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    /// (Re)registers both shortcuts from Prefs; called at launch and whenever they're rebound.
    func registerHotKeys() {
        hotKeyRefs.forEach { if let r = $0 { UnregisterEventHotKey(r) } }
        hotKeyRefs = Array(repeating: nil, count: Prefs.shared.allHotkeys.count)
        var taken: [String] = []
        for (i, hk) in Prefs.shared.allHotkeys.enumerated() {
            let id = EventHotKeyID(signature: OSType(0x4748_5354), id: UInt32(i + 1)) // 'GHST'
            if RegisterEventHotKey(hk.keyCode, hk.mods, id, GetApplicationEventTarget(), 0, &hotKeyRefs[i]) != noErr {
                taken.append(hk.label)
            }
        }
        Prefs.shared.hotkeyError = taken.isEmpty ? nil : "\(taken.joined(separator: " and ")) is already used by macOS or another app. Pick a different combo."
    }

}

if CommandLine.arguments.contains("--selftest") {
    runSelfTest()
    exit(0)
}

MainActor.assumeIsolated {
    if let i = CommandLine.arguments.firstIndex(of: "--export-icon"), i + 1 < CommandLine.arguments.count {
        exportIconset(to: CommandLine.arguments[i + 1])
        exit(0)
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}

extension AppDelegate: NSMenuDelegate {
    /// Keep the menu-bar labels in sync with rebound shortcuts.
    func menuWillOpen(_ menu: NSMenu) {
        menu.item(at: 0)?.title = "Summon Ghostly  (\(hotKeyLabel))"
        menu.item(at: 1)?.title = "Select Area & Ask  (\(selectKeyLabel))"
    }
}
