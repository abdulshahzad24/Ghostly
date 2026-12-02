import AppKit
import SwiftUI

/// sRGB color, components 0...1.
struct RGB: Hashable {
    var r: Double, g: Double, b: Double

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    init(_ c: NSColor) {
        let s = c.usingColorSpace(.sRGB) ?? .black
        self.init(r: s.redComponent, g: s.greenComponent, b: s.blueComponent)
    }

    init?(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        if s.count == 3, let v = UInt32(s, radix: 16) {
            let r = (v >> 8) & 0xF, g = (v >> 4) & 0xF, b = v & 0xF
            self.init(r: Double(r * 17) / 255, g: Double(g * 17) / 255, b: Double(b * 17) / 255)
            return
        }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(r: Double((v >> 16) & 0xFF) / 255, g: Double((v >> 8) & 0xFF) / 255, b: Double(v & 0xFF) / 255)
    }

    /// Parses `#RRGGBB`, `#RGB`, `rgb(r, g, b)`, or `rgba(r, g, b, a)` from copied text/CSS.
    static func parseColor(from raw: String) -> RGB? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ";\"'`,")))
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return nil }
        if trimmed.hasPrefix("#") { return RGB(hex: trimmed) }
        let lower = trimmed.lowercased()
        if (lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(")), lower.hasSuffix(")") {
            let inner = lower.dropFirst(lower.hasPrefix("rgba(") ? 5 : 4).dropLast()
            let parts = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).compactMap { Double($0) }
            guard parts.count >= 3, parts[0] >= 0, parts[0] <= 255, parts[1] >= 0, parts[1] <= 255, parts[2] >= 0, parts[2] <= 255 else { return nil }
            return RGB(r: parts[0] / 255, g: parts[1] / 255, b: parts[2] / 255)
        }
        return nil
    }

    func blended(with other: RGB, t: Double) -> RGB {
        let k = min(max(t, 0), 1)
        return RGB(r: r + (other.r - r) * k, g: g + (other.g - g) * k, b: b + (other.b - b) * k)
    }

    private var bytes: (Int, Int, Int) { (Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
    var hex: String { let (r, g, b) = bytes; return String(format: "#%02X%02X%02X", r, g, b) }
    var rgbString: String { let (r, g, b) = bytes; return "rgb(\(r), \(g), \(b))" }

    /// h in degrees, s/l in 0...1.
    var hsl: (h: Double, s: Double, l: Double) {
        let mx = max(r, g, b), mn = min(r, g, b), l = (mx + mn) / 2, d = mx - mn
        guard d > 0 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        switch mx {
        case r: h = (g - b) / d + (g < b ? 6 : 0)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h *= 60
        return (h, s, l)
    }
    var hslString: String {
        let (h, s, l) = hsl
        return "hsl(\(Int(h.rounded()) % 360), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    /// WCAG 2 relative luminance.
    var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    func contrast(with o: RGB) -> Double {
        let a = luminance, b = o.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func distance(to o: RGB) -> Double { sqrt(pow(r - o.r, 2) + pow(g - o.g, 2) + pow(b - o.b, 2)) }

    var color: Color { Color(red: r, green: g, blue: b) }
    static let white = RGB(r: 1, g: 1, b: 1)
    static let black = RGB(r: 0, g: 0, b: 0)
}

/// Most common colors: bucket each pixel to 3 bits/channel, average each bucket,
/// rank by population, skip near-duplicates.
func dominantColors(pixels: [RGB], count: Int = 5) -> [RGB] {
    var buckets: [Int: (n: Int, r: Double, g: Double, b: Double)] = [:]
    for p in pixels {
        let key = (Int(p.r * 7.999) << 6) | (Int(p.g * 7.999) << 3) | Int(p.b * 7.999)
        let e = buckets[key] ?? (0, 0, 0, 0)
        buckets[key] = (e.n + 1, e.r + p.r, e.g + p.g, e.b + p.b)
    }
    var out: [RGB] = []
    for e in buckets.values.sorted(by: { $0.n > $1.n }) {
        let c = RGB(r: e.r / Double(e.n), g: e.g / Double(e.n), b: e.b / Double(e.n))
        if out.allSatisfy({ $0.distance(to: c) > 0.18 }) { out.append(c) }
        if out.count == count { break }
    }
    return out
}

func dominantColors(of image: NSImage, count: Int = 5) -> [RGB] {
    guard let rep = downsampled(image, maxSide: 48) else { return [] }
    var px: [RGB] = []
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            px.append(RGB(c))
        }
    }
    return dominantColors(pixels: px, count: count)
}

/// `Ghostly --selftest`
func runSelfTest() {
    let blue = RGB(hex: "#2D7FFF")!
    precondition(blue.hex == "#2D7FFF", "hex round trip")
    precondition(blue.rgbString == "rgb(45, 127, 255)")
    let (h, s, l) = blue.hsl
    precondition((216...218).contains(h) && abs(s - 1) < 0.01 && abs(l - 0.588) < 0.01, "hsl \(h) \(s) \(l)")
    precondition(RGB(hex: "nope") == nil)
    precondition(abs(RGB.white.contrast(with: .black) - 21) < 0.01, "contrast")
    precondition(RGB(hex: "#FF0000")!.hslString == "hsl(0, 100%, 50%)")
    let red = RGB(r: 1, g: 0, b: 0), navy = RGB(r: 0, g: 0, b: 0.5)
    let dom = dominantColors(pixels: Array(repeating: red, count: 10) + Array(repeating: navy, count: 3)
                             + [RGB(r: 0.98, g: 0.02, b: 0)])
    precondition(dom.count == 2 && dom[0].distance(to: red) < 0.05 && dom[1] == navy, "dominant \(dom)")
    precondition(RGB.parseColor(from: "#2D7FFF;") == blue, "parse hex with semicolon")
    precondition(RGB.parseColor(from: "#f00") == red, "parse short hex")
    precondition(RGB.parseColor(from: "rgb(45, 127, 255)") == blue, "parse rgb")
    precondition(RGB.parseColor(from: "rgba(45, 127, 255, 0.5)") == blue, "parse rgba")
    precondition(RGB.parseColor(from: "hello world") == nil, "reject non-color")
    precondition(AppContext.classify(bundleID: "com.figma.Desktop", name: "Figma") == .design, "figma context")
    precondition(AppContext.classify(bundleID: "com.apple.dt.Xcode", name: "Xcode") == .code, "xcode context")
    precondition(AppContext.classify(bundleID: "com.apple.Safari", name: "Safari") == .browser, "safari context")
    precondition(AppContext.smartChips(for: .ghost, category: .design).count == 4, "smart chips count")
    var shake = ShakeDetector()
    var fired = false
    for (i, x) in [100.0, 160.0, 90.0, 170.0, 85.0, 165.0, 80.0].enumerated() {
        if shake.feed(x: x, time: Double(i) * 0.05) { fired = true }
    }
    precondition(fired, "shake should trigger on brisk reversals")
    var gentle = ShakeDetector()
    var gentleFired = false
    for i in 0..<10 {
        if gentle.feed(x: Double(i) * 12, time: Double(i) * 0.05) { gentleFired = true }
    }
    precondition(!gentleFired, "gentle linear move must not trigger shake")
    precondition(firstImgSrc(in: "<a href='x'><img class='a' src=\"https://cdn.example.com/a.png?w=1&amp;h=2\"></a>") == "https://cdn.example.com/a.png?w=1&h=2", "html img src")
    // Synthetic 120×100 white page with a textured 50×40 image card at (30, 25)...(80, 65).
    var buf = [UInt8](repeating: 255, count: 120 * 100 * 4)
    for y in 25..<65 {
        for x in 30..<80 {
            let i = (y * 120 + x) * 4
            buf[i] = UInt8((x * 7 + y * 3) % 200)
            buf[i + 1] = UInt8((x * 5 + y * 11) % 200)
            buf[i + 2] = UInt8((x * 13 + y * 2) % 200)
        }
    }
    let box = findBoundedBox(rgba: buf, width: 120, height: 100, cx: 55, cy: 45)
    precondition(box != nil && abs(box!.minX - 30) <= 3 && abs(box!.width - 50) <= 6 && abs(box!.height - 40) <= 6, "bounded box \(String(describing: box))")
    featureSelfTest()
    print("selftest ok")
}
