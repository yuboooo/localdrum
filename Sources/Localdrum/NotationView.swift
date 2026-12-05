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
        /// comparing two versions: notes of the other version that this one doesn't have (drawn as faint red heads)
        var removed: [Note] = []
        /// mark: "accent" or "ghost" (ScoreMarks), nil for a plain note; added: not in the version compared with
        struct Note: Encodable { var pos: Double; var piece: String; var mark: String?; var added: Bool? }
    }

    /// Everything the page draws from: the bars and, for a complete chart, its heading and section marks.
    /// `print` lays it out on pages for a PDF instead of one long scrolling score.
    struct Payload: Encodable {
        var bars: [Bar]
        var beatsPerBar: Int
        var selected: Int?
        var width: Double
        var beats: [Double]
        var info: ScoreInfo?
        /// bars where a section starts (A, B, …)
        var sections: [Int]
        var print: Print?
        struct Print: Encodable { var pageWidth: Double; var pageHeight: Double; var margin: Double }
    }

    let bars: [Bar]
    let beatsPerBar: Int
    var info: ScoreInfo?
    var sections: [Int] = []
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

    /// Every bar of the song, from bar 1 (empty stretches become multi-bar rests on the page), with accents and
    /// ghost notes marked.
    /// `against`: compare with that version note by note — notes it lacks are marked added, notes only it has are
    /// listed as removed (same drum within 1/12 beat counts as the same note).
    static func bars(chart: Chart, song: Song, pending: Set<Int>, trouble: Set<Int>, differs: Set<Int> = [],
                     against: Chart? = nil) -> [Bar] {
        let bpb = song.beatsPerBar
        let count = max(song.barCount, (chart.notes.map { Int(floor($0.pos / Double(bpb))) }.max() ?? -1) + 1)
        guard count > 0 else { return [] }
        let marks = ScoreMarks.marks(chart.notes)
        let otherKeys = against.map { Set($0.notes.map(\.key)) }
        let ownKeys = Set(chart.notes.map(\.key))
        return (0..<count).map { b in
            let rel = { (n: ChartNote) in n.pos - Double(b * bpb) }
            let removed = against.map { o in
                o.notes(inBar: b, beatsPerBar: bpb).filter { !ownKeys.contains($0.key) }
                    .map { Bar.Note(pos: rel($0), piece: $0.piece.rawValue, mark: nil, added: nil) }
            } ?? []
            let notes = chart.notes(inBar: b, beatsPerBar: bpb).map { n in
                Bar.Note(pos: rel(n), piece: n.piece.rawValue, mark: marks[n]?.rawValue,
                         added: otherKeys.map { keys in keys.contains(n.key) ? nil : true } ?? nil)
            }
            let changed = !removed.isEmpty || notes.contains { $0.added == true }
            return Bar(index: b, notes: notes,
                       state: pending.contains(b) ? "pending" : trouble.contains(b) ? "trouble"
                           : (differs.contains(b) || changed) ? "diff" : nil,
                       removed: removed)
        }
    }

    /// The heading of a chart: title, artist, who transcribed it, tempo.
    static func info(song: Song, transcriber: String?) -> ScoreInfo {
        ScoreInfo(title: song.title, artist: song.artist, transcriber: transcriber, bpm: song.bpm, beatsPerBar: song.beatsPerBar)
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
            let p = Payload(bars: parent.bars, beatsPerBar: parent.beatsPerBar, selected: parent.selected, width: web.bounds.width,
                            beats: parent.beats, info: parent.info, sections: parent.sections, print: nil)
            // sorted keys: the same chart must give the same text, or the page would redraw on every view update
            let enc = JSONEncoder()
            enc.outputFormatting = .sortedKeys
            if let data = try? enc.encode(p), let json = String(data: data, encoding: .utf8), json != lastJSON {
                lastJSON = json
                if let dump = ProcessInfo.processInfo.environment["LOCALDRUM_DUMP_NOTATION"] {      // (debugging the page)
                    try? json.write(toFile: dump, atomically: true, encoding: .utf8)
                }
                web.evaluateJavaScript("render(\(json))") { _, error in
                    if let error { NSLog("localdrum notation: %@", String(describing: error)) }
                }
            }
            updatePlayhead(force: true)
        }
    }
}
