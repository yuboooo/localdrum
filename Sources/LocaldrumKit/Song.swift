import Foundation

/// The song that was playing during a take, and how take time maps to song time.
public struct SongRef: Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var artist: String
    public var duration: Double

    /// A stretch of the take during which the song played without a jump: song time = take time + offset.
    /// A seek or a pause starts a new segment.
    public struct Segment: Codable, Sendable, Hashable {
        public var from: Double
        public var to: Double
        public var offset: Double
        /// song seconds per take second (< 1 when the song was slowed down); song time = take time · rate + offset
        public var rate: Double?
        public init(from: Double, to: Double, offset: Double, rate: Double? = nil) {
            self.from = from
            self.to = to
            self.offset = offset
            self.rate = rate
        }
        public func songTime(_ t: Double) -> Double { t * (rate ?? 1) + offset }
    }
    public var segments: [Segment]

    public init(id: String, title: String, artist: String, duration: Double, segments: [Segment] = []) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.segments = segments
    }

    /// Song time of a take time, or nil when the song wasn't playing then.
    public func songTime(_ takeTime: Double) -> Double? {
        segments.first { takeTime >= $0.from - 0.05 && takeTime <= $0.to + 0.05 }.map { $0.songTime(takeTime) }
    }

    /// Song-time ranges this take covers.
    public var songRanges: [ClosedRange<Double>] { segments.map { $0.songTime($0.from)...$0.songTime($0.to) } }

    /// Builds segments from (take time, song position) samples taken while the song played.
    /// Samples whose offset jumps by more than `jump` seconds start a new segment; each segment's offset is the
    /// median of its samples (robust against the occasional late poll).
    public static func segments(from samples: [(take: Double, song: Double)], jump: Double = 0.25) -> [Segment] {
        var out: [Segment] = []
        var group: [(take: Double, song: Double)] = []
        func flush() {
            guard group.count >= 2 else { group = []; return }
            let offs = group.map { $0.song - $0.take }.sorted()
            out.append(Segment(from: group.first!.take, to: group.last!.take, offset: offs[offs.count / 2]))
            group = []
        }
        for s in samples.sorted(by: { $0.take < $1.take }) {
            if let last = group.last, abs((s.song - s.take) - (last.song - last.take)) > jump { flush() }
            group.append(s)
        }
        flush()
        return out
    }
}

/// A song in the library: `songs/<slug>/song.json`. Its beat grid lives here (shared by every chart version).
public struct Song: Codable, Sendable, Hashable, Identifiable {
    public static let currentSchema = "localdrum.song/1"
    public var schema = Song.currentSchema
    public var id: String
    public var title: String
    public var artist: String
    public var duration: Double
    public var createdAt: Date
    /// beat times in song seconds; beat 0 is a downbeat
    public var beats: [Double]
    public var beatsPerBar: Int
    /// where the beat grid came from: "take <name>", "audio", …
    public var beatsSource: String?
    /// chart version in use (nil: no chart yet)
    public var currentVersion: Int?
    /// "my chart" — the song as you play it, built from your takes — version in use (nil: none yet)
    public var myVersion: Int?
    /// time signature changes (nil: `beatsPerBar`/4 throughout). `beatsPerBar` is the first bar's length in quarters.
    public var meters: [MeterChange]?
    /// tempo changes of a chart without a recording (its beats are made from these; nil: one tempo)
    public var tempos: [TempoChange]?

    public init(id: String, title: String, artist: String, duration: Double, createdAt: Date = Date(),
                beats: [Double] = [], beatsPerBar: Int = 4, beatsSource: String? = nil, currentVersion: Int? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.createdAt = createdAt
        self.beats = beats
        self.beatsPerBar = beatsPerBar
        self.beatsSource = beatsSource
        self.currentVersion = currentVersion
    }

    public var grid: Grid? { Grid(beats: beats, subdivision: 4) }
    public var bpm: Double? {
        guard beats.count > 1 else { return nil }
        return 60 * Double(beats.count - 1) / (beats.last! - beats.first!)
    }
    /// Rebar a uniform recording for preview or use, leaving user-authored meters alone.
    public func displaying(pickup: Int?, replacing old: Int?) -> Song {
        func map(_ n: Int?) -> [MeterChange]? {
            guard let n, n > 0, n < beatsPerBar else { return nil }
            return [MeterChange(bar: 0, beats: n, beatType: 4), MeterChange(bar: 1, beats: beatsPerBar, beatType: 4)]
        }
        var copy = self
        if meters == nil || meters == map(old) { copy.meters = map(pickup) }
        return copy
    }

    /// where bars start, with the time signature changes
    public var bars: BarMap { BarMap(beatsPerBar: beatsPerBar, changes: meters) }
    public var barCount: Int {
        guard let g = grid else { return 0 }
        let end = g.position(at: duration), b = bars
        let last = b.bar(at: end)
        return max(0, abs(b.start(last) - end) < 1e-3 ? last : last + 1)
    }

    /// Beat times for a chart without a recording: one per quarter note from 0 to `quarters`, at the tempo map.
    public static func beats(quarters: Double, tempos: [TempoChange]) -> [Double] {
        let t = tempos.sorted { $0.pos < $1.pos }
        var out: [Double] = [0], time = 0.0
        let n = Int(ceil(quarters - 1e-6))
        for q in 0..<max(1, n) {
            let bpm = t.last { $0.pos <= Double(q) + 1e-6 }?.bpm ?? t.first?.bpm ?? 120
            time += 60 / max(20, min(400, bpm))
            out.append((time * 10000).rounded() / 10000)
        }
        return out
    }
}

extension Song {
    /// A beat grid for a song from one take played along with it: beat tracking on the hits in song time, beat 1
    /// where the kicks and crashes are, extended over the whole song with the edge tempo.
    public static func beats(fromTakeHits hits: [Hit], duration: Double, beatsPerBar: Int, crashWeight: Double = 1.5) -> [Double]? {
        guard let r = BeatTracker.track(hits), let grid = Grid(beats: r.beats, subdivision: 1) else { return nil }
        // which beat is "1"
        var score = [Double](repeating: 0, count: beatsPerBar)
        for h in hits {
            let s = grid.nearest(h.t)
            guard abs(h.t - s.time) < 0.06 else { continue }
            let w: Double = h.piece == .kick ? 1 : (h.piece.lane == .crash ? crashWeight : 0)
            score[((s.beat % beatsPerBar) + beatsPerBar) % beatsPerBar] += w
        }
        let phase = score.indices.max { score[$0] < score[$1] } ?? 0
        // extend back to ≤ 0 s and forward to the end, starting on a downbeat
        var k = phase
        while grid.time(ofBeat: k) > 0 { k -= beatsPerBar }
        var out: [Double] = []
        while grid.time(ofBeat: k) <= duration + 1 {
            out.append((grid.time(ofBeat: k) * 10000).rounded() / 10000)
            k += 1
        }
        return out.count >= 2 ? out : nil
    }
}
