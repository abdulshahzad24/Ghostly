import AppKit
import ScreenCaptureKit
import SwiftUI
import Vision

/// Transparent click-and-drag catcher shown ONLY while the user holds the Grab modifier (e.g. ⌃⌥).
/// Non-activating so it never steals focus from Safari/Chrome/Figma; absorbs clicks so ⌃+Click won't open context menus.
final class GrabOverlayView: NSView {
    var onClick: (NSPoint) -> Void = { _ in }
    var onDragRect: (NSRect) -> Void = { _ in }
    var onCancel: () -> Void = {}

    private var downPoint: NSPoint?
    private var currentPoint: NSPoint?

    private var dragRect: NSRect? {
        guard let a = downPoint, let b = currentPoint else { return nil }
        let r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).integral
        return (r.width >= 12 && r.height >= 12) ? r : nil
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: ghostCursor) }

    override func mouseDown(with e: NSEvent) {
        downPoint = convert(e.locationInWindow, from: nil)
        currentPoint = downPoint
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        currentPoint = convert(e.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        currentPoint = convert(e.locationInWindow, from: nil)
        guard let w = window else { downPoint = nil; currentPoint = nil; return }
        if let r = dragRect {
            let screenRect = w.convertToScreen(convert(r, to: nil))
            downPoint = nil; currentPoint = nil; needsDisplay = true
            onDragRect(screenRect)
        } else if let pt = currentPoint ?? downPoint {
            let screenPt = w.convertPoint(toScreen: convert(pt, to: nil))
            downPoint = nil; currentPoint = nil; needsDisplay = true
            onClick(screenPt)
        }
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { onCancel() }
    }

    override func draw(_ dirty: NSRect) {
        // Nearly invisible fill guarantees WindowServer routes mouse clicks to this view instead of passing through.
        NSColor(white: 0, alpha: 0.002).setFill()
        bounds.fill()

        guard let r = dragRect else { return }
        NSColor(hex: 0xA9B8FF).withAlphaComponent(0.10).setFill()
        r.fill()

        let border = NSBezierPath(rect: r.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1.5
        border.setLineDash([5, 3], count: 2, phase: 0)
        NSColor(hex: 0xA9B8FF).setStroke()
        border.stroke()

        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        let s = "+ board · \(Int(r.width)) × \(Int(r.height))"
        let attrs: [NSAttributedString.Key: Any] = [.font: mono, .foregroundColor: NSColor(hex: 0x1A1A1A)]
        let size = (s as NSString).size(withAttributes: attrs)
        var box = NSRect(x: r.maxX - size.width - 12, y: r.minY - 24, width: size.width + 12, height: 20)
        box.origin.x = max(bounds.minX + 4, min(box.origin.x, bounds.maxX - box.width - 4))
        box.origin.y = max(bounds.minY + 4, box.origin.y)
        NSColor(hex: 0xDCDCDC).setFill(); box.fill()
        NSColor.white.setFill(); NSRect(x: box.minX, y: box.maxY - 1, width: box.width, height: 1).fill()
        NSColor(hex: 0x6E6E6E).setFill(); NSRect(x: box.minX, y: box.minY, width: box.width, height: 1).fill()
        (s as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + (20 - size.height) / 2), withAttributes: attrs)
    }
}

/// Brief visual snap-frame flashed over the exact grabbed image region on screen.
final class SnapFlashView: NSView {
    override func draw(_ dirty: NSRect) {
        NSColor(hex: 0xA9B8FF).withAlphaComponent(0.16).setFill()
        bounds.fill()
        let b = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        b.lineWidth = 2
        NSColor(hex: 0xA9B8FF).setStroke()
        b.stroke()
        NSColor.white.setFill()
        for p in [NSPoint(x: 0, y: 0), NSPoint(x: bounds.maxX - 5, y: 0), NSPoint(x: 0, y: bounds.maxY - 5), NSPoint(x: bounds.maxX - 5, y: bounds.maxY - 5)] {
            NSRect(x: p.x, y: p.y, width: 5, height: 5).fill()
        }
    }
}

// MARK: Smart Image Bounds Detection on Click

struct GrabResult {
    let image: CGImage
    let screenRect: NSRect
}

