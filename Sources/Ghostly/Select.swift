import AppKit
import ScreenCaptureKit
import SwiftUI

/// Grabs `rect` (global Cocoa coords) from `screen`, leaving Ghostly's own windows out of the shot.
func captureScreen(_ rect: NSRect, on screen: NSScreen) async throws -> CGImage {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
        throw NSError(domain: "Ghostly", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display to capture"])
    }
    let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
    let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
    let cfg = SCStreamConfiguration()
    let sf = screen.frame
    cfg.sourceRect = CGRect(x: rect.minX - sf.minX, y: sf.maxY - rect.maxY, width: rect.width, height: rect.height) // display-local, top-left origin
    let scale = CGFloat(filter.pointPixelScale)
    cfg.width = max(1, Int(rect.width * scale))
    cfg.height = max(1, Int(rect.height * scale))
    cfg.showsCursor = false
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
}

/// Samples a single pixel at `point` (global Cocoa coords) via ScreenCaptureKit, excluding Ghostly.
func samplePixel(at point: NSPoint, on screen: NSScreen) async -> RGB? {
    let rect = NSRect(x: floor(point.x), y: floor(point.y), width: 1, height: 1)
    guard let cg = try? await captureScreen(rect, on: screen) else { return nil }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let col = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2) else { return nil }
    return RGB(col)
}

/// The crosshair used by select, measure and image grab.
@MainActor let ghostCursor: NSCursor = {
    let view = ZStack(alignment: .topLeading) {
        Rectangle().fill(.white).frame(width: 19, height: 3).offset(x: 0, y: 8)
        Rectangle().fill(.white).frame(width: 3, height: 19).offset(x: 8, y: 0)
        Rectangle().fill(Color.black).frame(width: 17, height: 1).offset(x: 1, y: 9)
        Rectangle().fill(Color.black).frame(width: 1, height: 17).offset(x: 9, y: 1)
    }
    .frame(width: 32, height: 32, alignment: .topLeading)
    let r = ImageRenderer(content: view)
    r.scale = 2
    guard let img = r.nsImage else { return .crosshair }
    return NSCursor(image: img, hotSpot: NSPoint(x: 9.5, y: 9.5))
}()

/// Full-screen dimmed layer: drag to cut a clear window out of the dim; esc cancels.
final class SelectView: NSView {
    var onDone: (NSRect?) -> Void = { _ in }
    private var start: NSPoint?
    private var current: NSPoint?

    private var selection: NSRect? {
        guard let s = start, let c = current else { return nil }
        return NSRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y)).integral
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: ghostCursor) }

    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil); current = start; needsDisplay = true }
    override func mouseDragged(with e: NSEvent) { current = convert(e.locationInWindow, from: nil); needsDisplay = true }
    override func mouseUp(with e: NSEvent) {
        current = convert(e.locationInWindow, from: nil)
        guard let r = selection, r.width >= 8, r.height >= 8, let w = window else {
            start = nil; current = nil; needsDisplay = true // a click, not a drag: keep waiting
            return
        }
        onDone(w.convertToScreen(convert(r, to: nil)))
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onDone(nil) } else { super.keyDown(with: e) } }
    override func cancelOperation(_ sender: Any?) { onDone(nil) }

    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.4).setFill()
        bounds.fill()
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        guard let r = selection else {
            label("drag to select an area  ·  esc to cancel", at: NSPoint(x: bounds.midX, y: bounds.maxY - 90), font: mono, centered: true)
            return
        }
        NSColor.clear.setFill()
        r.fill(using: .copy)
        let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1.5
        border.setLineDash([6, 4], count: 2, phase: 0)
        NSColor(hex: 0xA9B8FF).setStroke()
        border.stroke()
        NSColor.white.setFill()
        for p in [NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY)] {
            NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6).fill()
        }
        label("\(Int(r.width)) × \(Int(r.height))", at: NSPoint(x: r.maxX, y: r.minY - 24), font: mono, centered: false)
    }

    /// Small bevel-grey tag, matching the app's retro buttons.
    private func label(_ s: String, at p: NSPoint, font: NSFont, centered: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(hex: 0x1A1A1A)]
        let size = (s as NSString).size(withAttributes: attrs)
        var box = NSRect(x: p.x - size.width - 12, y: p.y, width: size.width + 12, height: 20)
        if centered { box.origin.x = p.x - box.width / 2 }
        box.origin.x = max(bounds.minX + 4, min(box.origin.x, bounds.maxX - box.width - 4))
        box.origin.y = max(bounds.minY + 4, box.origin.y)
        NSColor(hex: 0xDCDCDC).setFill(); box.fill()
        NSColor.white.setFill(); NSRect(x: box.minX, y: box.maxY - 1, width: box.width, height: 1).fill()
        NSColor(hex: 0x6E6E6E).setFill(); NSRect(x: box.minX, y: box.minY, width: box.width, height: 1).fill()
        (s as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + (20 - size.height) / 2), withAttributes: attrs)
    }
}

