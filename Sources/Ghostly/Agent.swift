import SwiftUI

/// Where "Select & ask" sends the question: on-device, or an agent CLI the user is already signed in to.
/// Ghostly never sees a key or token; the CLI uses its own login.
enum AgentKind: String, CaseIterable {
    case onDevice, claude, codex, custom
    var label: String {
        switch self {
        case .onDevice: "On this Mac"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .custom: "Custom CLI"
        }
    }
}

struct Agent {
    var kind: AgentKind
    /// The user's own command line, used by `.custom`. Run directly, never through a shell.
    var command = UserDefaults.standard.string(forKey: "agentCommand") ?? ""

    static var current: Agent {
        Agent(kind: AgentKind(rawValue: UserDefaults.standard.string(forKey: "agentKind") ?? "") ?? .onDevice)
    }

    @MainActor var footer: String {
        switch kind {
        case .onDevice: Ask.engine.note
        case .custom: "sends this selection through your custom command"
        default: "sends this selection through your \(kind.label) CLI"
        }
    }

    // Apps launched from Finder don't get the shell's PATH, so look where the installers put things.
    static var searchDirs: [String] {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/.npm-global/bin"]
    }

    var target: String { kind == .custom ? "custom " + command : kind.rawValue }
    var takesImage: Bool { kind != .custom || command.contains("{image}") }

    /// Splits on spaces; single or double quotes keep a part together.
    static func words(_ line: String) -> [String] {
        var out: [String] = [], word = "", quote: Character?, started = false
        for c in line {
            if let q = quote { if c == q { quote = nil } else { word.append(c) } }
            else if c == "\"" || c == "'" { quote = c; started = true }
            else if c.isWhitespace { if started { out.append(word); word = ""; started = false } }
            else { word.append(c); started = true }
        }
        if started { out.append(word) }
        return out
    }

    /// Fills `{prompt}` and `{image}`. With no image, the slot and the flag before it are dropped.
    func customArguments(prompt: String, image: String?) -> [String] {
        var out: [String] = []
        for w in Self.words(command).dropFirst() {
            if w.contains("{image}"), image == nil {
                if w == "{image}", out.last?.hasPrefix("-") == true { out.removeLast() }
                continue
            }
            // image first, so a "{image}" typed in the prompt stays literal
            out.append(w.replacingOccurrences(of: "{image}", with: image ?? "").replacingOccurrences(of: "{prompt}", with: prompt))
        }
        return out
    }

    var executable: URL? {
        var name = kind.rawValue
        if kind == .custom {
            guard let first = Self.words(command).first else { return nil }
            name = (first as NSString).expandingTildeInPath
            if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name) : nil }
        }
        return (Self.searchDirs + (kind == .custom ? ["/usr/bin", "/bin"] : [])).map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// The screen selection is untrusted text, so the agent runs with no tools, MCP servers, hooks or plugins.
    func arguments(system: String, image: String?, reply: String) -> [String] {
        switch kind {
        case .onDevice, .custom: []
        case .claude:
            ["-p", "--safe-mode", "--tools", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
             "--system-prompt", system.isEmpty ? "Answer briefly." : system,
             "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        case .codex:
            ["exec", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--color", "never"]
                + ["shell_tool", "unified_exec", "view_image", "apps", "plugins", "browser_use", "computer_use", "image_generation", "multi_agent"]
                    .flatMap { ["--disable", $0] }
                + (image.map { ["-i", $0] } ?? [])
                + ["-o", reply, "-"]
        }
    }

    func input(system: String, prompt: String, png: Data?, history: [ChatTurn]) throws -> Data {
        let past = history.map { "User: \($0.q)\nYou: \($0.a)" }.joined(separator: "\n")
        let text = past.isEmpty ? prompt : "Earlier in this chat:\n\(past)\n\nNow: \(prompt)"
        if kind == .codex || kind == .custom { return Data((system.isEmpty ? text : system + "\n\n" + text).utf8) }
        var content: [[String: Any]] = []
        if let png { content.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]]) }
        content.append(["type": "text", "text": text])
        return try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": content]]) + Data("\n".utf8)
    }

    /// Claude's stream-json output: the final line of type "result" holds the answer.
    static func claudeResult(_ out: String) -> (text: String, failed: Bool)? {
        for line in out.split(separator: "\n").reversed() {
            if let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], j["type"] as? String == "result",
               let text = j["result"] as? String {
                return (text, j["is_error"] as? Bool ?? false)
            }
        }
        return nil
    }

    func send(system: String, prompt: String, png: Data?, history: [ChatTurn]) async throws -> String {
        // Gate here so no caller can reach the CLI without signing in.
        if Login.blocked { throw AgentError("Sign in under Ghostly → Settings → Agent first.") }
        guard let exe = executable else {
            throw AgentError(kind == .custom ? "Couldn't find your custom command. Check it under Settings → Agent."
                             : "Couldn't find the \(kind.rawValue) command. Install \(kind.label) and sign in once in Terminal.")
        }
        let fm = FileManager.default
        // A private empty folder: no project files for the agent to pick up, and files instead of pipes so nothing deadlocks.
        let dir = fm.temporaryDirectory.appendingPathComponent("ghostly-agent-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let inURL = dir.appendingPathComponent("in"), outURL = dir.appendingPathComponent("out")
        let errURL = dir.appendingPathComponent("err"), replyURL = dir.appendingPathComponent("reply")
        var image: String?
        if kind == .codex || kind == .custom, takesImage, let png {
            let url = dir.appendingPathComponent("selection.png")
            try png.write(to: url)
            image = url.path
        }
        let stdin = try input(system: system, prompt: prompt, png: png, history: history)
        let inArguments = kind == .custom && command.contains("{prompt}")
        try (inArguments ? Data() : stdin).write(to: inURL)
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)

        let p = Process()
        p.executableURL = exe
        p.arguments = kind == .custom
            ? customArguments(prompt: String(decoding: stdin, as: UTF8.self), image: image)
            : arguments(system: system, image: image, reply: replyURL.path)
        p.currentDirectoryURL = dir
        // A clean environment: stray API-key variables can't override the CLI's own sign-in.
        p.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
                         "PATH": (Self.searchDirs + ["/usr/bin", "/bin"]).joined(separator: ":")]
        p.standardInput = try FileHandle(forReadingFrom: inURL)
        p.standardOutput = try FileHandle(forWritingTo: outURL)
        p.standardError = try FileHandle(forWritingTo: errURL)
        try p.run()
        let deadline = Date().addingTimeInterval(120)
        while p.isRunning {
            if Task.isCancelled || Date() > deadline {
                p.terminate()
                throw Task.isCancelled ? CancellationError() : AgentError("\(kind.label) took too long.") as Error
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        let out = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        if kind == .claude, let r = Self.claudeResult(out) {
            if r.failed { throw AgentError(String(r.text.prefix(200))) }
            return r.text
        }
        if kind == .codex, p.terminationStatus == 0,
           let text = try? String(contentsOf: replyURL, encoding: .utf8), !text.isEmpty { return text }
        let answer = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .custom, p.terminationStatus == 0, !answer.isEmpty { return answer }
        let err = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        throw AgentError("\(kind.label) failed: " + String((err.isEmpty ? out : err).suffix(200)))
    }
}

