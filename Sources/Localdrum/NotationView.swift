import LocaldrumKit
import SwiftUI
import WebKit

/// A chart as real drum notation (VexFlow, bundled, offline). Click a bar to select it.
struct NotationView: NSViewRepresentable {
    struct Bar: Encodable {
        var index: Int
        var notes: [Note]
        /// "pending" (a change to review), "trouble" (keeps going wrong) or nil
        var state: String?
        struct Note: Encodable { var pos: Double; var piece: String }
    }

    let bars: [Bar]
    let beatsPerBar: Int
    var selected: Int?
    /// the song's beat grid (song seconds), so the page can place the cursor itself
    var beats: [Double] = []
    /// where playback is: read a few times a second; the page animates in between at the display's frame rate
    var clock: (() -> Clock)?
    struct Clock: Equatable {
        var pos: Double
        var playing: Bool
        var speed: Double
        var loop: ClosedRange<Double>?
        var visible: Bool
    }
    var onSelect: (Int) -> Void
    /// Space pressed while the notation has the keyboard
    var onSpace: () -> Void = {}

    static func bars(chart: Chart, song: Song, pending: Set<Int>, trouble: Set<Int>, differs: Set<Int> = []) -> [Bar] {
        let bpb = song.beatsPerBar
        let count = max(song.barCount, (chart.notes.map { Int(floor($0.pos / Double(bpb))) }.max() ?? -1) + 1)
        // skip the silent intro before the first note (minus one bar)
        let first = max(0, (chart.notes.first.map { Int(floor($0.pos / Double(bpb))) } ?? 0) - 1)
        guard count > first else { return [] }
        return (first..<count).map { b in
            Bar(index: b, notes: chart.notes(inBar: b, beatsPerBar: bpb).map { .init(pos: $0.pos - Double(b * bpb), piece: $0.piece.rawValue) },
                state: pending.contains(b) ? "pending" : trouble.contains(b) ? "trouble" : differs.contains(b) ? "diff" : nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "bar")
        cfg.userContentController.add(context.coordinator, name: "ready")
        cfg.userContentController.add(context.coordinator, name: "space")
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        if let url = Bundle.main.resourceURL?.appending(path: "notation/notation.html") ?? Self.devURL {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        context.coordinator.web = web
        return web
    }

    /// running from `swift run` (no app bundle): the repo's copy
    static var devURL: URL? {
        ProcessInfo.processInfo.environment["LOCALDRUM_NOTATION_HTML"].map { URL(filePath: $0) }
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) { coordinator.timer?.invalidate() }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.push()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var parent: NotationView
        weak var web: WKWebView?
        var ready = false
        var lastJSON = ""
        var lastClock: Clock?
        var lastSent = 0.0
        var timer: Timer?

        init(_ p: NotationView) {
            parent = p
            super.init()
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.updatePlayhead() }
            }
        }

        /// Tell the page where playback is when that changes (play, pause, seek, speed, loop) and once a second while
        /// playing, to stay in step; the page animates in between.
        @MainActor func updatePlayhead(force: Bool = false) {
            guard ready, let web, let c = parent.clock?() else { return }
            let now = HostClock.now()
            var changed = force || lastClock == nil
            if let l = lastClock {
                if l.playing != c.playing || l.speed != c.speed || l.loop != c.loop || l.visible != c.visible { changed = true }
                // a jump (seek) or, while paused, a move
                let expected = l.playing ? l.pos + (now - lastSent) * l.speed : l.pos
                if abs(c.pos - expected) > 0.15 && c.loop == nil { changed = true }
                if !l.playing && abs(c.pos - l.pos) > 0.001 { changed = true }
            }
            if !changed && !(c.playing && now - lastSent > 1) { return }
            lastClock = c
            lastSent = now
            let loop = c.loop.map { "[\($0.lowerBound), \($0.upperBound)]" } ?? "null"
            web.evaluateJavaScript("setClock({pos: \(c.pos), playing: \(c.playing), speed: \(c.speed), loop: \(loop), visible: \(c.visible)})")
        }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            MainActor.assumeIsolated {
                if m.name == "ready" { ready = true; lastJSON = ""; push() }
                if m.name == "bar", let b = m.body as? Int { parent.onSelect(b) }
                if m.name == "space" { parent.onSpace() }
            }
        }

        @MainActor func push() {
            guard ready, let web else { return }
            struct Payload: Encodable { var bars: [Bar]; var beatsPerBar: Int; var selected: Int?; var width: Double; var beats: [Double] }
            let p = Payload(bars: parent.bars, beatsPerBar: parent.beatsPerBar, selected: parent.selected, width: web.bounds.width,
                            beats: parent.beats)
            if let data = try? JSONEncoder().encode(p), let json = String(data: data, encoding: .utf8), json != lastJSON {
                lastJSON = json
                web.evaluateJavaScript("render(\(json))")
            }
            updatePlayhead(force: true)
        }
    }
}
