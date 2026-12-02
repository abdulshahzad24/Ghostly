import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A global shortcut in Carbon terms, plus the key's printable name.
struct Hotkey: Codable, Equatable {
    var keyCode: UInt32
    var mods: UInt32
    var key: String

    var label: String {
        (mods & UInt32(controlKey) != 0 ? "⌃" : "") + (mods & UInt32(optionKey) != 0 ? "⌥" : "")
            + (mods & UInt32(shiftKey) != 0 ? "⇧" : "") + (mods & UInt32(cmdKey) != 0 ? "⌘" : "") + key
    }

    static let summonDefault = Hotkey(keyCode: UInt32(kVK_ANSI_G), mods: UInt32(controlKey | optionKey), key: "G")
    static let selectDefault = Hotkey(keyCode: UInt32(kVK_ANSI_S), mods: UInt32(controlKey | optionKey), key: "S")

    static let toggleDefault = Hotkey(keyCode: UInt32(kVK_ANSI_H), mods: UInt32(controlKey | optionKey), key: "H")
    static let pasteDefault = Hotkey(keyCode: UInt32(kVK_ANSI_V), mods: UInt32(controlKey | optionKey), key: "V")
    static let clipDefault = Hotkey(keyCode: UInt32(kVK_ANSI_C), mods: UInt32(controlKey | optionKey), key: "C")
    static let dropDefault = Hotkey(keyCode: UInt32(kVK_ANSI_D), mods: UInt32(controlKey | optionKey), key: "D")