/// Quick screen spacing ruler: crosshair guides + drag to measure W × H px; releasing copies dimensions.
final class MeasureView: NSView {
    var onDone: (NSRect?) -> Void = { _ in }
    private var start: NSPoint?
    private var current: NSPoint?
    private var tracking: NSTrackingArea?

    private var selection: NSRect? {
        guard let s = start, let c = current else { return nil }
        return NSRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y)).integral
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: ghostCursor) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with e: NSEvent) { current = convert(e.locationInWindow, from: nil); needsDisplay = true }
    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil); current = start; needsDisplay = true }
    override func mouseDragged(with e: NSEvent) { current = convert(e.locationInWindow, from: nil); needsDisplay = true }
    override func mouseUp(with e: NSEvent) {
        current = convert(e.locationInWindow, from: nil)
        guard let r = selection, r.width >= 2 || r.height >= 2, let w = window else {
            start = nil; needsDisplay = true
            return
        }
        onDone(w.convertToScreen(convert(r, to: nil)))
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onDone(nil) } else { super.keyDown(with: e) } }
    override func cancelOperation(_ sender: Any?) { onDone(nil) }

    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.22).setFill()
        bounds.fill()
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)

        if let c = current {
            let guide = NSColor(hex: 0xA9B8FF).withAlphaComponent(0.45)
            guide.setFill()
            NSRect(x: 0, y: c.y, width: bounds.width, height: 1).fill()
            NSRect(x: c.x, y: 0, width: 1, height: bounds.height).fill()
        }

        guard let r = selection else {
            label("drag to measure px  ·  esc to cancel", at: NSPoint(x: bounds.midX, y: bounds.maxY - 90), font: mono, centered: true)
            return
        }

        NSColor.clear.setFill()
        r.fill(using: .copy)

        let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1.5
        border.setLineDash([4, 3], count: 2, phase: 0)
        NSColor(hex: 0xA9B8FF).setStroke()
        border.stroke()

        // Horizontal and vertical dimension axes through the measured box.
        NSColor(hex: 0x62B4FF).withAlphaComponent(0.75).setFill()
        NSRect(x: r.minX, y: r.midY, width: r.width, height: 1).fill()
        NSRect(x: r.midX, y: r.minY, width: 1, height: r.height).fill()

        let diag = Int(hypot(r.width, r.height).rounded())
        let text = "\(Int(r.width)) × \(Int(r.height)) px · ↗\(diag)"
        label(text, at: NSPoint(x: r.maxX, y: r.minY - 24), font: mono, centered: false)
    }

    private func label(_ s: String, at p: NSPoint, font: NSFont, centered: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(hex: 0x1A1A1A)]
        let size = (s as NSString).size(withAttributes: attrs)
        var box = NSRect(x: p.x - size.width - 12, y: p.y, width: size.width + 12, height: 20)
        if centered { box.origin.x = p.x - box.width / 2 }
        box.origin.x = max(bounds.minX + 4, min(box.origin.x, bounds.maxX - box.width - 4))
        box.origin.y = max(bounds.minY + 4, box.origin.y)
        NSColor(hex: 0xDCDCDC).setFill(); box.fill()
        NSColor.white.setFill(); NSRect(x: box.minX, y: box.maxY - 1, width: box.width, height: 1).fill()
        NSColor(hex: 0x6E6E6E).setFill(); NSRect(x: box.minX, y: box.minY, width: box.width, height: 1).fill()
        (s as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + (20 - size.height) / 2), withAttributes: attrs)
    }
}
