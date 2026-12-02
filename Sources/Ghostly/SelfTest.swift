import AppKit
import ClipShelfKit

/// Asserts for the agent connector, the data-loss guard and export/import. Runs against a throwaway folder.
func featureSelfTest() {
    let claude = Agent(kind: .claude), codex = Agent(kind: .codex)
    let args = claude.arguments(system: "s", image: nil, reply: "r")
    precondition(args[args.firstIndex(of: "--tools")! + 1] == "" && args.contains("--strict-mcp-config"), "claude must get no tools")
    precondition(codex.arguments(system: "", image: "i.png", reply: "r").joined(separator: " ").contains("--sandbox read-only"))
    precondition(codex.arguments(system: "", image: nil, reply: "r").contains("shell_tool"))
    precondition(String(data: try! claude.input(system: "", prompt: "q", png: Data([1]), history: []), encoding: .utf8)!.contains("base64"))
    precondition(Agent.claudeResult("noise\n{\"type\":\"result\",\"result\":\"hi\"}\n")?.text == "hi")

    let custom = Agent(kind: .custom, command: "/bin/cat -i {image} --say \"two words\" {prompt}")
    precondition(custom.executable?.path == "/bin/cat" && custom.takesImage && custom.target != Agent(kind: .custom, command: "x").target)
    precondition(custom.customArguments(prompt: "a; rm {image}", image: "p.png") == ["-i", "p.png", "--say", "two words", "a; rm {image}"])
    precondition(custom.customArguments(prompt: "q", image: nil) == ["--say", "two words", "q"])
    precondition(Agent(kind: .custom, command: "  ").executable == nil)

    // A real run through the custom path (the unbundled test binary has no sign-in configured).
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let reply = try? await Agent(kind: .custom, command: "/bin/cat").send(system: "s", prompt: "ping", png: nil, history: [])
        precondition(reply == "s\n\nping", "custom command must get the question on stdin")
        done.signal()
    }
    precondition(done.wait(timeout: .now() + 20) == .success, "custom command run hung")

    clipShelfSelfCheck()
    var hold = HoldDetector()
    precondition(hold.feed(down: true, sinceKey: 9, time: 0) == nil && hold.feed(down: true, sinceKey: 9, time: 0.4) == true)
    precondition(hold.feed(down: false, sinceKey: 9, time: 0.5) == false)
    precondition(hold.feed(down: true, sinceKey: 9, time: 1) == nil && hold.feed(down: true, sinceKey: 0.1, time: 1.2) == nil)
    precondition(hold.feed(down: true, sinceKey: 9, time: 2) == nil, "a typed shortcut must not open the shelf")

    precondition(zoomedPan(.zero, at: CGPoint(x: 100, y: 50), from: 1, to: 2) == CGSize(width: -100, height: -50))
    precondition(Login(url: "http://x.supabase.co", anonKey: "k") == nil && Login(url: "https://x.supabase.co", anonKey: "") == nil)
    let otp = try! Login(url: "https://x.supabase.co", anonKey: "k")!.request("otp", body: ["email": "a@b.c"])
    precondition(otp.url?.absoluteString == "https://x.supabase.co/auth/v1/otp" && otp.value(forHTTPHeaderField: "apikey") == "k")

    precondition(isPlainFileName("a.png") && !isPlainFileName("../a.png") && !isPlainFileName("a/b") && !isPlainFileName("") && !isPlainFileName(".x"))
    let frames = [UUID(): CGRect(x: 0, y: 0, width: 10, height: 10), UUID(): CGRect(x: 50, y: 50, width: 10, height: 10)]
    precondition(marqueeHits(CGRect(x: 5, y: 5, width: 20, height: 20), frames).count == 1)

    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("ghostly-selftest-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: tmp) }
    let savedBoard = UserDefaults.standard.string(forKey: "boardID")
    defer { UserDefaults.standard.set(savedBoard, forKey: "boardID") }
    let store = Store(directory: tmp.appendingPathComponent("data"))
    let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    let image = store.imageDir.appendingPathComponent("one.png")
    try! png.write(to: image)
    store.items = [BoardItem(file: "one.png", x: 0, y: 0, width: 100)]
    let note = store.addNote("hello", at: .zero)

    store.recordText(chat: UUID(), q: "q", a: "a")
    store.clearChats() // used to delete the whole images folder
    precondition(fm.fileExists(atPath: image.path), "text chat delete must keep images")
    store.remove([note])
    precondition(fm.fileExists(atPath: image.path), "note delete must keep images")
    store.addNote("hello", at: .zero)

    let copies = store.duplicate([store.items[0].id])
    precondition(copies.count == 1 && store.items.count == 3)
    store.remove(copies)
    precondition(fm.fileExists(atPath: image.path) && store.items.count == 2)

    let out = try! store.exportBoards(to: tmp)
    precondition(try! store.importArchive(at: out) == 1)
    let imported = store.boards.last!
    precondition(imported.items.count == 2 && imported.items.contains { $0.text == "hello" } && imported.items.contains { !$0.file.isEmpty && $0.file != "one.png" })
}