/// Captures the display and detects the exact image/card under `clickPoint` (global Cocoa coords).
func grabImageAtClick(_ clickPoint: NSPoint, on screen: NSScreen) async throws -> GrabResult {
    let sf = screen.frame
    let full = try await captureScreen(sf, on: screen)
    let scaleX = CGFloat(full.width) / sf.width
    let scaleY = CGFloat(full.height) / sf.height

    // Top-left pixel coordinates inside `full`.
    let px = (clickPoint.x - sf.minX) * scaleX
    let py = (sf.maxY - clickPoint.y) * scaleY
    let clickPx = CGPoint(x: min(max(px, 0), CGFloat(full.width - 1)),
                          y: min(max(py, 0), CGFloat(full.height - 1)))

    let detectedPx = await detectImageRect(in: full, clickPx: clickPx, scale: scaleX)
    let cropped = full.cropping(to: detectedPx.integral) ?? full

    // Convert top-left pixel rect back to global Cocoa screen coords for snap flash.
    let cocoaRect = NSRect(
        x: sf.minX + detectedPx.minX / scaleX,
        y: sf.maxY - detectedPx.maxY / scaleY,
        width: detectedPx.width / scaleX,
        height: detectedPx.height / scaleY
    )
    return GrabResult(image: cropped, screenRect: cocoaRect)
}

/// Combines Apple Vision rectangle detection + fast uniform-gutter scanning to lock onto a clicked image.
func detectImageRect(in cg: CGImage, clickPx: CGPoint, scale: CGFloat) async -> CGRect {
    let W = CGFloat(cg.width), H = CGFloat(cg.height)
    let fullArea = W * H
    let minSide = 44 * scale

    // 1. Try gutter/border expansion first (very accurate for flat web cards, grids, Dribbble, Pinterest, Finder).
    let gutterRect = detectGutterRect(in: cg, clickPx: clickPx, scale: scale)

    // 2. Also run Vision rectangle detection (great for photos, framed graphics, skewed/inset media).
    let visionRect = detectVisionRect(in: cg, clickPx: clickPx, scale: scale)

    // Choose the tightest sensible candidate that encloses the click without swallowing the entire screen.
    let candidates = [visionRect, gutterRect].compactMap { $0 }.filter { r in
        r.width >= minSide && r.height >= minSide && (r.width * r.height) <= fullArea * 0.82 && r.contains(clickPx)
    }

    if let best = candidates.min(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
        return best.intersection(CGRect(x: 0, y: 0, width: W, height: H))
    }

    // 3. Fallback: clean 440×320 pt frame centered around the click.
    let fw = min(W, 440 * scale), fh = min(H, 320 * scale)
    let rx = min(max(clickPx.x - fw / 2, 0), W - fw)
    let ry = min(max(clickPx.y - fh / 2, 0), H - fh)
    return CGRect(x: rx, y: ry, width: fw, height: fh)
}

private func detectVisionRect(in cg: CGImage, clickPx: CGPoint, scale: CGFloat) -> CGRect? {
    let W = CGFloat(cg.width), H = CGFloat(cg.height)
    let req = VNDetectRectanglesRequest()
    req.maximumObservations = 20
    req.minimumConfidence = 0.35
    req.minimumSize = 0.04
    req.minimumAspectRatio = 0.15
    req.quadratureTolerance = 18

    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
    guard (try? handler.perform([req])) != nil, let obs = req.results, !obs.isEmpty else { return nil }

    // Vision boundingBox is normalized bottom-left; convert to top-left pixel space.
    let hits: [CGRect] = obs.compactMap { o in
        let b = o.boundingBox
        let r = CGRect(x: b.minX * W, y: (1 - b.maxY) * H, width: b.width * W, height: b.height * H)
        guard r.contains(clickPx), r.width >= 48 * scale, r.height >= 48 * scale, (r.width * r.height) <= W * H * 0.80 else {
            return nil
        }
        return r
    }
    return hits.min(by: { ($0.width * $0.height) < ($1.width * $1.height) })
}

