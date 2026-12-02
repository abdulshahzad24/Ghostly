import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum BoardTool: String, CaseIterable {
    case select, hand, note
    var icon: String { self == .select ? "cursorarrow" : self == .hand ? "hand.raised" : "note.text.badge.plus" }
    var help: String { self == .select ? "Select (V)" : self == .hand ? "Pan (H)" : "Add note (N), then click the board" }
}

struct ItemFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue()) { $1 } }
}

struct MoodboardView: View {
    @EnvironmentObject var store: Store
    @State private var pan = CGSize.zero
    @State private var panStart: CGSize?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var targeted = false
    @State private var tool = BoardTool.select
    @State private var selected: Set<UUID> = []
    @State private var marquee: CGRect?
    @State private var marqueeBase: Set<UUID> = []
    @State private var moving = CGSize.zero
    @State private var frames: [UUID: CGRect] = [:] // in canvas (view) coordinates
    @State private var editing: UUID?
    @State private var confirmClear = false
    @FocusState private var focused: Bool
    @State private var shiftDown = false
    @State private var cursor: CGPoint? // over the board, in its coordinates
    @State private var scrollMonitor: Any?

    private var z: CGFloat { clampZoom(zoom * pinch) }
    private func clampZoom(_ v: CGFloat) -> CGFloat { min(3, max(0.1, v)) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let step = 24 * z
                    var y = pan.height.truncatingRemainder(dividingBy: step)
                    while y < size.height {
                        var x = pan.width.truncatingRemainder(dividingBy: step)
                        while x < size.width {
                            ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.white.opacity(0.13)))
                            x += step
                        }
                        y += step
                    }
                }

                ZStack(alignment: .topLeading) {
                    ForEach(store.items) { item in
                        itemView(item)
                    }
                }
                .scaleEffect(z, anchor: .topLeading)
                .offset(pan)

                if let m = marquee {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.accent.opacity(0.10))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.accent.opacity(0.8), lineWidth: 1))
                        .frame(width: m.width, height: m.height).offset(x: m.minX, y: m.minY)
                        .allowsHitTesting(false)
                }

                if store.items.isEmpty {
                    VStack(spacing: 6) {
                        Text("Drop your inspiration.").font(.system(size: 22, weight: .medium)).foregroundStyle(Theme.text)
                        Text("Drop files, press ⌘V, or use the note tool.").font(.system(size: 12)).foregroundStyle(Theme.subtext)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }

                toolbar(geo.size)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .coordinateSpace(name: "board")
            .onPreferenceChange(ItemFrames.self) { frames = $0 }
            .clipped()
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent, lineWidth: targeted ? 2 : 0))
            .contentShape(Rectangle())
            .gesture(canvasDrag)
            .onTapGesture(coordinateSpace: .named("board")) { p in
                focused = true; editing = nil
                if tool == .note { editing = store.addNote(at: canvasPoint(p)); tool = .select }
                else if !NSEvent.modifierFlags.contains(.shift) { selected = [] }
            }
            .simultaneousGesture(MagnificationGesture()
                .updating($pinch) { v, s, _ in s = v }
                .onEnded { v in zoom = clampZoom(zoom * v) })
            .onContinuousHover(coordinateSpace: .named("board")) { phase in
                if case .active(let p) = phase { cursor = p } else { cursor = nil }
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers, loc in
                drop(providers, at: canvasPoint(loc))
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onAppear { focused = true; watchScroll() }
            .onDisappear { if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil } }
            .onKeyPress(phases: .down) { press in key(press, geo.size) }
            .onModifierKeysChanged(mask: .shift) { _, new in shiftDown = new.contains(.shift) }
            // the Edit menu owns ⌘C/X/V/A, so answer its actions too
            .onCommand(#selector(NSText.copy(_:))) { store.copyItems(selected) }
            .onCommand(#selector(NSText.cut(_:))) { store.copyItems(selected); deleteSelection() }
            .onCommand(#selector(NSText.paste(_:))) { paste(geo.size) }
            .onCommand(#selector(NSResponder.selectAll(_:))) { selected = Set(store.items.map(\.id)) }
        }
        .confirmationDialog("Remove everything on this board?", isPresented: $confirmClear) {
            Button("Clear Board", role: .destructive) { store.clearBoard(); selected = [] }
        } message: { Text("This can't be undone.") }
    }

    // MARK: Items

    private func itemView(_ item: BoardItem) -> some View {
        let isOn = selected.contains(item.id)
        let shift = isOn ? moving : .zero
        return Group {
            if let text = item.text {
                if editing == item.id {
                    NoteEditor(text: text) { store.setNote(item.id, $0); if editing == item.id { editing = nil; focused = true } }
                } else {
                    Text(text.isEmpty ? "Empty note" : text).font(.system(size: 13)).foregroundStyle(Theme.text)
                        .padding(12).frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
                        .background(Theme.surface3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            } else if let img = store.image(for: item) {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .frame(width: item.width)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(isOn ? Theme.accent : Theme.line, lineWidth: isOn ? 2 / z : 1))
        .background(GeometryReader { g in
            Color.clear.preference(key: ItemFrames.self, value: [item.id: g.frame(in: .named("board"))])
        })
        .offset(x: item.x + shift.width, y: item.y + shift.height)
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { v in
                if !selected.contains(item.id) { selected = [item.id] }
                moving = CGSize(width: v.translation.width / z, height: v.translation.height / z)
            }
            .onEnded { _ in store.move(selected, by: moving); moving = .zero; focused = true },
                 isEnabled: !shiftDown) // with Shift held the drag falls through to the marquee
        .onTapGesture(count: 2) { if item.text != nil { editing = item.id } }
        .onTapGesture {
            focused = true
            if NSEvent.modifierFlags.contains(.shift) { selected.formSymmetricDifference([item.id]) }
            else { selected = [item.id] }
        }
        .contextMenu {
            let target = isOn ? selected : [item.id]
            Button("Copy") { store.copyItems(target) }
            Button("Duplicate") { selected = store.duplicate(target) }
            if item.text == nil { Button("Extract Palette") { store.extractPalette(item) } }
            else { Button("Edit Note") { editing = item.id } }
            Divider()
            Button("Larger") { store.resize(target, by: 1.25) }
            Button("Smaller") { store.resize(target, by: 0.8) }
            Divider()
            Button("Remove", role: .destructive) { store.remove(target); selected.subtract(target) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Canvas gestures — Shift-drag (or the select tool) draws a marquee; the hand tool pans.

    private var canvasDrag: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("board"))
            .onChanged { v in
                let shift = NSEvent.modifierFlags.contains(.shift)
                if marquee == nil && panStart == nil {
                    focused = true; editing = nil
                    if tool == .hand && !shift { panStart = pan } else { marqueeBase = shift ? selected : [] }
                }
                if let start = panStart {
                    pan = CGSize(width: start.width + v.translation.width, height: start.height + v.translation.height)
                } else {
                    let r = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                                   width: abs(v.translation.width), height: abs(v.translation.height))
                    marquee = r
                    selected = marqueeBase.union(marqueeHits(r, frames))
                }
            }
            .onEnded { _ in marquee = nil; panStart = nil }
    }

    /// Two-finger / wheel scrolling pans without limits; with ⌘ it zooms around the cursor.
    private func watchScroll() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            guard let at = cursor, editing == nil else { return e }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12 // wheel mice report lines, not points
            if e.modifierFlags.contains(.command) {
                let next = clampZoom(zoom * exp(e.scrollingDeltaY * k * 0.005))
                pan = zoomedPan(pan, at: at, from: zoom, to: next)
                zoom = next
            } else {
                pan.width += e.scrollingDeltaX * k
                pan.height += e.scrollingDeltaY * k
            }
            return nil
        }
    }

    /// Back to 100% with the board's top-left item in view, however far you've wandered.
    private func recenter() {
        zoom = 1
        pan = store.items.isEmpty ? .zero
            : CGSize(width: 40 - (store.items.map(\.x).min() ?? 0), height: 40 - (store.items.map(\.y).min() ?? 0))
    }

    // MARK: Toolbar & keys

    private func toolbar(_ size: CGSize) -> some View {
        HStack(spacing: 4) {
            ForEach(BoardTool.allCases, id: \.self) { t in
                icon(t.icon, t.help, on: tool == t) { tool = t }
            }
            divider
            icon("doc.on.clipboard", "Paste (⌘V)") { paste(size) }
            icon("doc.on.doc", "Copy selection (⌘C)") { store.copyItems(selected) }.disabled(selected.isEmpty)
            icon("plus.square.on.square", "Duplicate (⌘D)") { selected = store.duplicate(selected) }.disabled(selected.isEmpty)
            icon("square.grid.3x3", "Tidy into a grid") { store.tidy(selected); pan = .zero; zoom = 1 }.disabled(store.items.isEmpty)
            icon("trash", "Delete selection (⌫)") { deleteSelection() }.disabled(selected.isEmpty)
            divider
            icon("minus", "Zoom out") { zoom = clampZoom(zoom / 1.25) }
            Button("\(Int(z * 100))%") { withAnimation(.easeOut(duration: 0.2)) { recenter() } }
                .buttonStyle(.plain).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.subtext)
                .frame(width: 40).help("Back to your items")
            icon("plus", "Zoom in") { zoom = clampZoom(zoom * 1.25) }
            divider
            Menu {
                Button("Import images or boards…") { store.chooseImport() }
                Button("Export all boards…") { store.chooseExport() }
                Divider()
                Button("Clear board…", role: .destructive) { confirmClear = true }.disabled(store.items.isEmpty)
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 28)
            .accessibilityLabel("Import, export and more")
        }
        .padding(6)
        .glassEffect(.regular, in: Capsule())
    }

    private var divider: some View { Rectangle().fill(Theme.line).frame(width: 1, height: 18).padding(.horizontal, 3) }

    private func icon(_ name: String, _ help: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12)).frame(width: 28, height: 28)
                .foregroundStyle(on ? Theme.onBevel : Theme.text)
                .background(on ? Theme.bevel : .clear, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private func deleteSelection() { store.remove(selected); selected = [] }

    private func paste(_ size: CGSize) {
        selected = []
        store.paste(at: canvasPoint(CGPoint(x: size.width / 2, y: size.height / 2)))
    }

    private func key(_ press: KeyPress, _ size: CGSize) -> KeyPress.Result {
        guard editing == nil else { return .ignored }
        let command = press.modifiers.contains(.command)
        if press.key == .delete || press.key == .deleteForward { deleteSelection(); return .handled }
        if press.key == .escape { selected = []; tool = .select; return .handled }
        switch (command, press.characters.lowercased()) {
        case (true, "c"): store.copyItems(selected)
        case (true, "x"): store.copyItems(selected); deleteSelection()
        case (true, "v"): paste(size)
        case (true, "a"): selected = Set(store.items.map(\.id))
        case (true, "d"): selected = store.duplicate(selected)
        case (false, "v"): tool = .select
        case (false, "h"): tool = .hand
        case (false, "n"): tool = .note
        default: return .ignored
        }
        return .handled
    }

    private func canvasPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - pan.width) / z, y: (p.y - pan.height) / z)
    }

    private func drop(_ providers: [NSItemProvider], at p: CGPoint) -> Bool {
        for (i, pr) in providers.enumerated() {
            let point = CGPoint(x: p.x + CGFloat(i) * 24, y: p.y + CGFloat(i) * 24)
            if pr.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = pr.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, let img = NSImage(contentsOf: url) else { return }
                    DispatchQueue.main.async { store.add(img, at: point) }
                }
            } else {
                pr.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let img = NSImage(data: data) else { return }
                    DispatchQueue.main.async { store.add(img, at: point) }
                }
            }
        }
        return !providers.isEmpty
    }
}

/// The pan that keeps the point under the cursor still while zooming.
func zoomedPan(_ pan: CGSize, at p: CGPoint, from: CGFloat, to: CGFloat) -> CGSize {
    CGSize(width: p.x - (p.x - pan.width) * to / from, height: p.y - (p.y - pan.height) * to / from)
}

func marqueeHits(_ r: CGRect, _ frames: [UUID: CGRect]) -> Set<UUID> {
    Set(frames.filter { $0.value.intersects(r) }.keys)
}

private struct NoteEditor: View {
    @State var text: String
    let done: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Note", text: $text, axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
            .padding(12).frame(minHeight: 60, alignment: .topLeading)
            .background(Theme.surface3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit { done(text) }
            .onDisappear { done(text) }
    }
}
