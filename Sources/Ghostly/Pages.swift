import AppKit
import ServiceManagement
import SwiftUI

// MARK: Ask history

struct HistoryView: View {
    @EnvironmentObject var store: Store
    @State private var selected: UUID?
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: "Ask", italic: "history", sub: "Everything you've asked Ghostly about your screen. Stored on this Mac.") {
                if !store.chats.isEmpty {
                    Button("Clear all") { confirmClear = true }.buttonStyle(BoxButtonStyle())
                }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            if store.chats.isEmpty {
                VStack(spacing: 14) {
                    DotMatrixGhost(step: 3).frame(width: 90, height: 90)
                    (Text("Nothing asked ").font(.system(size: 20, weight: .medium)) + Text("yet.").font(.system(size: 20, design: .serif).italic()))
                        .foregroundStyle(Theme.text)
                    Text("Press \(selectKeyLabel), drag over anything on screen, and ask.")
                        .font(.system(size: 12)).foregroundStyle(Theme.subtext)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    List(store.chats, selection: $selected) { c in
                        HStack(spacing: 10) {
                            thumb(c).frame(width: 44, height: 44).clipped().overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(c.turns.first?.q ?? "—").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                                Text("\(c.date.formatted(.relative(presentation: .named))) · \(c.turns.count) turn\(c.turns.count == 1 ? "" : "s")")
                                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext)
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(c.id)
                        .contextMenu { Button("Delete", role: .destructive) { store.deleteChat(c.id) } }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .frame(width: 280)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    if let c = store.chats.first(where: { $0.id == (selected ?? store.chats.first?.id) }) {
                        ChatDetail(chat: c)
                    }
                }
            }
        }
        .confirmationDialog("Delete all \(store.chats.count) conversations?", isPresented: $confirmClear) {
            Button("Delete All", role: .destructive) { store.clearChats() }
        } message: { Text("Their captured images are deleted too. This can't be undone.") }
    }

    private func thumb(_ c: Chat) -> some View {
        Group {
            if let img = store.chatImage(c) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
            else {
                ZStack {
                    Theme.surface2
                    Image(systemName: "text.quote").font(.system(size: 13)).foregroundStyle(Theme.subtext)
                }
            }
        }
    }
}

private struct ChatDetail: View {
    @EnvironmentObject var store: Store
    let chat: Chat

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let img = store.chatImage(chat) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 260).frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                    HStack(spacing: 6) {
                        Button("Continue chat") { AppDelegate.shared?.continueChat(chat) }
                        Button("+ Moodboard") { store.add(img, at: CGPoint(x: 260, y: 220)) }
                        Button("Palette") { store.addPalette(from: img) }
                        Button("Delete") { store.deleteChat(chat.id) }
                    }
                    .buttonStyle(BoxButtonStyle())
                }
                ForEach(Array(chat.turns.enumerated()), id: \.offset) { _, t in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(t.q).font(.system(size: 14, design: .serif).italic()).foregroundStyle(Theme.subtext)
                        Text(LocalizedStringKey(t.a)).font(.system(size: 13)).foregroundStyle(Theme.text)
                            .lineSpacing(2).textSelection(.enabled)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                }
                Text(chat.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext)
            }
            .padding(24)
        }
    }
}

// MARK: Cursor buddy styles

