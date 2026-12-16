import LocaldrumKit
import SwiftUI
import WebKit

/// A chart as real drum notation (VexFlow, bundled, offline). Click a bar to select it.
struct NotationView: NSViewRepresentable {
    struct Bar: Encodable {
        var index: Int
        /// where it starts (quarter notes from beat 0) and how long it is; its time signature (shown when `time`);
        /// how its beats group (quarter notes each: [1, 1, 1, 1] in 4/4, [1.5, 1.5] in 6/8, [1, 1, 1.5] in 7/8)
        var start: Double = 0
        var len: Double = 4
        var num = 4, den = 4
        var groups: [Double] = [1, 1, 1, 1]
        var time = false
        /// a tempo change in this bar (shown over it); its rehearsal mark; dynamics, words, hairpins (pos in the bar)
        var tempo: Double?
        var label: String?
        var dirs: [Dir] = []
        struct Dir: Encodable { var pos: Double; var kind: String; var text: String }
        var notes: [Note]
        /// "pending" (a change to review), "trouble" (keeps going wrong) or nil
        var state: String?
        /// comparing two versions: notes of the other version that this one doesn't have (drawn as faint red heads)
        var removed: [Note] = []
        /// mark: "accent" or "ghost" (ScoreMarks), nil for a plain note; added: not in the version compared with
        struct Note: Encodable {
            var pos: Double; var piece: String; var mark: String?; var added: Bool?
            var sticking: String? = nil; var grace: Int? = nil; var tremolo: Int? = nil; var marks: [String]? = nil
        }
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
    var showTroubleHighlights = true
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
                     against: Chart? = nil, speed: Double = 1) -> [Bar] {
        let map = song.bars
        let count = max(song.barCount, (chart.notes.map { map.bar(at: $0.pos) }.max() ?? -1) + 1)
        guard count > 0 else { return [] }
        let marks = ScoreMarks.marks(chart.notes)
        let otherKeys = against.map { Set($0.notes.map(\.key)) }
        let ownKeys = Set(chart.notes.map(\.key))
        let labels = Dictionary(ScoreMarks.labels(chart, bars: map, barCount: count).map { ($0.bar, $0.label) }, uniquingKeysWith: { a, _ in a })
        let tempos = song.tempos ?? []
        let dirs = chart.directions ?? []
        return (0..<count).map { b in
            let start = map.start(b), end = map.end(b), meter = map.meter(b)
            let rel = { (n: ChartNote) in n.pos - start }
            let removed = against.map { o in
                o.notes(inBar: b, bars: map).filter { !ownKeys.contains($0.key) }
                    .map { Bar.Note(pos: rel($0), piece: $0.piece.rawValue, mark: nil, added: nil) }
            } ?? []
            let notes = chart.notes(inBar: b, bars: map).map { n in
                Bar.Note(pos: rel(n), piece: n.piece.rawValue, mark: marks[n]?.rawValue,
                         added: otherKeys.map { keys in keys.contains(n.key) ? nil : true } ?? nil,
                         sticking: n.sticking, grace: n.grace, tremolo: n.tremolo, marks: n.marks)
            }
            let changed = !removed.isEmpty || notes.contains { $0.added == true }
            let unit = 4 / Double(max(1, meter.beatType))
            var bar = Bar(index: b, notes: notes,
                          state: pending.contains(b) ? "pending" : trouble.contains(b) ? "trouble"
                              : (differs.contains(b) || changed) ? "diff" : nil,
                          removed: removed)
            bar.start = start; bar.len = end - start; bar.num = meter.beats; bar.den = meter.beatType
            bar.groups = meter.groups.map { Double($0) * unit }
            bar.time = map.changes(at: b)
            if b > 0, let tempo = tempos.first(where: { $0.pos >= start - 1e-6 && $0.pos < end - 1e-6 }) {
                bar.tempo = tempo.bpm * speed
            }
            bar.label = labels[b]
            bar.dirs = dirs.filter { $0.pos >= start - 1e-6 && $0.pos < end - 1e-6 }.map { Bar.Dir(pos: $0.pos - start, kind: $0.kind, text: $0.text) }
            return bar
        }
    }

    /// The heading of a chart: title, artist, who transcribed it, tempo.
    static func info(song: Song, transcriber: String?, speed: Double = 1) -> ScoreInfo {
        ScoreInfo(title: song.title, artist: song.artist, transcriber: transcriber,
                  bpm: ChartPlayer.baseTempo(for: song).map { $0 * speed },
                  beatsPerBar: song.beatsPerBar, meters: song.meters, tempos: song.tempos)
    }

    /// The page's `render(…)` argument as JSON (for the iPad, which sets its own width).
    static func payloadJSON(bars: [Bar], beatsPerBar: Int, selected: Int?, beats: [Double], info: ScoreInfo?, sections: [Int]) -> String? {
        let p = Payload(bars: bars, beatsPerBar: beatsPerBar, selected: selected, width: 0, beats: beats, info: info, sections: sections, print: nil)
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        return (try? enc.encode(p)).flatMap { String(data: $0, encoding: .utf8) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Says when its width settles on a new value (the chart is laid out for a width).
    final class SizedWebView: WKWebView {
        var onWidth: (() -> Void)?
        private var lastWidth = 0.0
        private var pending: DispatchWorkItem?
        override func setFrameSize(_ s: NSSize) {
            super.setFrameSize(s)
            guard abs(s.width - lastWidth) > 8 else { return }
            lastWidth = s.width
            pending?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.onWidth?() }
            pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(context.coordinator, name: "bar")
        cfg.userContentController.add(context.coordinator, name: "ready")
        cfg.userContentController.add(context.coordinator, name: "space")
        let web = SizedWebView(frame: .zero, configuration: cfg)
        let c = context.coordinator
        web.onWidth = { [weak c] in c?.push() }     // laid out again when the page gets narrower or wider (agent panel, window)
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
        var lastTroubleVisibility: Bool?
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
                if m.name == "ready" { ready = true; lastJSON = ""; lastTroubleVisibility = nil; push() }
                if m.name == "bar", let b = m.body as? Int { parent.onSelect(b) }
                if m.name == "space" { parent.onSpace() }
            }
        }

        @MainActor func push() {
            guard ready, let web else { return }
            // Keep bar states intact so toggling the tint never reflows repeats or rests.
            if lastTroubleVisibility != parent.showTroubleHighlights {
                lastTroubleVisibility = parent.showTroubleHighlights
                web.evaluateJavaScript("document.documentElement.classList.toggle('hide-trouble', \(!parent.showTroubleHighlights))")
            }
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
