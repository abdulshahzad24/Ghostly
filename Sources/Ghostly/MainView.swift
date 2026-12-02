import AppKit
import SwiftUI

/// Bold page title with a quiet subtitle.
struct PageHeader<Trailing: View>: View {
    let title: String
    var italic = ""
    var sub: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text([title, italic].filter { !$0.isEmpty }.joined(separator: " "))
                    .font(.system(size: 26, weight: .bold)).tracking(-0.4).foregroundStyle(Theme.text).lineLimit(1)
                if let sub { Text(sub).font(.system(size: 12)).foregroundStyle(Theme.subtext) }
            }
            Spacer(minLength: 16)
            trailing()
        }
        .padding(.horizontal, 28).padding(.top, 40).padding(.bottom, 18)
    }
}

extension PageHeader where Trailing == EmptyView {
    init(title: String, italic: String = "", sub: String? = nil) {
        self.init(title: title, italic: italic, sub: sub) { EmptyView() }
    }
}

struct MainView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var prefs = Prefs.shared
    @State private var renaming: Board?
    @State private var newName = ""

    private var selection: Binding<Route?> {
        Binding(get: { store.route }, set: { r in
            guard let r else { return }
            if case .board(let id) = r { store.boardID = id }
            store.route = r
        })
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 224)
            let inset = RoundedRectangle(cornerRadius: 16, style: .continuous)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.white.opacity(0.035))
                .clipShape(inset)
                .overlay(inset.stroke(Theme.line, lineWidth: 1))
                .padding([.top, .bottom, .trailing], 8)
        }
        .ignoresSafeArea()
        .background(Color.black.opacity(0.62).ignoresSafeArea())
        .background(Glass().ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .tint(Theme.accent)
        .overlay(alignment: .top) {
            if let t = store.toast {
                Text(t).font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 12).frame(height: 28)
                    .foregroundStyle(Theme.onBevel).background(Theme.bevel, in: Capsule())
                    .padding(.top, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toast)
        .alert("Rename board", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let b = renaming { store.renameBoard(b.id, to: newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                BuddyFigure(style: prefs.style, side: 20).frame(width: 30, height: 30)
                    .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(prefs.name.isEmpty ? "Ghostly" : prefs.name).font(.system(size: 14, weight: .semibold))
            }
            .padding(.horizontal, 12).padding(.top, 48).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row("Ask history", "text.bubble", .history)
                    row("Palette", "swatchpalette", .palette)
                    HStack {
                        Text("Moodboards").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button { store.newBoard() } label: { Image(systemName: "plus").frame(width: 24, height: 24).contentShape(Rectangle()) }
                            .buttonStyle(.plain).accessibilityLabel("New board").help("New board")
                    }
                    .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 4)
                    ForEach(store.boards) { b in
                        row(b.name, "square.grid.2x2", .board(b.id))
                            .contextMenu {
                                Button("Rename…") { newName = b.name; renaming = b }
                                Button("Delete Board", role: .destructive) { store.deleteBoard(b.id) }
                                    .disabled(store.boards.count < 2)
                            }
                    }
                    Text("Ghostly").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 4)
                    row("Cursor", "cursorarrow.rays", .cursor)
                    row("Shortcuts", "command", .shortcuts)
                    row("Settings", "gearshape", .settings)
                    row("Account", "person.crop.square", .account)
                }
            }
            Text("\(hotKeyLabel) summon · \(selectKeyLabel) ask")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext).padding(12)
        }
        .padding(.horizontal, 8)
        .foregroundStyle(Theme.text)
    }

    private func row(_ title: String, _ icon: String, _ route: Route) -> some View {
        let on = store.route == route
        return Button { selection.wrappedValue = route } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12).frame(height: 32)
            .background(on ? Theme.surface3 : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var detail: some View {
        switch store.route {
        case .board:
            VStack(spacing: 0) {
                let words = store.currentBoard.name.split(separator: " ")
                PageHeader(title: words.dropLast().joined(separator: " "), italic: String(words.last ?? ""),
                           sub: "\(store.items.count) image\(store.items.count == 1 ? "" : "s") · drop, paste or capture anything") {
                    Button("Rename") { newName = store.currentBoard.name; renaming = store.currentBoard }
                        .buttonStyle(BoxButtonStyle())
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                MoodboardView().id(store.boardID)
            }
        case .palette:
            VStack(spacing: 0) {
                PageHeader(title: "Color", italic: "palette", sub: "Sample any pixel on screen, or pull colors from your boards.")
                PaletteView()
            }
        case .history: HistoryView()
        case .cursor: CursorView()
        case .shortcuts: ShortcutsView()
        case .settings: SettingsView()
        case .account: AccountView()
        }
    }
}
