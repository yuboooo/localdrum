import Foundation
import LocaldrumKit
import Network
import Security

/// Finds the Macs running localdrum on the local network, connects with the pairing code (TLS with a key from it,
/// see StageTLS), receives the screen and sends commands.
@MainActor @Observable
final class StageClient {
    enum State: Equatable { case searching, connecting(String), connected(String), failed(String) }
    private(set) var state: State = .searching
    private(set) var macs: [NWBrowser.Result] = []
    private(set) var screen: Stage.Screen?
    private(set) var clock: Stage.Clock?
    /// the drawing page, as the Mac sent it (written next to its script so the web view can load both)
    private(set) var pageURL: URL?
    /// bumped on every new screen / clock, for the web view
    private(set) var screenRevision = 0
    private(set) var clockRevision = 0
    var needsUpdate = false

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var connection: NWConnection?

    /// (LOCALDRUM_STAGE_TEST_CODE / _MAC: checking the app in the simulator without typing)
    var savedCode: String? { ProcessInfo.processInfo.environment["LOCALDRUM_STAGE_TEST_CODE"] ?? Self.storedCode() }
    var savedMac: String? { ProcessInfo.processInfo.environment["LOCALDRUM_STAGE_TEST_MAC"] ?? UserDefaults.standard.string(forKey: "mac") }

    func startBrowsing() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: Stage.service, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self else { return }
                self.macs = Array(results)
                // the Mac used last time, with its code: straight back in
                if case .searching = self.state, let name = self.savedMac, let code = self.savedCode,
                   let r = results.first(where: { Self.name(of: $0) == name }) {
                    self.connect(r, code: code)
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    static func name(of r: NWBrowser.Result) -> String {
        if case let .service(name, _, _, _) = r.endpoint { return name }
        return "\(r.endpoint)"
    }

    func connect(_ r: NWBrowser.Result, code: String) {
        connection?.cancel()
        let name = Self.name(of: r)
        state = .connecting(name)
        let c = NWConnection(to: r.endpoint, using: StageTLS.parameters(code: code))
        c.stateUpdateHandler = { [weak self] s in
            print("stage: connection \(s) path \(c.currentPath.map { "\($0)" } ?? "-")")
            Task { @MainActor in
                guard let self else { return }
                switch s {
                case .ready:
                    self.state = .connected(name)
                    Self.store(code)
                    UserDefaults.standard.set(name, forKey: "mac")
                    self.send(.hello(Stage.Hello(name: "iPad", app: "localdrum Stage")))
                case .failed(let e):
                    self.state = .failed("Couldn't connect to \(name). Is the code right? (\(e.localizedDescription))")
                case .waiting(let e):
                    self.state = .failed("Waiting for \(name): \(e.localizedDescription)")
                case .preparing:
                    // stuck preparing (a path that never opens): give up after a while and say so
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(8))
                        if self.connection === c, case .connecting = self.state {
                            print("stage: still preparing after 8 s; path \(c.currentPath.map { "\($0)" } ?? "-")")
                            c.cancel(); self.connection = nil
                            self.state = .failed("Couldn't reach \(name). Same Wi‑Fi? Local Network allowed for localdrum Stage (Settings › Privacy & Security)?")
                        }
                    }
                case .cancelled: break
                default: break
                }
            }
        }
        c.start(queue: .main)
        connection = c
        receive(c)
    }

    func disconnect() {
        connection?.cancel(); connection = nil
        UserDefaults.standard.removeObject(forKey: "mac")
        state = .searching
        screen = nil
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                if let data, let m = Stage.decode(Stage.Out.self, data) { self.handle(m) }
                if error == nil { self.receive(c) }
                else {
                    self.state = .failed("The connection to the Mac ended.")
                    self.connection = nil
                    // try again in a moment (the Mac may have restarted)
                    try? await Task.sleep(for: .seconds(2))
                    if self.connection == nil { self.state = .searching; self.macs = self.macs }
                }
            }
        }
    }

    private func handle(_ m: Stage.Out) {
        switch m {
        case .hello(let h): needsUpdate = h.protocolVersion != Stage.protocolVersion
        case .page(let p):
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "notation")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? p.vexflow.write(to: dir.appending(path: "vexflow.js"), atomically: true, encoding: .utf8)
            try? p.html.write(to: dir.appending(path: "notation.html"), atomically: true, encoding: .utf8)
            pageURL = dir.appending(path: "notation.html")
        case .screen(let s): screen = s; screenRevision += 1
        case .clock(let c): clock = c; clockRevision += 1
        }
    }

    func command(_ c: Stage.Command) { send(.command(c)) }

    private func send(_ m: Stage.In) {
        guard let c = connection, let data = Stage.encode(m) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        c.send(content: data, contentContext: NWConnection.ContentContext(identifier: "m", metadata: [meta]), isComplete: true,
               completion: .contentProcessed { _ in })
    }

    // the code, in the Keychain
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
