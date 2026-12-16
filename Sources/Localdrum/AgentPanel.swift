import AppKit
import LocaldrumKit
import SwiftTerm
import SwiftUI

// The agent beside you: your own Claude Code or Codex, the real CLI in a terminal view (as in localcut), working
// in the library folder. It reads and changes things through the `localdrum` command and the localdrum skill;
// what "here" means comes from .app/context.json, which the app keeps current. Nothing is re-implemented.

enum AgentKind: String, CaseIterable, Identifiable, Codable {
    case claude, codex
    var id: String { rawValue }
    var name: String { self == .claude ? "Claude Code" : "Codex" }
    var short: String { self == .claude ? "Claude" : "Codex" }
    var binary: String { self == .claude ? "claude" : "codex" }
    var install: String { self == .claude ? "curl -fsSL https://claude.ai/install.sh | bash" : "npm install -g @openai/codex" }
    var site: URL {
        URL(string: self == .claude ? "https://docs.anthropic.com/en/docs/claude-code" : "https://developers.openai.com/codex/cli")!
    }
}

enum Shell {
    /// The user's login-shell PATH — GUI apps start with a minimal PATH that lacks Homebrew, ~/.local/bin, etc.
    static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lic", "printf %s \"$PATH\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        if (try? p.run()) != nil {
            p.waitUntilExit()
            let path = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if !path.isEmpty { env["PATH"] = path }
        }
        let home = NSHomeDirectory()
        env["PATH"] = [env["PATH"] ?? "", "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            .filter { !$0.isEmpty }.joined(separator: ":")
        return env
    }()

    /// The `localdrum` command: the one inside this app, else on PATH.
    static var localdrum: String {
        if let b = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "localdrum"),
           FileManager.default.isExecutableFile(atPath: b.path) { return b.path }
        let c = "\(NSHomeDirectory())/.local/bin/localdrum"
        return FileManager.default.isExecutableFile(atPath: c) ? c : "localdrum"
    }
}

/// Which agents are installed, and which one you work with.
@MainActor
final class Agents: ObservableObject {
    @Published private(set) var installed: Set<AgentKind> = []
    @Published private(set) var checked = false
    @Published var chosen: AgentKind? {
        didSet { UserDefaults.standard.set(chosen?.rawValue, forKey: "agent") }
    }

    init() { chosen = UserDefaults.standard.string(forKey: "agent").flatMap(AgentKind.init(rawValue:)) }

