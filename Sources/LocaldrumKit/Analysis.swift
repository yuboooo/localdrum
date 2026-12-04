import Foundation

/// How strictly hits are judged. Windows are ± milliseconds from the nearest grid slot.
public enum Strictness: String, Codable, Sendable, CaseIterable, Identifiable {
    case relaxed, normal, strict
    public var id: String { rawValue }
    public var name: String { rawValue.capitalized }
    /// in time (green)
    public var tight: Double { switch self { case .relaxed: 20; case .normal: 15; case .strict: 8 } }
    /// close (yellow); beyond is off (red)
    public var close: Double { switch self { case .relaxed: 45; case .normal: 35; case .strict: 20 } }

    public func grade(_ deviationMs: Double) -> TimingGrade {
        let a = abs(deviationMs)
        return a <= tight ? .inTime : a <= close ? .close : .off
    }
}

public enum TimingGrade: String, Codable, Sendable { case inTime, close, off }

/// A hit placed on the grid.
public struct HitTiming: Codable, Sendable, Hashable {
    public var hit: Hit
    /// + late, − early
    public var deviationMs: Double
    public var beat: Int
    public var sub: Int
    public var grade: TimingGrade
}

public struct TimingStats: Codable, Sendable, Hashable {
    public var count: Int
    /// average deviation: + you tend to be late, − early
    public var meanMs: Double
    /// spread of the deviation: lower is steadier
    public var sdMs: Double
    /// share of hits graded in time (0…1)
    public var inTime: Double
    public var close: Double
    public var meanVelocity: Double
    public var sdVelocity: Double

    public static let empty = TimingStats(count: 0, meanMs: 0, sdMs: 0, inTime: 0, close: 0, meanVelocity: 0, sdVelocity: 0)

    init(_ items: [HitTiming]) {
        count = items.count
        guard !items.isEmpty else { self = .empty; return }
        let d = items.map(\.deviationMs), v = items.map { Double($0.hit.velocity) }
        meanMs = Self.mean(d)
        sdMs = Self.sd(d)
        inTime = Double(items.filter { $0.grade == .inTime }.count) / Double(count)
        close = Double(items.filter { $0.grade == .close }.count) / Double(count)
        meanVelocity = Self.mean(v)
        sdVelocity = Self.sd(v)
    }

    init(count: Int, meanMs: Double, sdMs: Double, inTime: Double, close: Double, meanVelocity: Double, sdVelocity: Double) {
        self.count = count
        self.meanMs = meanMs
        self.sdMs = sdMs
        self.inTime = inTime
        self.close = close
        self.meanVelocity = meanVelocity
        self.sdVelocity = sdVelocity
    }

    static func mean(_ x: [Double]) -> Double { x.isEmpty ? 0 : x.reduce(0, +) / Double(x.count) }
    static func sd(_ x: [Double]) -> Double {
        guard x.count > 1 else { return 0 }
        let m = mean(x)
        return (x.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(x.count - 1)).squareRoot()
    }
}

public struct LaneStats: Codable, Sendable, Hashable, Identifiable {
    public var lane: Lane
    public var stats: TimingStats
    public var id: Lane { lane }
}

public struct BarStats: Codable, Sendable, Hashable, Identifiable {
    public var bar: Int
    public var start: Double
    public var bpm: Double
    public var stats: TimingStats
    public var id: Int { bar }
}

/// The full timing report for a take.
public struct TakeAnalysis: Codable, Sendable {
    public var mode: PracticeMode
    public var strictness: Strictness
    /// the beat grid used for judging (clicks, or the tracked beat in free play)
    public var beats: [Double]
    public var subdivision: Int
    public var beatsPerBar: Int
    public var bpm: Double
    public var bpmStart: Double
    public var bpmEnd: Double
    public var hits: [HitTiming]
    public var overall: TimingStats
    public var lanes: [LaneStats]
    public var bars: [BarStats]

    /// One-line summary, e.g. "82% in time · 6 ms late · ±11 ms · 118 BPM".
    public var summary: String {
        let tendency = abs(overall.meanMs) < 1 ? "centred" :
            String(format: "%.0f ms %@", abs(overall.meanMs), overall.meanMs > 0 ? "late" : "early")
        return String(format: "%.0f%% in time · %@ · ±%.0f ms · %.0f BPM", overall.inTime * 100, tendency, overall.sdMs, bpm)
    }
}

public enum Analyzer {
    /// Analyse a take: build the grid (clicks, or beat tracking for free play) and judge every hit against it.
    /// Returns nil when there is too little to judge (fewer than 2 clicks / too few hits to find a beat).
    public static func analyze(_ take: Take, strictness: Strictness = .normal) -> TakeAnalysis? {
        let beats: [Double]
        switch take.mode {
        case .click:
            beats = take.clicks.map(\.t).sorted()
        case .free:
            guard let r = BeatTracker.track(take.hits) else { return nil }
            beats = r.beats
        }
        guard let grid = Grid(beats: beats, subdivision: take.subdivision) else { return nil }
        return analyze(hits: take.hits, grid: grid, mode: take.mode, beatsPerBar: take.beatsPerBar, strictness: strictness)
    }

    public static func analyze(hits: [Hit], grid: Grid, mode: PracticeMode, beatsPerBar: Int,
                               strictness: Strictness) -> TakeAnalysis {
        let timed = hits.sorted { $0.t < $1.t }.map { h in
            let s = grid.nearest(h.t)
            let d = (h.t - s.time) * 1000
            return HitTiming(hit: h, deviationMs: d, beat: s.beat, sub: s.sub, grade: strictness.grade(d))
        }
        let lanes = Dictionary(grouping: timed) { $0.hit.piece.lane }
            .map { LaneStats(lane: $0.key, stats: TimingStats($0.value)) }
            .sorted { $0.lane < $1.lane }
        let bpb = max(1, beatsPerBar)
        let bars = Dictionary(grouping: timed) { Int(floor(Double($0.beat) / Double(bpb))) }
            .map { bar, items -> BarStats in
                let start = grid.time(ofBeat: bar * bpb)
                let end = grid.time(ofBeat: bar * bpb + bpb)
                return BarStats(bar: bar, start: start, bpm: 60 * Double(bpb) / max(1e-6, end - start), stats: TimingStats(items))
            }
            .sorted { $0.bar < $1.bar }
        let b = grid.beats
        let periods = zip(b.dropFirst(), b).map { $0 - $1 }
        let mean = periods.reduce(0, +) / Double(max(1, periods.count))
        func edgeBPM(_ ps: ArraySlice<Double>) -> Double { ps.isEmpty ? 60 / mean : 60 / (ps.reduce(0, +) / Double(ps.count)) }
        return TakeAnalysis(
            mode: mode, strictness: strictness, beats: b, subdivision: grid.subdivision, beatsPerBar: bpb,
            bpm: 60 / mean, bpmStart: edgeBPM(periods.prefix(8)), bpmEnd: edgeBPM(periods.suffix(8)),
            hits: timed, overall: TimingStats(timed), lanes: lanes, bars: bars)
    }
}
