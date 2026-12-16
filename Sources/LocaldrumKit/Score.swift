import Foundation

/// What a printed drum chart says besides the notes: the heading and the marks a drummer reads on top of them.
/// Only what belongs on a chart someone else reads — no app bookkeeping (which chart, which version).
public struct ScoreInfo: Codable, Sendable, Hashable {
    public var title: String
    public var artist: String
    /// who wrote the chart down ("Transcribed by …"); nil: not shown
    public var transcriber: String?
    public var bpm: Double?
    public var beatsPerBar: Int
    /// time signature and tempo changes (nil: one throughout)
    public var meters: [MeterChange]?
    public var tempos: [TempoChange]?
    public init(title: String, artist: String, transcriber: String?, bpm: Double?, beatsPerBar: Int,
                meters: [MeterChange]? = nil, tempos: [TempoChange]? = nil) {
        self.title = title
        self.artist = artist
        self.transcriber = transcriber
        self.bpm = bpm
        self.beatsPerBar = beatsPerBar
        self.meters = meters
        self.tempos = tempos
    }
    public var bars: BarMap { BarMap(beatsPerBar: beatsPerBar, changes: meters) }
}

public enum ScoreMarks {
    public enum Mark: String, Codable, Sendable { case accent, ghost }

    /// Accents and ghost notes, from velocity relative to how that drum is usually hit in this chart (charts made
    /// from records and charts from an e-kit sit at very different levels, so only the relation counts).
    /// - accent (>): a hand drum or cymbal hit clearly above its usual level — 25 over its median and in its top
    ///   tenth; never on a drum that is always hit the same.
    /// - ghost ( ): a snare hit far below its usual level — under 55% of its median and under 60.
    /// A chart that writes its articulations (written, imported) is taken at its word instead.
    public static func marks(_ notes: [ChartNote]) -> [ChartNote: Mark] {
        var out: [ChartNote: Mark] = [:]
        if notes.contains(where: { $0.marks != nil }) {
            for n in notes {
                if n.has("accent") || n.has("strong-accent") { out[n] = .accent } else if n.has("ghost") { out[n] = .ghost }
            }
            return out
        }
        let hands: Set<DrumPiece> = [.snare, .snareRim, .tom1, .tom2, .tom3, .tom4, .crash, .crash2, .splash, .ride, .rideBell,
                                     .hihatClosed, .hihatOpen]
        for (piece, group) in Dictionary(grouping: notes, by: \.piece) where hands.contains(piece) && group.count >= 8 {
            let v = group.map(\.velocity).sorted()
            let median = Double(v[v.count / 2]), top = Double(v[min(v.count - 1, v.count * 9 / 10)])
            for n in group {
                let x = Double(n.velocity)
                if x >= median + 25 && x >= top { out[n] = .accent }
                else if piece == .snare && x < median * 0.55 && x < 60 { out[n] = .ghost }
            }
        }
        return out
    }

    /// Bars where a new section starts (rehearsal marks A, B, C…), guessed from the playing: the first bar played,
    /// the first bar after a break (two empty bars or more), and bars where the groove changes and stays changed (compared over four bars
    /// either side; a crash on beat 1 counts towards it; the next bar must be played too). A section is at least
    /// eight bars long, except that playing after a break always starts one.
    public static func sections(_ chart: Chart, beatsPerBar bpb: Int, barCount: Int) -> [Int] {
        sections(chart, bars: BarMap(beatsPerBar: bpb), barCount: barCount)
    }

    /// Rehearsal marks with their labels: the chart's own, else guessed (A, B, C …).
    public static func labels(_ chart: Chart, bars: BarMap, barCount: Int) -> [ChartSection] {
        if let s = chart.sections { return s.filter { $0.bar < max(1, barCount) } }
        return sections(chart, bars: bars, barCount: barCount).enumerated().map { ChartSection(bar: $0.element, label: letter($0.offset)) }
    }

    public static func sections(_ chart: Chart, bars map: BarMap, barCount: Int) -> [Int] {
        if let s = chart.sections { return s.map(\.bar).filter { $0 < barCount } }
        guard barCount > 0 else { return [] }
        func group(_ p: DrumPiece) -> String {
            switch p {
            case .hihatClosed, .hihatOpen, .hihatPedal: "hh"
            case .tom1, .tom2, .tom3, .tom4: "tom"
            case .crash, .crash2, .splash: "crash"
            case .ride, .rideBell: "ride"
            case .snare, .snareRim: "snare"
            default: p.rawValue
            }
        }
        let sig: [Set<String>] = (0..<barCount).map { b in
            Set(chart.notes(inBar: b, bars: map).map { "\(Int((($0.pos - map.start(b)) * 4).rounded())):\(group($0.piece))" })
        }
        func union(_ r: Range<Int>) -> Set<String> { r.clamped(to: 0..<barCount).reduce(into: Set<String>()) { $0.formUnion(sig[$1]) } }
        func crashOn1(_ b: Int) -> Bool {
            chart.notes(inBar: b, bars: map).contains { group($0.piece) == "crash" && abs($0.pos - map.start(b)) < 0.01 }
        }
        var out: [Int] = []
        for b in 0..<barCount where !sig[b].isEmpty {
            // a break: two or more empty bars (a single empty bar is just a pause in the groove)
            let afterBreak = b == 0 || (b >= 2 && sig[b - 1].isEmpty && sig[b - 2].isEmpty) || (b == 1 && sig[0].isEmpty)
            var score = afterBreak ? 2.0 : 0
            if !afterBreak && b >= 4 && b + 1 < barCount && !sig[b + 1].isEmpty {
                let before = union(b - 4..<b), after = union(b..<b + 4)
                let j = Double(before.intersection(after).count) / Double(max(1, before.union(after).count))
                score += 1 - j
                if crashOn1(b) { score += 0.3 }
            }
            guard score >= 0.75 else { continue }
            if let last = out.last, b - last < (afterBreak ? 2 : 8) { continue }
            out.append(b)
        }
        return out
    }

    /// "A", "B", … "Z", "AA", …
    public static func letter(_ i: Int) -> String {
        let a = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return i < 26 ? String(a[i]) : String(a[i / 26 - 1]) + String(a[i % 26])
    }
}
