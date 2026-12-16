import Foundation

/// Directions over the music, as MusicXML has them.
public struct ChartDirection: Codable, Sendable, Hashable {
    /// beats from the start
    public var pos: Double
    /// "dynamics" (text: ppp … fff, sfz, fp …), "words" (any text: "Groove", "Fill", "Ride on the bell"),
    /// "wedge" (text: crescendo, diminuendo, stop)
    public var kind: String
    public var text: String
    public init(pos: Double, kind: String, text: String) { self.pos = pos; self.kind = kind; self.text = text }

    /// MIDI velocity for a dynamic, as MuseScore plays them (its default dynamics velocities).
    public static let velocity: [String: Int] = ["pppppp": 1, "ppppp": 5, "pppp": 10, "ppp": 16, "pp": 33, "p": 49, "mp": 64,
                                                 "mf": 80, "f": 96, "ff": 112, "fff": 126, "ffff": 127, "fffff": 127, "ffffff": 127,
                                                 "sf": 112, "sfz": 112, "sffz": 126, "fz": 112, "rf": 112, "rfz": 112, "fp": 96, "pf": 49]
}

/// A rehearsal mark written into a chart: a boxed letter (or any label) over a bar.
public struct ChartSection: Codable, Sendable, Hashable {
    /// 0-based bar
    public var bar: Int
    public var label: String
    public init(bar: Int, label: String) { self.bar = bar; self.label = label }
}

/// A time signature from a bar on (MusicXML: time). 4/4, 3/4, 6/8, 7/8, 5/4, 12/8 …
public struct MeterChange: Codable, Sendable, Hashable {
    /// 0-based bar it starts at
    public var bar: Int
    public var beats: Int
    public var beatType: Int
    public init(bar: Int, beats: Int, beatType: Int) { self.bar = bar; self.beats = beats; self.beatType = beatType }
    /// the bar's length in quarter notes (positions in charts are in quarter notes)
    public var quarters: Double { Double(beats) * 4 / Double(max(1, beatType)) }
    public var text: String { "\(beats)/\(beatType)" }
    /// how the bar's eighths group into beats, for beaming and counting: 6/8 → [3, 3], 7/8 → [2, 2, 3], 4/4 → [1, 1, 1, 1]
    /// (in units of the bar's beat type)
    public var groups: [Int] {
        guard beatType == 8 || beatType == 16 else { return Array(repeating: 1, count: beats) }
        if beats % 3 == 0 && beats > 3 { return Array(repeating: 3, count: beats / 3) }       // compound: 6/8, 9/8, 12/8
        if beats <= 3 { return [beats] }
        if beats % 2 == 0 { return Array(repeating: 2, count: beats / 2) }                    // 4/8, 8/8: twos
        // 5/8, 7/8, 11/8: twos, then a three at the end (the common grouping)
        return Array(repeating: 2, count: (beats - 3) / 2) + [3]
    }
}

/// A tempo from a beat on (MusicXML: metronome / sound tempo). In quarter notes per minute.
public struct TempoChange: Codable, Sendable, Hashable {
    public var pos: Double
    public var bpm: Double
    public init(pos: Double, bpm: Double) { self.pos = pos; self.bpm = bpm }
}

/// Where bars start and how long they are, when the time signature can change. Positions are in quarter notes
/// from the song's beat 0 (as chart notes are).
public struct BarMap: Sendable, Hashable {
    public let changes: [MeterChange]
    private let starts: [Double]          // start of each change's first bar

    public init(beatsPerBar: Int, changes: [MeterChange]? = nil) {
        var c = (changes ?? []).sorted { $0.bar < $1.bar }
        if c.first?.bar != 0 { c.insert(MeterChange(bar: 0, beats: beatsPerBar, beatType: 4), at: 0) }
        // one change per bar (the last one given wins)
        var seen: [Int: MeterChange] = [:]
        for m in c { seen[m.bar] = m }
        c = seen.values.sorted { $0.bar < $1.bar }
        self.changes = c
        var s: [Double] = [0]
        for i in 1..<max(1, c.count) { s.append(s[i - 1] + Double(c[i].bar - c[i - 1].bar) * c[i - 1].quarters) }
        starts = s
    }

    /// uniform bars (one time signature throughout)?
    public var isUniform: Bool { changes.count == 1 && changes[0].beatType == 4 }

    private func index(ofBar b: Int) -> Int { (changes.lastIndex { $0.bar <= b }) ?? 0 }

    public func meter(_ bar: Int) -> MeterChange { changes[index(ofBar: bar)] }
    public func length(_ bar: Int) -> Double { meter(bar).quarters }
    public func start(_ bar: Int) -> Double {
        let i = index(ofBar: bar)
        return starts[i] + Double(bar - changes[i].bar) * changes[i].quarters
    }
    public func end(_ bar: Int) -> Double { start(bar + 1) }
    /// the bar a position falls in (positions before 0 are in bar -1, -2, … of the first time signature)
    public func bar(at pos: Double) -> Int {
        let p = pos + 1e-6
        if p < 0 { return Int(floor(p / changes[0].quarters)) }
        let i = (starts.lastIndex { $0 <= p }) ?? 0
        return changes[i].bar + Int(floor((p - starts[i]) / changes[i].quarters))
    }
    /// position within its bar
    public func inBar(_ pos: Double) -> Double { pos - start(bar(at: pos)) }
    /// a time signature change at this bar (not counting bar 0)?
    public func changes(at bar: Int) -> Bool { bar > 0 && changes.contains { $0.bar == bar } }
}

extension Chart {
    public func notes(inBar bar: Int, bars: BarMap) -> [ChartNote] {
        let lo = bars.start(bar), hi = bars.end(bar)
        return notes.filter { $0.pos >= lo - 1e-6 && $0.pos < hi - 1e-6 }
    }
}