/// Downsamples the screen and expands outward from `clickPx` until hitting uniform page/grid gutters or strong borders.
func detectGutterRect(in cg: CGImage, clickPx: CGPoint, scale: CGFloat) -> CGRect? {
    let srcW = cg.width, srcH = cg.height
    guard srcW > 0, srcH > 0 else { return nil }
    let targetW = min(srcW, 480)
    let factor = Double(targetW) / Double(srcW)
    let w = max(1, Int(Double(srcW) * factor))
    let h = max(1, Int(Double(srcH) * factor))

    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(
        data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.interpolationQuality = .low
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

    let cx = min(max(Int(Double(clickPx.x) * factor), 0), w - 1)
    let cy = min(max(Int(Double(clickPx.y) * factor), 0), h - 1)

    guard let smallRect = findBoundedBox(rgba: bytes, width: w, height: h, cx: cx, cy: cy) else { return nil }
    return CGRect(
        x: smallRect.minX / factor,
        y: smallRect.minY / factor,
        width: smallRect.width / factor,
        height: smallRect.height / factor
    )
}

/// Pure, testable pixel-buffer box finder: locates an image/card bounded by uniform gutters or contrasting margins.
func findBoundedBox(rgba: [UInt8], width w: Int, height h: Int, cx: Int, cy: Int) -> CGRect? {
    guard w > 16, h > 16, cx >= 0, cx < w, cy >= 0, cy < h else { return nil }

    @inline(__always) func px(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * w + x) * 4
        return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
    }

    @inline(__always) func diff(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
    }

    // Checks if a short segment along a column or row is visually flat (like a webpage gutter or card margin).
    func isUniformCol(_ x: Int, y0: Int, y1: Int) -> Bool {
        let lo = max(0, y0), hi = min(h - 1, y1)
        let span = hi - lo
        guard span >= 8 else { return false }
        let ref = px(x, lo + span / 2)
        var flat = 0, total = 0
        for y in stride(from: lo, through: hi, by: max(1, span / 24)) {
            total += 1
            if diff(px(x, y), ref) <= 14 { flat += 1 }
        }
        return total > 0 && Double(flat) / Double(total) >= 0.90
    }

    func isUniformRow(_ y: Int, x0: Int, x1: Int) -> Bool {
        let lo = max(0, x0), hi = min(w - 1, x1)
        let span = hi - lo
        guard span >= 8 else { return false }
        let ref = px(lo + span / 2, y)
        var flat = 0, total = 0
        for x in stride(from: lo, through: hi, by: max(1, span / 24)) {
            total += 1
            if diff(px(x, y), ref) <= 14 { flat += 1 }
        }
        return total > 0 && Double(flat) / Double(total) >= 0.90
    }

    // First find approximate vertical bounds using a local horizontal window around cx, then refine horizontally & vertically.
    let probeHalf = max(12, min(40, w / 10))
    var top = cy
    var run = 0
    for y in stride(from: cy, through: 0, by: -1) {
        if isUniformRow(y, x0: cx - probeHalf, x1: cx + probeHalf) {
            run += 1
            if run >= 3 && (cy - y) >= 8 { top = y + run; break }
        } else { run = 0; top = y }
    }

    var bottom = cy
    run = 0
    for y in cy..<h {
        if isUniformRow(y, x0: cx - probeHalf, x1: cx + probeHalf) {
            run += 1
            if run >= 3 && (y - cy) >= 8 { bottom = y - run; break }
        } else { run = 0; bottom = y }
    }

    guard bottom - top >= 14 else { return nil }

    let yPad = max(2, (bottom - top) / 10)
    var left = cx
    run = 0
    for x in stride(from: cx, through: 0, by: -1) {
        if isUniformCol(x, y0: top + yPad, y1: bottom - yPad) {
            run += 1
            if run >= 3 && (cx - x) >= 8 { left = x + run; break }
        } else { run = 0; left = x }
    }

    var right = cx
    run = 0
    for x in cx..<w {
        if isUniformCol(x, y0: top + yPad, y1: bottom - yPad) {
            run += 1
            if run >= 3 && (x - cx) >= 8 { right = x - run; break }
        } else { run = 0; right = x }
    }

    guard right - left >= 14 else { return nil }

    // Refine top & bottom across the full discovered horizontal span [left, right].
    let xPad = max(2, (right - left) / 10)
    var rTop = cy
    run = 0
    for y in stride(from: cy, through: 0, by: -1) {
        if isUniformRow(y, x0: left + xPad, x1: right - xPad) {
            run += 1
            if run >= 3 && (cy - y) >= 8 { rTop = y + run; break }
        } else { run = 0; rTop = y }
    }

    var rBottom = cy
    run = 0
    for y in cy..<h {
        if isUniformRow(y, x0: left + xPad, x1: right - xPad) {
            run += 1
            if run >= 3 && (y - cy) >= 8 { rBottom = y - run; break }
        } else { run = 0; rBottom = y }
    }

    let finalW = right - left + 1
    let finalH = rBottom - rTop + 1
    guard finalW >= 16, finalH >= 16 else { return nil }
    // If it spanned almost the entire image without finding gutters, reject so fallback/Vision decides.
    if finalW > Int(Double(w) * 0.92) && finalH > Int(Double(h) * 0.92) { return nil }
    return CGRect(x: left, y: rTop, width: finalW, height: finalH)
}