struct CursorView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var prefs = Prefs.shared
    private let sizes: [(String, Double)] = [("Small", 0.8), ("Medium", 1), ("Large", 1.3)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Cursor", italic: "buddy", sub: "Each buddy brings its own AI persona, aura and workflow across Ghostly.")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
                    ForEach(BuddyStyle.allCases, id: \.self) { s in
                        StyleCard(style: s, glow: s == .blob ? store.current.color : s.auraColor, selected: prefs.style == s) {
                            prefs.style = s
                        }
                    }
                }
                .padding(.horizontal, 28)

                VStack(alignment: .leading, spacing: 12) {
                    SectionLabel("SIZE")
                    HStack(spacing: 6) {
                        ForEach(sizes, id: \.1) { name, v in
                            Button(name) { prefs.size = v }.buttonStyle(BoxButtonStyle(primary: prefs.size == v))
                        }
                    }
                    SectionLabel("BEHAVIOUR").padding(.top, 8)
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Hold \(prefs.grabModifier.label) + click any image to save directly to moodboard", isOn: $prefs.grabOnHoldClick)
                        Toggle("Drop dragged images onto buddy to add to board", isOn: $prefs.dropToFeed)
                        Toggle("React to clipboard (images, colors & Spark copy)", isOn: $prefs.reactToClipboard)
                        Toggle("Shake the cursor to open DropHop", isOn: $prefs.shakeToSummon)
                        Toggle("Hold \(prefs.grabModifier.label) to peek live pixel color & coordinates", isOn: $prefs.peekOnHold)
                        Toggle("Step aside while typing", isOn: $prefs.dodgeWhileTyping)
                        Toggle("Aura mirrors active palette color", isOn: $prefs.paletteAura)
                        Toggle("Fall asleep after 90 seconds without mouse movement", isOn: $prefs.sleepWhenIdle)
                    }
                    .font(.system(size: 13)).foregroundStyle(Theme.text)
                }
                .padding(28)
            }
        }
    }
}

private struct StyleCard: View {
    let style: BuddyStyle
    let glow: Color
    let selected: Bool
    let pick: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    ZStack {
                        Circle().fill(RadialGradient(colors: [glow.opacity(selected ? 0.18 : 0.06), .clear],
                                                     center: .center, startRadius: 2, endRadius: 60))
                        BuddyFigure(style: style, side: 54, look: CGSize(width: sin(t * 0.8), height: cos(t * 0.6) * 0.5),
                                    blink: t.truncatingRemainder(dividingBy: 4.3) < 0.13, phase: reduceMotion ? 0 : t * 3)
                            .offset(y: reduceMotion ? 0 : sin(t * 2.2) * 3)
                    }
                    .frame(maxWidth: .infinity).frame(height: 120)
                }
                .background(Color.black.opacity(0.18))
                Rectangle().fill(Theme.line).frame(height: 1)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(style.title).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.text)
                        Spacer()
                        if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent) }
                    }
                    Text(style.role).font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(0.8).foregroundStyle(Theme.accent)
                    Text(style.blurb).font(.system(size: 11)).foregroundStyle(Theme.subtext).lineLimit(3, reservesSpace: true)
                }
                .padding(12)
            }
            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(selected ? Theme.accent : Theme.line, lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1).foregroundStyle(Theme.subtext)
    }
}

// MARK: Shortcuts

struct ShortcutsView: View {
    @ObservedObject var prefs = Prefs.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Keyboard", italic: "shortcuts", sub: "Global shortcuts work in every app. Click one, then press a new combo with ⌃, ⌥ or ⌘.") {
                    Button("Reset defaults") { prefs.resetHotkeys() }
                        .buttonStyle(BoxButtonStyle())
                }
                VStack(spacing: 0) {
                    ShortcutRow(title: "Summon Ghostly", detail: "Opens the command bubble beside the ghost.", hotkey: $prefs.summon, others: prefs.allHotkeys)
                    Rectangle().fill(Theme.line).frame(height: 1)
                    ShortcutRow(title: "Select & ask", detail: "Dims the screen so you can drag over an area and ask about it.", hotkey: $prefs.select, others: prefs.allHotkeys)
                    ForEach([("Turn Ghostly on / off", "Hides the ghost so nothing follows your cursor; press again to bring it back.", \Prefs.toggle),
                             ("Clipboard to moodboard", "Saves whatever image or text you copied to the open board.", \Prefs.pasteBoard),
                             ("ClipShelf", "Drops your clipboard history from the top of the screen.", \Prefs.clip),
                             ("DropHop", "Shows or hides the file shelf.", \Prefs.drop)], id: \.0) { title, detail, path in
                        Rectangle().fill(Theme.line).frame(height: 1)
                        ShortcutRow(title: title, detail: detail,
                                    hotkey: Binding(get: { prefs[keyPath: path] }, set: { prefs[keyPath: path] = $0 }),
                                    others: prefs.allHotkeys)
                    }
                    Rectangle().fill(Theme.line).frame(height: 1)
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Hold + click to grab image").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                            Text("Hold this key & click (or drag) any image anywhere to send it straight to your current moodboard.")
                                .font(.system(size: 11)).foregroundStyle(Theme.subtext)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            ForEach(GrabModifier.allCases, id: \.self) { m in
                                Button(m.label) { prefs.grabModifier = m }
                                    .buttonStyle(BoxButtonStyle(primary: prefs.grabModifier == m))
                            }
                        }
                    }
                    .padding(16)
                }
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                .padding(.horizontal, 28)

                if let err = prefs.hotkeyError {
                    Label(err, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Color(hex: 0xF3BDEF))
                        .padding(.horizontal, 28).padding(.top, 12)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionLabel("INSIDE THE BUBBLE & CURSOR")
                    ForEach([
                        ("1", "Open current moodboard"),
                        ("2", "Open palette"),
                        ("3", "Pick a color"),
                        ("4", "Select & ask"),
                        ("5", "Measure spacing on screen"),
                        ("↩", "Accept clipboard catch when shown"),
                        ("\(prefs.grabModifier.label) + click", "Grab clicked image directly to moodboard"),
                        ("esc", "Close"),
                    ], id: \.0) { k, v in
                        HStack(spacing: 12) {
                            Text(k).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.text)
                                .frame(minWidth: 26, minHeight: 22).padding(.horizontal, 4).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.lineStrong, lineWidth: 1))
                            Text(v).font(.system(size: 13)).foregroundStyle(Theme.subtext)
                        }
                    }
                }
                .padding(28)
            }
        }
    }
}

