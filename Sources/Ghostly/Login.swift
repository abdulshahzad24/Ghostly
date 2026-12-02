import SwiftUI

/// Email-code sign-in (Supabase Auth, mail sent through the SMTP set up in the Supabase dashboard).
/// It gates the Claude Code / Codex option only; each CLI still uses its own sign-in.
// shortcut: the gate is client-side and keeps no token, so a user banned in Supabase stays signed in; verify a session on a server if access ever costs money.
struct Login {
    var url: URL
    var anonKey: String // public by design; never the service_role key

    /// nil when the build has no Supabase project, in which case no sign-in is asked for.
    static var configured: Login? {
        let info = Bundle.main.infoDictionary
        return Login(url: info?["SupabaseURL"] as? String ?? "", anonKey: info?["SupabaseAnonKey"] as? String ?? "")
    }

    init?(url: String, anonKey: String) {
        guard let u = URL(string: url), u.scheme == "https", u.host() != nil, !anonKey.isEmpty else { return nil }
        self.url = u
        self.anonKey = anonKey
    }

    static var email: String? { UserDefaults.standard.string(forKey: "loginEmail") }
    static var blocked: Bool { configured != nil && email == nil }

    func request(_ path: String, body: [String: Any]) throws -> URLRequest {
        var r = URLRequest(url: url.appending(path: "auth/v1/" + path))
        r.httpMethod = "POST"
        r.timeoutInterval = 30
        r.setValue(anonKey, forHTTPHeaderField: "apikey")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    private func post(_ path: String, _ body: [String: Any]) async throws {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request(path, body: body))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            if code == 429 { throw AgentError("Too many codes requested. Wait a minute and try again.") }
            throw AgentError(json?["msg"] as? String ?? json?["error_description"] as? String ?? "Sign-in failed (HTTP \(code)).")
        }
    }

    func sendCode(to email: String) async throws { try await post("otp", ["email": email, "create_user": true]) }

    func verify(email: String, code: String) async throws {
        try await post("verify", ["type": "email", "email": email, "token": code])
        UserDefaults.standard.set(email, forKey: "loginEmail")
    }
}

struct LoginForm: View {
    let login: Login
    let done: () -> Void
    @State private var email = ""
    @State private var code = ""
    @State private var sent = false
    @State private var busy = false
    @State private var status = ""

    private var address: String { email.trimmingCharacters(in: .whitespaces).lowercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sign in with your email to use your own agent. We'll send a code; your address is stored with our sign-in provider.")
                .font(.system(size: 11)).foregroundStyle(Theme.subtext).fixedSize(horizontal: false, vertical: true)
            if sent {
                Text("Code sent to \(address)").font(.system(size: 11)).foregroundStyle(Theme.text)
                HStack {
                    TextField("Code from the email", text: $code).textFieldStyle(.roundedBorder).onSubmit(verify)
                    Button("Sign in", action: verify).buttonStyle(BoxButtonStyle(primary: true)).disabled(busy || code.isEmpty)
                    Button("Change email") { sent = false; code = ""; status = "" }.buttonStyle(BoxButtonStyle())
                }
            } else {
                HStack {
                    TextField("you@example.com", text: $email).textFieldStyle(.roundedBorder).textContentType(.emailAddress).onSubmit(send)
                    Button("Send code", action: send).buttonStyle(BoxButtonStyle(primary: true)).disabled(busy || !address.contains("@"))
                }
            }
            if !status.isEmpty { Text(status).font(.system(size: 11)).foregroundStyle(Theme.subtext) }
        }
    }

    private func send() {
        guard address.contains("@") else { return }
        run { try await login.sendCode(to: address); sent = true }
    }

    private func verify() {
        run { try await login.verify(email: address, code: code.trimmingCharacters(in: .whitespaces)); done() }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; status = "…"
        Task { @MainActor in
            do { try await work(); status = "" } catch { status = error.localizedDescription }
            busy = false
        }
    }
}
