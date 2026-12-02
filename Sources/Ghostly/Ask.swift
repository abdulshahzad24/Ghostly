import AppKit
import FoundationModels
import SwiftUI
import Vision

/// "Ask Ghostly": fully on-device. Apple Vision reads the selection (text, objects, colors);
/// Apple Intelligence's on-device model looks at the image and answers. Nothing leaves the Mac.
@MainActor final class Ask: ObservableObject {
    struct Facts { var text: [String]; var labels: [String]; var colors: [RGB] }

    @Published var image: CGImage?
    @Published var snippet: String?
    @Published var error: String?
    @Published var question = ""
    @Published var lastQuestion = ""
    @Published var answer = ""
    @Published var thinking = false { didSet { onThinkingChanged?(thinking) } }
    @Published var sourceContext: AppContext = .empty
    private var facts: Facts?
    private var session: LanguageModelSession?
    private var sessionStyle: BuddyStyle?
    private var sentImage = false
    private var task: Task<Void, Never>?
    @Published private(set) var chatID = UUID()
    private var agentHistory: [ChatTurn] = []
    private var agentTarget = ""
    weak var store: Store?
    var onThinkingChanged: ((Bool) -> Void)?
    var onNeedLogin: (() -> Void)?

    /// Which brain is available, for the footer and for fallbacks.
    static var engine: (llm: Bool, note: String) {
        let m = SystemLanguageModel.default
        switch m.availability {
        case .available:
            return (true, m.capabilities.contains(.vision) ? "apple intelligence · on-device" : "apple intelligence + vision · on-device")
        case .unavailable(.appleIntelligenceNotEnabled): return (false, "vision only · turn on Apple Intelligence for full answers")
        case .unavailable(.modelNotReady): return (false, "vision only · Apple Intelligence is still downloading")
        case .unavailable(.deviceNotEligible): return (false, "vision only · this Mac can't run Apple Intelligence")
        default: return (false, "vision only · on-device")
        }
    }

    func start(_ img: CGImage, context: AppContext = .empty) {
        reset()
        image = img
        sourceContext = context
        task = Task { facts = await Self.analyze(img) }
    }