    func detect() async {
        let found = await Task.detached(priority: .userInitiated) { () -> Set<AgentKind> in
            var s = Set<AgentKind>()
            let path = (Shell.environment["PATH"] ?? "").split(separator: ":").map(String.init)
                + ["\(NSHomeDirectory())/.local/bin", "\(NSHomeDirectory())/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
            for a in AgentKind.allCases where path.contains(where: { FileManager.default.isExecutableFile(atPath: "\($0)/\(a.binary)") }) {
                s.insert(a)
            }
            return s
        }.value
        installed = found
        checked = true
    }

    /// The chosen one if installed, else the only one installed; nil: choose (or install) one.
    var current: AgentKind? {
        if let f = ProcessInfo.processInfo.environment["LOCALDRUM_AGENT"].flatMap(AgentKind.init(rawValue:)) { return f }
        if let a = chosen, installed.contains(a) { return a }
        return installed.count == 1 ? installed.first : nil
    }
}

/// Codex runs hooks only once trusted, so its status hook lives in the user's ~/.codex/hooks.json (added when the
/// user agrees; it prints nothing outside the localdrum library).
enum CodexHook {
    static var file: String { (ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex") + "/hooks.json" }
    static var command: String { "\"\(Shell.localdrum)\" status --brief --quiet-outside" }
    static let marker = "status --brief --quiet-outside"

    static var installed: Bool {
        guard let d = FileManager.default.contents(atPath: file), let s = String(data: d, encoding: .utf8) else { return false }
        return s.contains(marker) && s.contains("localdrum")
    }

    static func install() throws {
        var root: [String: Any] = [:]
        if let d = FileManager.default.contents(atPath: file), !d.isEmpty {
            guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                throw NSError(domain: "localdrum", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(file) isn't a JSON object; not changing it."])
            }
            root = o
            try? FileManager.default.copyItem(atPath: file, toPath: file + ".before-localdrum")
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 10, "statusMessage": "localdrum status"]
        for event in ["SessionStart", "UserPromptSubmit"] {
            var groups = hooks[event] as? [[String: Any]] ?? []
            groups.removeAll { g in ((g["hooks"] as? [[String: Any]]) ?? []).contains { ($0["command"] as? String).map { $0.contains(marker) && $0.contains("localdrum") } == true } }
            groups.append(["hooks": [handler]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: URL(fileURLWithPath: file), options: .atomic)
    }
}

/// One terminal running the agent in the library folder; resumes the last conversation there.
@MainActor
final class AgentSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    @Published var running = false
    @Published var exitNote: String?
    @Published private(set) var kind: AgentKind?
    /// where it works: the library, or a space's folder (each space has its own conversation)
    @Published private(set) var dir: URL = Paths.takesRoot
    let view = LocalProcessTerminalView(frame: .zero)
    private let clock = OutputClock()
    private var replacing = 0
    private var pending: (AgentKind, URL, Bool)?

    static func brief(_ kind: AgentKind) -> String {
        var s = """
        You are running inside the localdrum Mac app, beside a drummer practising on an electronic kit. You are their \
        drum teacher, arranger and assistant: charts (read, fix, arrange, write, import), practice (what and how to \
        practise, exercises found on the web), feedback on their takes, and their videos (hand takes to localcut). \
        The player groups related things in spaces (charts, songs, takes, notes; a plan of practice days only if they \
        want one): when this folder is a space, this conversation is about what's in it (`localdrum space show \
        current`); notes and reviews go in its journal.md; a plan, when asked for, with `localdrum space plan`. \
        Every message carries a fresh “localdrum status” block: what is on screen (song or chart, version, selected \
        bar, playhead, take) — “here”, “this bar”, “this take” mean that; trust it over anything said earlier. \
        Follow the localdrum skill. Change charts only with `localdrum chart propose` / `chart new` / `chart import`: \
        each change is a new version the player compares in the app and picks, so don't ask before proposing; never \
        edit or delete files in the library yourself. Keep the player's profile and practice journal (paths in the \
        status) current, each judgement with its evidence and date. Reply briefly, in the player's language.
        """
        if kind == .codex {
            s += " If a message has no “localdrum status” block, run `localdrum status --brief` first."
            if let skill = skillPath { s += " The localdrum skill is \(skill) — read it before your first change." }
        }
        return s
    }

    static var skillPath: String? {
        for d in ["\(NSHomeDirectory())/.codex/skills/localdrum", "\(NSHomeDirectory())/.claude/skills/localdrum"] {
            let f = (try? FileManager.default.destinationOfSymbolicLink(atPath: d)).map { $0 + "/SKILL.md" } ?? d + "/SKILL.md"
            if FileManager.default.fileExists(atPath: f) { return f }
        }
        return nil
    }

    override init() {
        super.init()
        view.processDelegate = self
        view.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        view.configureNativeColors()
        view.caretColor = .controlAccentColor
        view.optionAsMetaKey = true
        let clock = clock
        view.setProcessOutputHandler { clock.tick() }
    }

    var lastOutput: Date { clock.last }

    func start(_ kind: AgentKind, in dir: URL? = nil, fresh: Bool = false) {
        let dir = dir ?? self.dir
        guard fresh || self.kind != kind || self.dir != dir || !running else { return }
        if running {                                  // wait for the old one to exit before reusing the terminal
            pending = (kind, dir, fresh)
            replacing += 1
            running = false
            view.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startPending() }
            return
        }
        launch(kind, in: dir, fresh: fresh)
    }

    private func startPending() {
        guard let (k, d, f) = pending else { return }
        pending = nil
        launch(k, in: d, fresh: f)
    }

    private func launch(_ kind: AgentKind, in folder: URL, fresh: Bool) {
        if view.frame.width < 40 { view.setFrameSize(NSSize(width: 380, height: 800)) }   // agents quit on 0 columns
        self.kind = kind
        self.dir = folder
        exitNote = nil
        let dir = folder.path
        try? FileManager.default.createDirectory(atPath: Paths.takesRoot.path + "/.app", withIntermediateDirectories: true)
        PlayerFiles.ensure()
        var env = Shell.environment.filter { !$0.key.hasPrefix("CLAUDE_CODE_") && $0.key != "CLAUDECODE" && !$0.key.hasPrefix("CODEX_THREAD") }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LOCALDRUM_APP"] = "1"
        let cmd: String
        switch kind {
        case .claude:
            // live status on every message and at session start, for this session only (user settings untouched)
            let status = "\"\(Shell.localdrum)\" status --brief"
            let hook: [String: Any] = ["type": "command", "command": status, "timeout": 10]
            let settings: [String: Any] = ["hooks": ["UserPromptSubmit": [["hooks": [hook]]], "SessionStart": [["hooks": [hook]]]]]
            let json = (try? JSONSerialization.data(withJSONObject: settings)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let flags = "--settings \(shq(json)) --append-system-prompt \(shq(Self.brief(kind))) --add-dir \(shq(Paths.home.path)) --add-dir \(shq(Paths.takesRoot.path))"
            cmd = fresh ? "exec claude \(flags)" : "claude --continue \(flags) || exec claude \(flags)"
        case .codex:
            // --sandbox workspace-write: newer Codex defaults to read-only, which ignores --add-dir ("do not allow
            // additional writable roots"). The agent needs to write the library and its settings.
            let flags = "-c \(shq("developer_instructions=" + tomlString(Self.brief(kind)))) --sandbox workspace-write --add-dir \(shq(Paths.home.path)) --add-dir \(shq(Paths.takesRoot.path))"
            let flag = dir + "/.codex-session"
            let resume = !fresh && FileManager.default.fileExists(atPath: flag)
            FileManager.default.createFile(atPath: flag, contents: Data())
            cmd = resume ? "codex resume --last \(flags) || exec codex \(flags)" : "exec codex \(flags)"
        }
        view.startProcess(executable: "/bin/zsh", args: ["-l", "-c", cmd],
                          environment: env.map { "\($0.key)=\($0.value)" }, execName: "zsh", currentDirectory: dir)
        running = true
    }

    func stop() {
        pending = nil
        if running { replacing += 1; view.terminate() }
        running = false
    }

    /// Type a message into the agent and submit it.
    func say(_ text: String) {
        guard running else { return }
        view.send(txt: text.replacingOccurrences(of: "\n", with: " "))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.view.send(txt: "\r") }
        view.window?.makeFirstResponder(view)
    }

    private func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func tomlString(_ s: String) -> String {
        { let e = JSONEncoder(); e.outputFormatting = .withoutEscapingSlashes; return try? e.encode(s) }().flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        Task { @MainActor in
            if replacing > 0 { replacing -= 1; startPending(); return }
            running = false
            let name = kind?.name ?? "The agent"
            exitNote = exitCode == 0 || exitCode == nil ? "\(name) ended." : "\(name) stopped (exit \(exitCode!)). Is `\(kind?.binary ?? "")` installed and signed in?"
        }
    }
    nonisolated func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        Task { @MainActor in running = false; exitNote = "Couldn't start \(kind?.name ?? "the agent"): \(error)" }
    }
}

/// The panel: the agent's terminal — or, before that, choosing / installing one.
struct AgentPanel: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var agents: Agents
    @AppStorage("codexHookDeclined") private var hookDeclined = false
    @State private var hookNote: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            if !agents.checked {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if agents.installed.isEmpty {
                InstallGuide(agents: agents)
            } else if agents.current == nil {
                ChooseAgent(agents: agents)
            } else {
                if agents.current == .codex, !CodexHook.installed, !hookDeclined { hookCard }
                if let hookNote { noteRow(hookNote) }
                terminal
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task { if !agents.checked { await agents.detect() }; startIfReady() }
        .onChange(of: agents.current) { _, _ in startIfReady() }
    }

    func startIfReady() { if let a = agents.current { session.start(a, in: session.dir) } }

    var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
            if agents.installed.count > 1, let a = agents.current {
                Menu {
                    ForEach(AgentKind.allCases) { k in
                        Button { agents.chosen = k } label: {
                            if k == a { Label(k.name, systemImage: "checkmark") } else { Text(k.name) }
                        }
                        .disabled(!agents.installed.contains(k))
                    }
                } label: { Text(a.short).font(.headline) }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Which agent works with you")
            } else {
                Text(agents.current?.short ?? "Agent").font(.headline)
            }
            Spacer()
            if let a = agents.current {
                Button { session.start(a, in: session.dir, fresh: true) } label: { Label("New conversation", systemImage: "square.and.pencil") }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Start a new conversation")
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
    }

    var terminal: some View {
        ZStack {
            TerminalRep(view: session.view).padding(.leading, 10).padding(.top, 2)
            if let note = session.exitNote, let a = agents.current {
                VStack(spacing: 10) {
                    Text(note).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Start \(a.short)") { session.start(a) }.buttonStyle(.glassProminent)
                }
                .padding(20).glassEffect(.regular, in: .rect(cornerRadius: 16))
            }
        }
    }

    var hookCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Let Codex see what's on screen", systemImage: "info.circle").font(.callout.weight(.semibold))
            Text("Adds one hook to ~/.codex/hooks.json that runs `localdrum status --brief` before each message. "
                 + "It prints nothing outside the localdrum library. Codex then asks you once to trust it (type /hooks).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Not Now") { hookDeclined = true }.buttonStyle(.borderless)
                Button("Add Hook") {
                    do {
                        try CodexHook.install()
                        hookNote = "Hook added. In Codex, type /hooks and trust “localdrum status”."
                        session.start(.codex, fresh: false)
                        session.objectWillChange.send()
                    } catch { hookNote = error.localizedDescription }
                }
                .buttonStyle(.glassProminent)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    func noteRow(_ s: String) -> some View {
        HStack(alignment: .top) {
            Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { hookNote = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).font(.caption)
        }
        .padding(.horizontal, 14).padding(.bottom, 6)
    }
}

/// When the agent's terminal last printed anything (updated from SwiftTerm's I/O thread).
final class OutputClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date.distantPast
    func tick() { lock.lock(); t = Date(); lock.unlock() }
    var last: Date { lock.lock(); defer { lock.unlock() }; return t }
}

struct TerminalRep: NSViewRepresentable {
    let view: LocalProcessTerminalView
    func makeNSView(context: Context) -> LocalProcessTerminalView { view }
    func updateNSView(_ v: LocalProcessTerminalView, context: Context) {}
}

/// Two agents on this Mac and no default yet: pick one (it becomes the default; Settings can change it).
struct ChooseAgent: View {
    @ObservedObject var agents: Agents
    var body: some View {
        VStack(spacing: 16) {
            Text("Who should work with you?").font(.title3.weight(.semibold))
            Text("Both are on this Mac. Your choice is remembered — switch any time from the panel.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                ForEach(AgentKind.allCases) { k in
                    Button { agents.chosen = k } label: {
                        VStack(spacing: 6) {
                            Image(systemName: k == .claude ? "sparkles" : "chevron.left.forwardslash.chevron.right").font(.title2)
                            Text(k.name).font(.headline)
                        }
                        .frame(width: 130, height: 90)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// No agent installed: what localdrum needs and how to get it. Editing by hand works without one.
struct InstallGuide: View {
    @ObservedObject var agents: Agents
    @State private var checking = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Work with an agent").font(.title3.weight(.semibold))
                Text("localdrum works with an AI agent on your Mac — Claude Code or Codex. It reads your charts and takes, "
                     + "changes charts when you ask (you compare and pick every change), finds exercises and coaches you. Everything else works without one.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(AgentKind.allCases) { k in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(k.name).font(.headline)
                            Spacer()
                            Link("Learn more", destination: k.site).font(.caption)
                        }
                        HStack {
                            Text(k.install).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(k.install, forType: .string) } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless).help("Copy")
                        }
                        .padding(8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                Text("Run it in Terminal, sign in once, then come back.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button { Task { checking = true; await agents.detect(); checking = false } } label: {
                        if checking { ProgressView().controlSize(.small) } else { Text("Check Again") }
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            .padding(20)
        }
    }
}