private struct ShortcutRow: View {
    let title: String
    let detail: String
    @Binding var hotkey: Hotkey
    let others: [Hotkey]
    @State private var recording = false
    @State private var hint: String?
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                Text(hint ?? detail).font(.system(size: 11)).foregroundStyle(hint == nil ? Theme.subtext : Color(hex: 0xF3BDEF))
            }
            Spacer()
            Button(recording ? "Press keys…" : hotkey.label) { recording ? stop() : start() }
                .buttonStyle(BoxButtonStyle(primary: !recording))
                .frame(minWidth: 110)
        }
        .padding(16)
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true; hint = "Press a combo with ⌃, ⌥ or ⌘ · esc to cancel"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil }
            guard let hk = Hotkey(event: e) else { hint = "Add ⌃, ⌥ or ⌘ so it doesn't fire while you type"; return nil }
            if hk != hotkey && others.contains(hk) { hint = "\(hk.label) is already used by another Ghostly shortcut"; return nil }
            hotkey = hk
            stop()
            return nil
        }
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil; recording = false; hint = nil
    }
}

// MARK: Settings

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var confirmClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Settings", italic: "& storage")
                Group {
                    SectionLabel("GENERAL")
                    card {
                        Toggle("Open Ghostly when you log in", isOn: $launchAtLogin)
                            .onChange(of: launchAtLogin) { _, on in
                                do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister(); loginError = nil }
                                catch { loginError = error.localizedDescription; launchAtLogin = SMAppService.mainApp.status == .enabled }
                            }
                        if let loginError { Text(loginError).font(.system(size: 11)).foregroundStyle(Color(hex: 0xF3BDEF)) }
                    }

                    SectionLabel("AGENT · SELECT & ASK").padding(.top, 22)
                    card { AgentSettings() }

                    SectionLabel("CLIPSHELF & DROPHOP").padding(.top, 22)
                    card { ShelfSettings() }

                    SectionLabel("PERMISSIONS").padding(.top, 22)
                    card {
                        row("Engine", Ask.engine.note)
                        Button("Open Screen Recording settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                        }
                        .buttonStyle(BoxButtonStyle())
                    }

                    SectionLabel("STORAGE").padding(.top, 22)
                    card {
                        row("Boards", plural(store.boards.count, "board") + " · " + plural(store.boards.reduce(0) { $0 + $1.items.count }, "image"))
                        row("History", plural(store.chats.count, "conversation"))
                        row("Swatches", plural(store.swatches.count, "color"))
                        row("Folder", store.dir.path)
                        HStack(spacing: 6) {
                            Button("Export all boards…") { store.chooseExport() }
                            Button("Import…") { store.chooseImport() }
                        }
                        .buttonStyle(BoxButtonStyle())
                        HStack(spacing: 6) {
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.dir]) }
                            Button("Clear ask history") { confirmClear = true }.disabled(store.chats.isEmpty)
                        }
                        .buttonStyle(BoxButtonStyle())
                    }

                    Text("Ghostly \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")")
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext).padding(.top, 22)
                }
                .padding(.horizontal, 28)
            }
            .padding(.bottom, 28)
        }
        .confirmationDialog("Delete all \(store.chats.count) conversations?", isPresented: $confirmClear) {
            Button("Delete All", role: .destructive) { store.clearChats() }
        } message: { Text("This can't be undone.") }
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .font(.system(size: 13)).foregroundStyle(Theme.text)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .padding(.top, 8)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(k).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.subtext).frame(width: 70, alignment: .leading)
            Text(v).font(.system(size: 12)).foregroundStyle(Theme.text).textSelection(.enabled)
        }
    }
}