    func startText(_ text: String, context: AppContext = .empty) {
        reset()
        snippet = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1200))
        sourceContext = context
    }

    /// Earlier turns of the open conversation, as saved in Ask history.
    var turns: [ChatTurn] { store?.chats.first { $0.id == chatID }?.turns ?? [] }

    /// Continue a saved conversation. It goes to whichever agent is selected now.
    func resume(_ c: Chat) {
        reset()
        chatID = c.id
        image = store?.chatImage(c)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        if image == nil { snippet = "(an earlier text conversation)" }
        else { let img = image!; task = Task { facts = await Self.analyze(img) } }
        agentHistory = c.turns
        agentTarget = Agent.current.target
    }

    /// A fresh on-device session has no memory, so remind it of the last few turns.
    private func instructions(_ persona: String, _ note: String?) -> String {
        let past = turns.suffix(4).map { "User: \($0.q)\nYou: \($0.a)" }.joined(separator: "\n")
        return [persona, note, past.isEmpty ? nil : "Earlier in this chat:\n" + past].compactMap { $0 }.joined(separator: "\n")
    }

    func fail(_ message: String) { reset(); error = message }

    private func reset() {
        task?.cancel()
        image = nil; snippet = nil; error = nil; question = ""; lastQuestion = ""; answer = ""; thinking = false
        sourceContext = .empty; facts = nil; session = nil; sessionStyle = nil; sentImage = false; chatID = UUID(); agentHistory = []
    }

    func ask(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, (image != nil || snippet != nil), !thinking else { return }
        let agent = Agent.current
        if agent.kind != .onDevice && Login.blocked { onNeedLogin?(); return }
        question = ""; lastQuestion = q; answer = ""; thinking = true
        let activeStyle = Prefs.shared.style
        let ctxNote = sourceContext.aiNote
        if agent.kind != .onDevice { askAgent(agent, q, system: [activeStyle.persona, ctxNote].compactMap { $0 }.joined(separator: "\n")); return }

        if let text = snippet, image == nil {
            task = Task {
                let m = SystemLanguageModel.default
                guard case .available = m.availability else {
                    answer = "Copied snippet (\(text.count) chars).\n\n_" + Self.engine.note + "_"
                    thinking = false
                    store?.recordText(chat: chatID, q: q, a: answer)
                    return
                }
                if session == nil || sessionStyle != activeStyle {
                    let setup = self.instructions(activeStyle.persona, ctxNote)
                    session = LanguageModelSession(model: m, instructions: setup)
                    sessionStyle = activeStyle
                }
                do {
                    let stream = session!.streamResponse { q; "Text snippet:\n\"\(text)\"" }
                    for try await snap in stream {
                        if Task.isCancelled { return }
                        answer = snap.content
                    }
                } catch {
                    session = nil; sessionStyle = nil
                    answer = "I couldn't think that one through (\(error.localizedDescription))."
                }
                thinking = false
                store?.recordText(chat: chatID, q: q, a: answer)
            }
            return
        }

        guard let img = image else { thinking = false; return }
        task = Task {
            var found = self.facts
            if found == nil { found = await Self.analyze(img) }
            let facts = found!
            self.facts = facts
            let m = SystemLanguageModel.default
            guard case .available = m.availability else {
                answer = Self.describe(facts, note: Self.engine.note); thinking = false
                store?.record(chat: chatID, image: img, q: q, a: answer); return
            }
            if session == nil || sessionStyle != activeStyle {
                let setup = self.instructions(activeStyle.persona, ctxNote)
                session = LanguageModelSession(model: m, instructions: setup)
                sessionStyle = activeStyle
                sentImage = false
            }
            let notes = Self.notes(facts)
            let withImage = m.capabilities.contains(.vision) && !sentImage
            do {
                let stream = withImage
                    ? session!.streamResponse { q; notes; Attachment(img) }
                    : session!.streamResponse { q; notes }
                sentImage = sentImage || withImage
                for try await snap in stream {
                    if Task.isCancelled { return }
                    answer = snap.content
                }
            } catch {
                session = nil; sessionStyle = nil; sentImage = false // e.g. context window full: start fresh next time
                answer = "I couldn't think that one through (\(error.localizedDescription)).\n\n" + Self.describe(facts, note: "")
            }
            thinking = false
            store?.record(chat: chatID, image: img, q: q, a: answer)
        }
    }

    /// The user's own agent CLI. History restarts if the destination changes, so nothing is replayed elsewhere.
    private func askAgent(_ agent: Agent, _ q: String, system: String) {
        let target = agent.target
        if target != agentTarget { agentHistory = []; agentTarget = target }
        let img = image, text = snippet
        task = Task {
            let png = img.flatMap { downsampled(cgImage: $0, maxSide: 1568)?.representation(using: .png, properties: [:]) }
            var prompt = text.map { q + "\n\nText snippet:\n\"" + $0 + "\"" } ?? q
            // A custom command with no {image} slot gets what Vision read from the selection instead.
            if let img, !agent.takesImage { prompt += "\n\n" + Self.notes(await Self.analyze(img)) }
            var failed = false
            var reply: String
            do { reply = try await agent.send(system: system, prompt: prompt, png: png, history: agentHistory) }
            catch { reply = "Couldn't reach your agent: \(error.localizedDescription)"; failed = true }
            if Task.isCancelled { return }
            answer = reply
            if !failed { agentHistory.append(ChatTurn(q: prompt, a: reply)) }
            thinking = false
            if let img { store?.record(chat: chatID, image: img, q: q, a: reply) }
            else { store?.recordText(chat: chatID, q: q, a: reply) }
        }
    }

    // MARK: Vision

    nonisolated static func analyze(_ img: CGImage) async -> Facts {
        var textReq = RecognizeTextRequest()
        textReq.recognitionLevel = .accurate
        let lines = ((try? await textReq.perform(on: img)) ?? []).compactMap { $0.topCandidates(1).first?.string }
        let labels = ((try? await ClassifyImageRequest().perform(on: img)) ?? [])
            .filter { $0.confidence > 0.3 }.prefix(5).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        let colors = dominantColors(of: NSImage(cgImage: img, size: .zero))
        return Facts(text: lines, labels: Array(labels), colors: colors)
    }

    static func notes(_ f: Facts) -> String {
        var s = "On-device Vision notes about the selection:"
        if !f.labels.isEmpty { s += "\n- looks like: " + f.labels.joined(separator: ", ") }
        if !f.text.isEmpty { s += "\n- text it contains: \"" + f.text.prefix(30).joined(separator: " / ").prefix(800) + "\"" }
        if !f.colors.isEmpty { s += "\n- dominant colors: " + f.colors.map(\.hex).joined(separator: ", ") }
        return s
    }

    /// Plain answer when the language model isn't available.
    static func describe(_ f: Facts, note: String) -> String {
        var s = "Here's what I can see:"
        if !f.labels.isEmpty { s += "\n• **Looks like:** " + f.labels.joined(separator: ", ") }
        if !f.text.isEmpty { s += "\n• **Text:** " + f.text.prefix(12).joined(separator: " ") }
        if !f.colors.isEmpty { s += "\n• **Colors:** " + f.colors.map(\.hex).joined(separator: "  ") }
        if f.labels.isEmpty && f.text.isEmpty && f.colors.isEmpty { s = "I couldn't make anything out in that area." }
        if !note.isEmpty { s += "\n\n_" + note + "_" }
        return s
    }
}

// MARK: Result panel

struct ResultView: View {
    @ObservedObject var ask: Ask
    @ObservedObject var prefs = Prefs.shared
    @EnvironmentObject var store: Store
    let close: () -> Void
    @FocusState private var focused: Bool

    private var chips: [String] {
        AppContext.smartChips(for: prefs.style, category: ask.sourceContext.category, isText: ask.image == nil && ask.snippet != nil)
    }