struct AgentError: LocalizedError {
    let errorDescription: String?
    init(_ m: String) { errorDescription = m }
}

struct AgentSettings: View {
    @EnvironmentObject var store: Store
    @AppStorage("agentCommand") private var command = ""
    @State private var kind = Agent.current.kind
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Answers come from", selection: $kind) {
                ForEach(AgentKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if kind == .onDevice {
                Text("Apple Vision and Apple Intelligence. Nothing you select is uploaded.")
                    .font(.system(size: 11)).foregroundStyle(Theme.subtext)
            } else if Login.blocked {
                Text("Sign in to connect an agent.").font(.system(size: 11)).foregroundStyle(Theme.subtext)
                Button("Sign in…") { store.route = .account }.buttonStyle(BoxButtonStyle(primary: true))
            } else {
                if let email = Login.email, Login.configured != nil {
                    HStack {
                        Text("Signed in as \(email)").font(.system(size: 11)).foregroundStyle(Theme.text)
                        Button("Sign out") { UserDefaults.standard.removeObject(forKey: "loginEmail"); status = ""; store.route = .account }.buttonStyle(BoxButtonStyle())
                    }
                }
                if kind == .custom {
                    TextField("e.g. ollama run llama3.2", text: $command).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    Text("Your question goes to the command's input, or replaces {prompt}. {image} is replaced with the selection's file path; without it, only the text read from the selection is sent. The reply is whatever the command prints.")
                        .font(.system(size: 11)).foregroundStyle(Theme.subtext).fixedSize(horizontal: false, vertical: true)
                    Text("Ghostly can't turn off a custom command's tools. Text on your screen could trick an agent into acting, so use one that can't run commands or change files.")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                }
                Text(Agent(kind: kind, command: command).executable?.path ?? (kind == .custom ? "Command not found yet." : "\(kind.rawValue) isn't installed in any of the usual places."))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.subtext)
                if kind != .custom {
                    Text("Uses the \(kind.label) sign-in already on this Mac; no API key. What you select and ask goes to its provider, only when you press Ask. The agent gets no tools.")
                        .font(.system(size: 11)).foregroundStyle(Theme.subtext).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Test") { test() }.buttonStyle(BoxButtonStyle(primary: true))
                    Text(status).font(.system(size: 11)).foregroundStyle(Theme.subtext).lineLimit(2)
                }
            }
        }
        .onChange(of: kind) { _, k in
            UserDefaults.standard.set(k.rawValue, forKey: "agentKind")
            status = ""
            if k != .onDevice && Login.blocked { store.route = .account }
        }
    }

    private func test() {
        status = "Asking…"
        Task { @MainActor in
            do { status = "Connected: " + String(try await Agent.current.send(system: "Reply briefly.", prompt: "Say ok.", png: nil, history: []).prefix(40)) }
            catch { status = error.localizedDescription }
        }
    }
}