    private static let named: [UInt16: String] = [
        49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    /// nil unless the press includes ⌃, ⌥ or ⌘ — a bare key would hijack normal typing everywhere.
    init?(event: NSEvent) {
        let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !f.intersection([.control, .option, .command]).isEmpty else { return nil }
        var m: UInt32 = 0
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        if f.contains(.command) { m |= UInt32(cmdKey) }
        let name = Self.named[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
        guard !name.isEmpty else { return nil }
        self.init(keyCode: UInt32(event.keyCode), mods: m, key: name)
    }

    init(keyCode: UInt32, mods: UInt32, key: String) { self.keyCode = keyCode; self.mods = mods; self.key = key }
}

/// Looks AND working modes for the buddy that rides beside your cursor.
/// Picking a buddy shapes the AI persona, prompt chips, aura, and ambient behaviour across Ghostly.
enum BuddyStyle: String, CaseIterable, Codable {
    case ghost, blob, pixel, orb, spark

    var title: String {
        switch self {
        case .ghost: "Ghost"
        case .blob: "Bloom"
        case .pixel: "Pixel"
        case .orb: "Orb"
        case .spark: "Spark"
        }
    }

    var role: String {
        switch self {
        case .ghost: "DESIGN CRITIC"
        case .blob: "COLORIST"
        case .pixel: "UI INSPECTOR"
        case .orb: "QUIET COLLECTOR"
        case .spark: "COPY & IDEAS"
        }
    }

    var blurb: String {
        switch self {
        case .ghost: "Senior product designer. Balanced critiques, fonts & layout fixes."
        case .blob: "Aura mirrors your active swatch. Focuses on palette harmony & WCAG."
        case .pixel: "Dot-matrix UI engineer. Spacing, alignment & CSS/SwiftUI tokens."
        case .orb: "Quiet moodboarder. Auto-catches copied images & dims while typing."
        case .spark: "Sharp UX writer. Catches copied text for instant rewrites & names."
        }
    }

    var auraColor: Color {
        switch self {
        case .ghost: Theme.glow
        case .blob: Theme.iri[2]
        case .pixel: Theme.iri[0]
        case .orb: Theme.iri[1]
        case .spark: Theme.iri[2]
        }
    }

    var persona: String {
        switch self {
        case .ghost:
            return """
            You are Ghostly, a small ghost who lives on the user's Mac and is their design buddy. \
            Answer like a senior product designer: concrete, friendly, brief — at most 6 short sentences or bullets. \
            For fonts, name the likely typeface and a free alternative. For critiques, give the top 3 fixes. \
            The on-device Vision notes are hints; trust the image.
            """
        case .blob:
            return """
            You are Bloom, Ghostly's colorist buddy on the user's Mac. \
            Answer like a color & visual systems director: concise, tactile, at most 6 short bullets. \
            Focus on palette harmony, contrast/WCAG legibility, color temperature, and concrete hex suggestions. \
            The on-device Vision notes are hints; trust the image.
            """
        case .pixel:
            return """
            You are Pixel, Ghostly's UI inspector buddy on the user's Mac. \
            Answer like a senior design engineer: crisp, technical, at most 6 short bullets. \
            Call out alignment, spacing rhythm, type scale, contrast ratios, and concrete CSS or SwiftUI token fixes. \
            The on-device Vision notes are hints; trust the image.
            """
        case .orb:
            return """
            You are Orb, Ghostly's quiet creative researcher on the user's Mac. \
            Answer like an art director curating a moodboard: calm, insightful, at most 6 short bullets. \
            Identify visual references, art direction, textures, mood tags, and why the composition works. \
            The on-device Vision notes are hints; trust the image.
            """
        case .spark:
            return """
            You are Spark, Ghostly's UX copy & ideation buddy on the user's Mac. \
            Answer like a sharp brand & product writer: punchy, clear, zero fluff — at most 6 short lines or bullets. \
            Give 3 concrete rewrite or naming options when asked, tighten hierarchy, and cut filler words.
            """
        }
    }

    var defaultChips: [String] {
        switch self {
        case .ghost: ["Critique this design", "What font is this?", "Read the text", "Describe the style"]
        case .blob: ["Harmony & contrast", "Suggest a palette", "Check accessibility", "Describe the mood"]
        case .pixel: ["Layout & spacing", "CSS / SwiftUI tokens", "Check alignment", "Read the text"]
        case .orb: ["Tag this reference", "Visual lineage", "Describe the mood", "Key takeaways"]
        case .spark: ["Rewrite crisper", "3 headline ideas", "Check UX copy", "Summarize briefly"]
        }
    }

    var textChips: [String] {
        switch self {
        case .spark: ["Rewrite crisper", "3 punchy variants", "Fix tone & clarity", "Shorten to 1 line"]
        case .pixel: ["Turn into UI spec", "Find edge cases", "Explain simply", "Summarize"]
        default: ["Rewrite crisper", "Explain simply", "Critique this copy", "Summarize"]
        }
    }

    var autoCatchImages: Bool { self == .orb }
}

/// Modifier chord held to click-grab any image directly into the active moodboard (and peek live color).
enum GrabModifier: String, CaseIterable, Codable {
    case controlOption, optionShift, controlShift

    var label: String {
        switch self {
        case .controlOption: "⌃⌥"
        case .optionShift: "⌥⇧"
        case .controlShift: "⌃⇧"
        }
    }

    var flags: NSEvent.ModifierFlags {
        switch self {
        case .controlOption: [.control, .option]
        case .optionShift: [.option, .shift]
        case .controlShift: [.control, .shift]
        }
    }
}

final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let d = UserDefaults.standard

    @Published var style: BuddyStyle { didSet { d.set(style.rawValue, forKey: "style") } }
    @Published var size: Double { didSet { d.set(size, forKey: "size") } }
    @Published var sleepWhenIdle: Bool { didSet { d.set(sleepWhenIdle, forKey: "sleepWhenIdle") } }
    @Published var reactToClipboard: Bool { didSet { d.set(reactToClipboard, forKey: "reactToClipboard") } }
    @Published var dropToFeed: Bool { didSet { d.set(dropToFeed, forKey: "dropToFeed") } }
    @Published var grabOnHoldClick: Bool { didSet { d.set(grabOnHoldClick, forKey: "grabOnHoldClick") } }
    @Published var grabModifier: GrabModifier { didSet { d.set(grabModifier.rawValue, forKey: "grabModifier") } }
    @Published var shakeToSummon: Bool { didSet { d.set(shakeToSummon, forKey: "shakeToSummon") } }
    @Published var dodgeWhileTyping: Bool { didSet { d.set(dodgeWhileTyping, forKey: "dodgeWhileTyping") } }
    @Published var peekOnHold: Bool { didSet { d.set(peekOnHold, forKey: "peekOnHold") } }
    @Published var paletteAura: Bool { didSet { d.set(paletteAura, forKey: "paletteAura") } }
    @Published var name: String { didSet { d.set(name, forKey: "name") } }
    @Published var email: String { didSet { d.set(email, forKey: "email") } }
    @Published var summon: Hotkey { didSet { save(summon, "summon"); onHotkeysChanged?() } }
    @Published var select: Hotkey { didSet { save(select, "select"); onHotkeysChanged?() } }
    @Published var toggle: Hotkey { didSet { save(toggle, "toggle"); onHotkeysChanged?() } }
    @Published var pasteBoard: Hotkey { didSet { save(pasteBoard, "pasteBoard"); onHotkeysChanged?() } }
    @Published var clip: Hotkey { didSet { save(clip, "clip"); onHotkeysChanged?() } }
    @Published var drop: Hotkey { didSet { save(drop, "drop"); onHotkeysChanged?() } }
    /// Whether the ghost rides the cursor; remembered across launches.
    @Published var ghostOn: Bool { didSet { d.set(ghostOn, forKey: "ghostOn") } }
    var allHotkeys: [Hotkey] { [summon, select, toggle, pasteBoard, clip, drop] }
    func resetHotkeys() {
        summon = .summonDefault; select = .selectDefault; toggle = .toggleDefault
        pasteBoard = .pasteDefault; clip = .clipDefault; drop = .dropDefault
    }
    @Published var hotkeyError: String?
    var onHotkeysChanged: (() -> Void)?

    private init() {
        let d = UserDefaults.standard
        style = BuddyStyle(rawValue: d.string(forKey: "style") ?? "") ?? .ghost
        size = d.object(forKey: "size") as? Double ?? 1
        sleepWhenIdle = d.object(forKey: "sleepWhenIdle") as? Bool ?? true
        reactToClipboard = d.object(forKey: "reactToClipboard") as? Bool ?? true
        dropToFeed = d.object(forKey: "dropToFeed") as? Bool ?? true
        grabOnHoldClick = d.object(forKey: "grabOnHoldClick") as? Bool ?? true
        grabModifier = GrabModifier(rawValue: d.string(forKey: "grabModifier") ?? "") ?? .controlOption
        shakeToSummon = d.object(forKey: "shakeToSummon") as? Bool ?? true
        dodgeWhileTyping = d.object(forKey: "dodgeWhileTyping") as? Bool ?? true
        peekOnHold = d.object(forKey: "peekOnHold") as? Bool ?? true
        paletteAura = d.object(forKey: "paletteAura") as? Bool ?? true
        name = d.string(forKey: "name") ?? ""
        email = d.string(forKey: "email") ?? ""
        func load(_ k: String) -> Hotkey? { d.data(forKey: k).flatMap { try? JSONDecoder().decode(Hotkey.self, from: $0) } }
        summon = load("summon") ?? .summonDefault
        select = load("select") ?? .selectDefault
        toggle = load("toggle") ?? .toggleDefault
        pasteBoard = load("pasteBoard") ?? .pasteDefault
        clip = load("clip") ?? .clipDefault
        drop = load("drop") ?? .dropDefault
        ghostOn = d.object(forKey: "ghostOn") as? Bool ?? true
    }

    private func save(_ h: Hotkey, _ key: String) { d.set(try? JSONEncoder().encode(h), forKey: key) }
}

var hotKeyLabel: String { Prefs.shared.summon.label }
var selectKeyLabel: String { Prefs.shared.select.label }
var grabKeyLabel: String { Prefs.shared.grabModifier.label }
