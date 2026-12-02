import SwiftUI

/// Where "Select & ask" sends the question: on-device, or an agent CLI the user is already signed in to.
/// Ghostly never sees a key or token; the CLI uses its own login.
enum AgentKind: String, CaseIterable {
    case onDevice, claude, codex
    var label: String {
        switch self {
        case .onDevice: "On this Mac"
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }
}

struct Agent {
    var kind: AgentKind

    static var current: Agent {
        Agent(kind: AgentKind(rawValue: UserDefaults.standard.string(forKey: "agentKind") ?? "") ?? .onDevice)
    }

    @MainActor var footer: String {
        kind == .onDevice ? Ask.engine.note : "sends this selection through your \(kind.label) CLI"
    }

    // Apps launched from Finder don't get the shell's PATH, so look where the installers put things.
    static var searchDirs: [String] {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/.npm-global/bin"]
    }

    var executable: URL? {
        Self.searchDirs.map { "\($0)/\(kind.rawValue)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// The screen selection is untrusted text, so the agent runs with no tools, MCP servers, hooks or plugins.
    func arguments(system: String, image: String?, reply: String) -> [String] {
        switch kind {
        case .onDevice: []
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
        if kind == .codex { return Data((system.isEmpty ? text : system + "\n\n" + text).utf8) }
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
        guard let exe = executable else { throw AgentError("Couldn't find the \(kind.rawValue) command. Install \(kind.label) and sign in once in Terminal.") }
        let fm = FileManager.default
        // A private empty folder: no project files for the agent to pick up, and files instead of pipes so nothing deadlocks.
        let dir = fm.temporaryDirectory.appendingPathComponent("ghostly-agent-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let inURL = dir.appendingPathComponent("in"), outURL = dir.appendingPathComponent("out")
        let errURL = dir.appendingPathComponent("err"), replyURL = dir.appendingPathComponent("reply")
        var image: String?
        if kind == .codex, let png {
            let url = dir.appendingPathComponent("selection.png")
            try png.write(to: url)
            image = url.path
        }
        try input(system: system, prompt: prompt, png: png, history: history).write(to: inURL)
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)

        let p = Process()
        p.executableURL = exe
        p.arguments = arguments(system: system, image: image, reply: replyURL.path)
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
        let err = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        throw AgentError("\(kind.label) failed: " + String((err.isEmpty ? out : err).suffix(200)))
    }
}

struct AgentError: LocalizedError {
    let errorDescription: String?
    init(_ m: String) { errorDescription = m }
}

struct AgentSettings: View {
    @State private var kind = Agent.current.kind
    @State private var status = ""
    @State private var email = Login.email

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Answers come from", selection: $kind) {
                ForEach(AgentKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if kind == .onDevice {
                Text("Apple Vision and Apple Intelligence. Nothing you select is uploaded.")
                    .font(.system(size: 11)).foregroundStyle(Theme.subtext)
            } else if let login = Login.configured, email == nil {
                LoginForm(login: login) { email = Login.email }
            } else {
                if let email, Login.configured != nil {
                    HStack {
                        Text("Signed in as \(email)").font(.system(size: 11)).foregroundStyle(Theme.text)
                        Button("Sign out") { UserDefaults.standard.removeObject(forKey: "loginEmail"); self.email = nil }.buttonStyle(BoxButtonStyle())
                    }
                }
                Text(Agent(kind: kind).executable?.path ?? "\(kind.rawValue) isn't installed in any of the usual places.")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.subtext)
                Text("Uses the \(kind.label) sign-in already on this Mac; no API key. What you select and ask goes to its provider, only when you press Ask. The agent gets no tools.")
                    .font(.system(size: 11)).foregroundStyle(Theme.subtext).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Test") { test() }.buttonStyle(BoxButtonStyle(primary: true))
                    Text(status).font(.system(size: 11)).foregroundStyle(Theme.subtext).lineLimit(2)
                }
            }
        }
        .onChange(of: kind) { _, k in
            UserDefaults.standard.set(k.rawValue, forKey: "agentKind")
            status = ""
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
