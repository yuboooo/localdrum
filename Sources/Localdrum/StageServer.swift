import Foundation
import LocaldrumKit
import Network
import Security

/// Shows what's on the Mac's screen on an iPad on the music stand, and takes its commands. Off until turned on
/// (Settings › iPad). Advertised with Bonjour on the local network (and Wi-Fi peer-to-peer) only; every connection
/// is TLS with a key derived from the pairing code shown in Settings, so only an iPad given the code gets in.
@MainActor @Observable
final class StageServer {
    enum State: Equatable { case off, starting, ready, failed(String) }
    private(set) var state: State = .off
    private(set) var connected: [String] = []
    /// the pairing code (kept in the Keychain)
    private(set) var code: String = StageServer.storedCode() ?? ""

    /// what to show, from the page on screen (set by it while it's visible)
    @ObservationIgnored var source: (() -> (Stage.Screen, Stage.Clock))?
    @ObservationIgnored var onCommand: ((Stage.Command) -> Void)?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var peers: [ObjectIdentifier: Peer] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastScreen: Stage.Screen?
    @ObservationIgnored private var lastClockSent = Date.distantPast
    @ObservationIgnored private var lastClock: Stage.Clock?

    /// (only touched on the main queue, where its connection runs)
    final class Peer: @unchecked Sendable {
        let connection: NWConnection
        var name = "iPad"
        var hello = false
        init(_ c: NWConnection) { connection = c }
    }

    func start() {
        guard listener == nil else { return }
        if code.isEmpty { code = Stage.newCode(); Self.store(code) }
        state = .starting
        let params = StageTLS.parameters(code: code)
        params.acceptLocalOnly = true                     // nothing beyond the local network
        do {
            let l = try NWListener(using: params)
            l.service = NWListener.Service(name: Host.current().localizedName ?? "localdrum", type: Stage.service)
            l.stateUpdateHandler = { [weak self] s in
                Task { @MainActor in
                    switch s {
                    case .ready: self?.state = .ready
                    case .failed(let e): self?.state = .failed(e.localizedDescription); self?.stop(keepState: true)
                    default: break
                    }
                }
            }
            l.newConnectionHandler = { [weak self] c in Task { @MainActor in self?.accept(c) } }
            l.start(queue: .main)
            listener = l
        } catch {
            state = .failed(error.localizedDescription)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }

    func stop(keepState: Bool = false) {
        listener?.cancel(); listener = nil
        peers.values.forEach { $0.connection.cancel() }
        peers = [:]
        connected = []
        timer?.invalidate(); timer = nil
        if !keepState { state = .off }
    }

    /// A new pairing code: every paired iPad has to be given it again.
    func newCode() {
        code = Stage.newCode()
        Self.store(code)
        if listener != nil { stop(); start() }
    }

    private func accept(_ c: NWConnection) {
        let p = Peer(c)
        peers[ObjectIdentifier(p)] = p
        c.stateUpdateHandler = { [weak self, weak p] s in
            Task { @MainActor in
                guard let self, let p else { return }
                switch s {
                case .ready: self.greet(p)
                case .failed, .cancelled: self.drop(p)
                default: break
                }
            }
        }
        c.start(queue: .main)
        receive(p)
    }

    private func drop(_ p: Peer) {
        peers[ObjectIdentifier(p)] = nil
        connected = peers.values.filter(\.hello).map(\.name)
    }

    private func greet(_ p: Peer) {
        send(.hello(Stage.Hello(name: Host.current().localizedName ?? "Mac", app: "localdrum")), to: p)
        // the drawing page goes along, so the iPad draws charts exactly as this version does
        if let dir = Bundle.main.resourceURL?.appending(path: "notation") ?? NotationView.devURL?.deletingLastPathComponent(),
           let html = try? String(contentsOf: dir.appending(path: "notation.html"), encoding: .utf8),
           let vf = try? String(contentsOf: dir.appending(path: "vexflow.js"), encoding: .utf8) {
            send(.page(Stage.Page(html: html, vexflow: vf)), to: p)
        }
        if let (screen, clock) = source?() { send(.screen(screen), to: p); send(.clock(clock), to: p) }
    }

    private func receive(_ p: Peer) {
        p.connection.receiveMessage { [weak self, weak p] data, _, _, error in
            Task { @MainActor in
                guard let self, let p else { return }
                if let data, let m = Stage.decode(Stage.In.self, data) {
                    switch m {
                    case .hello(let h):
                        p.name = h.name; p.hello = true
                        self.connected = self.peers.values.filter(\.hello).map(\.name)
                    case .command(let c): self.onCommand?(c)
                    }
                }
                if error == nil { self.receive(p) } else { self.drop(p) }
            }
        }
    }

    private func send(_ m: Stage.Out, to p: Peer) {
        guard let data = Stage.encode(m) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "m", metadata: [meta])
        p.connection.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func broadcast(_ m: Stage.Out) { peers.values.forEach { send(m, to: $0) } }

    /// what's on screen when it changes; where playback is when that changes and twice a second while playing
    private func tick() {
        guard !peers.isEmpty else { return }
        let (screen, clock) = source?() ?? (Stage.Screen(title: "localdrum", subtitle: "Open a chart or a space on the Mac"), Stage.Clock(pos: 0, playing: false, speed: 1, loop: nil, visible: false))
        if screen != lastScreen { lastScreen = screen; broadcast(.screen(screen)) }
        if clock != lastClock && (clock.playing != lastClock?.playing || !clock.playing || Date().timeIntervalSince(lastClockSent) > 0.5) {
            lastClock = clock; lastClockSent = Date(); broadcast(.clock(clock))
        }
    }

    // MARK: the code, in the Keychain

    private static let account = "localdrum-stage-code"
    static func storedCode() -> String? {
        var out: AnyObject?
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                kSecAttrService as String: "localdrum", kSecReturnData as String: true]
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func store(_ code: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                   kSecAttrService as String: "localdrum"]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(code.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