    /// Before the first question: the selection and a few starters.
    @ViewBuilder private var opening: some View {
        if let img = ask.image {
            preview(img, height: 150)
            HStack(spacing: 6) {
                Button("+ Moodboard") { store.addQuick(NSImage(cgImage: img, size: .zero)) }
                Button("Palette") { store.addPalette(from: NSImage(cgImage: img, size: .zero)) }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([NSImage(cgImage: img, size: .zero)])
                    store.lastOwnPasteboardChange = NSPasteboard.general.changeCount
                    store.flash("Copied")
                }
            }
            .buttonStyle(BoxButtonStyle())
            .padding(.horizontal, 12)
        } else if let snippet = ask.snippet {
            Text(snippet)
                .font(.system(size: 12)).foregroundStyle(Theme.subtext)
                .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(12)
        }
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(chips, id: \.self) { c in
                Button { ask.ask(c) } label: {
                    Text(c).font(.system(size: 11)).foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, minHeight: 28).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .background(Theme.surface2, in: Capsule())
            }
        }
        .padding(.horizontal, 12).padding(.top, 12)
    }

    private func preview(_ img: CGImage, height: CGFloat) -> some View {
        Image(decorative: img, scale: 2)
            .resizable().aspectRatio(contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12).padding(.bottom, 8)
    }

    /// The whole conversation, scrollable, following the newest message.
    private var transcript: some View {
        VStack(spacing: 0) {
            if let img = ask.image { preview(img, height: 56) }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(ask.turns.enumerated()), id: \.offset) { _, t in
                        question(t.q)
                        reply(t.a)
                    }
                    if ask.thinking {
                        question(ask.lastQuestion)
                        if ask.answer.isEmpty { ThinkingGhost() } else { reply(ask.answer) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 300)
        }
    }

    private func question(_ q: String) -> some View {
        Text(q).font(.system(size: 12)).foregroundStyle(Theme.text)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Theme.surface3, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func reply(_ a: String) -> some View {
        Text(LocalizedStringKey(a)).font(.system(size: 13)).foregroundStyle(Theme.text)
            .lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BuddyFigure(style: prefs.style, side: 13).frame(width: 15, height: 15)
                Text("\(prefs.style.title.lowercased()) · \(prefs.style.role.lowercased())")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.subtext)
                Spacer()
                if !store.chats.isEmpty {
                    Menu {
                        ForEach(store.chats.prefix(12)) { c in
                            Button(String((c.turns.first?.q ?? "Chat").prefix(40))) { ask.resume(c) }
                        }
                    } label: { Image(systemName: "clock.arrow.circlepath").font(.system(size: 11)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Chat history").accessibilityLabel("Chat history")
                }
                if let img = ask.image {
                    Text("\(img.width) × \(img.height)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext)
                } else if let name = ask.sourceContext.name {
                    Text(name).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.subtext).lineLimit(1)
                }
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.subtext).help("Close (esc)")
            }
            .padding(.horizontal, 14).frame(height: 40)

            if let err = ask.error {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(Text("I can't ").font(.system(size: 20, weight: .medium)))\(Text("see yet.").font(.system(size: 20, design: .serif).italic()))")
                        .tracking(-0.5).foregroundStyle(Theme.text)
                    Text(err).font(.system(size: 12)).foregroundStyle(Theme.subtext).fixedSize(horizontal: false, vertical: true)
                    Button("Open Privacy Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    .buttonStyle(BoxButtonStyle(primary: true))
                }
                .padding(14)
            } else if ask.image != nil || ask.snippet != nil {
                if ask.turns.isEmpty && !ask.thinking { opening } else { transcript }

                HStack(spacing: 8) {
                    TextField(ask.turns.isEmpty ? "Ask \(prefs.style.title) about this…" : "Ask a follow-up…", text: $ask.question)
                        .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
                        .focused($focused)
                        .onSubmit { ask.ask(ask.question) }
                    Button("Ask") { ask.ask(ask.question) }
                        .buttonStyle(BoxButtonStyle(primary: true))
                        .disabled(ask.thinking)
                }
                .padding(.leading, 16).padding(.trailing, 5).frame(height: 42)
                .background(Theme.surface2, in: Capsule())
                .overlay(Capsule().stroke(focused ? Theme.lineStrong : Theme.line, lineWidth: 1))
                .padding(12)

                HStack {
                    Text(Agent.current.footer).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.subtext)
                    Spacer()
                    if let name = ask.sourceContext.name, ask.image != nil {
                        Text(name).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.subtext)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 10)
            }
        }
        .frame(width: 360)
        .background(alignment: .leading) {
            // Soft light along the edge while an answer is on its way.
            Capsule().fill(.white.opacity(ask.thinking ? 0.18 : 0)).frame(width: 18).blur(radius: 16).padding(.vertical, 40)
                .animation(.easeInOut(duration: 0.4), value: ask.thinking)
        }
        .glassPanel(24)
        .environment(\.colorScheme, .dark)
        .onExitCommand(perform: close)
        .onAppear { focused = true }
    }
}
