import LocaldrumKit
import Network
import SwiftUI
import WebKit

struct StageRoot: View {
    @Environment(StageClient.self) private var client
    var body: some View {
        Group {
            if case .connected = client.state, let s = client.screen { StageScreen(screen: s) } else { Pair() }
        }
        .animation(.smooth, value: client.screenRevision == 0)
    }
}

/// Before connecting: the Macs found on the local network, and the code from the Mac's Settings › iPad.
struct Pair: View {
    @Environment(StageClient.self) private var client
    @State private var code = ""
    @State private var chosen: NWBrowser.Result?

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "music.note.list").font(.system(size: 54)).foregroundStyle(.tint)
            Text("localdrum Stage").font(.largeTitle.weight(.semibold))
            Text("Your Mac's screen on the music stand. On the Mac: localdrum › Settings › iPad › Show the screen on an iPad.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 520)
            switch client.state {
            case .connecting(let n): ProgressView("Connecting to \(n)…")
            case .failed(let e): Text(e).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 520)
            default: EmptyView()
            }
            if client.macs.isEmpty {
                ProgressView("Looking for localdrum on this network…")
            } else {
                VStack(spacing: 10) {
                    ForEach(client.macs, id: \.endpoint) { r in
                        Button { chosen = r } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                Text(StageClient.name(of: r))
                                Spacer()
                                if chosen?.endpoint == r.endpoint { Image(systemName: "checkmark") }
                            }
                            .padding(14).frame(width: 420)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
                if chosen != nil || client.macs.count == 1 {
                    HStack {
                        TextField("Pairing code", text: $code).keyboardType(.numberPad).font(.title2.monospacedDigit())
                            .textFieldStyle(.roundedBorder).frame(width: 220)
                        Button("Connect") {
                            if let r = chosen ?? client.macs.first { client.connect(r, code: code.trimmingCharacters(in: .whitespaces)) }
                        }
                        .buttonStyle(.borderedProminent).disabled(code.count < 6)
                    }
                }
            }
            Spacer()
        }
        .padding(32)
    }
}

/// Connected: the chart, big, with its cursor; what's being practised; the controls.
struct StageScreen: View {
    @Environment(StageClient.self) private var client
    let screen: Stage.Screen

    var body: some View {
        VStack(spacing: 0) {
            header
            if let json = screen.notation {
                ChartPage(json: json, revision: client.screenRevision, clock: client.clock, clockRevision: client.clockRevision,
                          pageURL: client.pageURL)
            } else {
                Text(screen.subtitle ?? "Open a chart or a space on the Mac").font(.title2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            controls
        }
        .background(Color(.systemBackground))
        .overlay(alignment: .top) {
            if client.needsUpdate {
                Text("The Mac has a newer localdrum: update this app (run scripts/build-ipad.sh on the Mac).")
                    .font(.callout).padding(10).background(.yellow.opacity(0.3), in: Capsule()).padding(.top, 60)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(screen.title).font(.title2.weight(.semibold)).lineLimit(1)
                if let s = screen.subtitle { Text(s).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if let b = screen.block {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(b.index + 1)/\(b.count) · \(b.title)").font(.headline).lineLimit(1)
                    HStack(spacing: 14) {
                        Text("♩ \(Int(b.bpm))" + (b.targetBpm.map { " → \(Int($0))" } ?? ""))
                        Label(String(format: "%d:%02d", Int(b.remaining) / 60, Int(b.remaining) % 60), systemImage: "timer")
                        Text("\(b.cleanLoops)/\(b.loops) clean")
                        if let l = b.last { Text(l).foregroundStyle(l == "clean" ? .green : .secondary) }
                    }
                    .font(.title3.monospacedDigit())
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    private var controls: some View {
        HStack(spacing: 28) {
            if screen.mode == "session" {
                big("tortoise", "Slower") { client.command(.slower) }
                big("hare", "Faster") { client.command(.faster) }
                big("forward.end.fill", "Next block") { client.command(.nextBlock) }
                big("xmark", "End") { client.command(.endSession) }
            } else {
                big("backward.end.fill", "Start") { client.command(.rewind) }
                big("chevron.left", "Bar back") { client.command(.previousBar) }
                big(screen.playing ? "pause.fill" : "play.fill", screen.playing ? "Pause" : "Play", prominent: true) { client.command(.toggle) }
                big("chevron.right", "Bar on") { client.command(.nextBar) }
                big("tortoise", "Slower") { client.command(.slower) }
                big("hare", "Faster") { client.command(.faster) }
            }
            Spacer()
            Menu {
                Button("Disconnect", role: .destructive) { client.disconnect() }
            } label: { Image(systemName: "ellipsis.circle").font(.title2) }
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
        .background(.bar)
    }

    private func big(_ icon: String, _ name: String, prominent: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title).frame(width: prominent ? 84 : 60, height: 52)
        }
        .buttonStyle(.bordered)
        .tint(prominent ? .accentColor : .primary)
        .accessibilityLabel(name)
    }
}

/// The Mac's drawing page (as it sent it; the bundled copy before that), drawing the Mac's chart at this width.
struct ChartPage: UIViewRepresentable {
    let json: String
    let revision: Int
    let clock: Stage.Clock?
    let clockRevision: Int
    let pageURL: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "ready")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.isOpaque = false
        web.backgroundColor = .clear
        context.coordinator.web = web
        load(web, context.coordinator)
        return web
    }

    private func load(_ web: WKWebView, _ c: Coordinator) {
        let url = pageURL ?? Bundle.main.url(forResource: "notation", withExtension: "html", subdirectory: "notation")
        guard let url else { return }
        c.loadedURL = url
        c.ready = false
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        if let u = pageURL, u != c.loadedURL { load(web, c) }
        c.json = json
        c.clock = clock
        if c.ready && c.renderedRevision != revision { c.render() ; c.renderedRevision = revision }
        if c.ready && c.clockRevision != clockRevision { c.sendClock(); c.clockRevision = clockRevision }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var web: WKWebView?
        var ready = false
        var loadedURL: URL?
        var json = ""
        var clock: Stage.Clock?
        var renderedRevision = -1
        var clockRevision = -1

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            MainActor.assumeIsolated {
                if m.name == "ready" { ready = true; render(); sendClock() }
            }
        }

        @MainActor func render() {
            // the Mac's chart, laid out for this screen's width
            web?.evaluateJavaScript("render(Object.assign(\(json), { width: document.body.clientWidth }))")
        }

        @MainActor func sendClock() {
            guard let c = clock else { return }
            let loop = c.loop.map { "[\($0[0]), \($0[1])]" } ?? "null"
            web?.evaluateJavaScript("setClock({pos: \(c.pos), playing: \(c.playing), speed: \(c.speed), loop: \(loop), visible: \(c.visible)})")
        }
    }
}