// MARK: Account

struct AccountView: View {
    @EnvironmentObject var store: Store
    @State private var email = Login.email
    @ObservedObject var prefs = Prefs.shared

    private var initials: String {
        let parts = prefs.name.split(separator: " ").prefix(2).compactMap(\.first)
        return parts.isEmpty ? "G" : String(parts).uppercased()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Your", italic: "account")
                HStack(alignment: .top, spacing: 20) {
                    Text(initials).font(.system(size: 30, weight: .semibold)).foregroundStyle(Theme.text)
                        .frame(width: 84, height: 84).background(Theme.surface3, in: Circle())
                    VStack(alignment: .leading, spacing: 12) {
                        field("NAME", "What should Ghostly call you?", $prefs.name)
                    }
                    .frame(maxWidth: 360)
                }
                .padding(.horizontal, 28)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Sign in").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text)
                    if let login = Login.configured, email == nil {
                        LoginForm(login: login) { email = Login.email; store.flash("Signed in") }
                    } else if let email, Login.configured != nil {
                        HStack {
                            Text("Signed in as \(email)").font(.system(size: 12)).foregroundStyle(Theme.text)
                            Button("Sign out") { UserDefaults.standard.removeObject(forKey: "loginEmail"); self.email = nil }.buttonStyle(BoxButtonStyle())
                        }
                        Button("Connect an agent…") { store.route = .settings }.buttonStyle(BoxButtonStyle(primary: true))
                    } else {
                        Text("This build has no sign-in. Connect an agent under Settings.").font(.system(size: 12)).foregroundStyle(Theme.subtext)
                    }
                    Text("Needed only to connect your own agent. Boards, palette and history stay on this Mac.")
                        .font(.system(size: 11)).foregroundStyle(Theme.subtext).fixedSize(horizontal: false, vertical: true)
                }
                .padding(18).frame(maxWidth: 560, alignment: .leading)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
                .padding(28)
            }
        }
    }

    private func field(_ label: String, _ placeholder: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(label)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(Theme.text)
                .padding(.horizontal, 10).frame(height: 34)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 1))
        }
    }
}

func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }


struct ShelfSettings: View {
    @AppStorage("clipShelfOn") private var clip = true
    @AppStorage("dropHopOn") private var drop = true

    private var delegate: AppDelegate? { AppDelegate.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("ClipShelf: clipboard history (hold ⌥⌘ and it opens at your cursor)", isOn: $clip)
            Toggle("DropHop: shake the cursor, with or without files, to open the shelf", isOn: $drop)
            Text("Changes apply the next time Ghostly opens. Password-manager copies are never recorded; history is stored unencrypted on this Mac.")
                .font(.system(size: 11)).foregroundStyle(Theme.subtext).fixedSize(horizontal: false, vertical: true)
            if let shelf = delegate?.clipShelf {
                Button("Clear clipboard history (keeps pinned)") { shelf.clearUnpinned() }
            }
        }
        .buttonStyle(BoxButtonStyle())
    }
}
