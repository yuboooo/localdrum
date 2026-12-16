import Foundation

/// One note of a drum chart. `pos` is in beats from the song's beat 0, quantised to sixteenths or triplets.
public struct ChartNote: Codable, Sendable, Hashable {
    public var pos: Double
    public var piece: DrumPiece
    public var velocity: Int
    // What printed drum charts say about a note besides when and which drum — the MusicXML notions, by their
    // MusicXML names. All optional: charts from recordings and older files have none.
    /// sticking: "R", "L" or "B" (both hands), printed under the note (MusicXML: words, as MuseScore writes it)
    public var sticking: String?
    /// grace strokes before the note on the same drum: 1 = flam, 2 = drag, 3 = four-stroke ruff (MusicXML: grace)
    public var grace: Int?
    /// a roll: slashes through the stem (1 = eighths, 2 = sixteenths, 3 = thirty-seconds), 0 = buzz roll
    /// (MusicXML: tremolo single / unmeasured); it lasts `length` beats
    public var tremolo: Int?
    /// how long the note is written, in beats (needed for rolls; kept from imports)
    public var length: Double?
    /// articulations and techniques, MusicXML names: accent, strong-accent, staccato, tenuto, fermata, ghost
    /// (parenthesised head), open, half-muted (half-open hi-hat), stopped (closed, +), choke
    public var marks: [String]?

    public init(pos: Double, piece: DrumPiece, velocity: Int, sticking: String? = nil, grace: Int? = nil, tremolo: Int? = nil,
                length: Double? = nil, marks: [String]? = nil) {
        self.pos = pos
        self.piece = piece
        self.velocity = velocity
        self.sticking = sticking
        self.grace = grace
        self.tremolo = tremolo
        self.length = length
        self.marks = marks
    }

    public func has(_ mark: String) -> Bool { marks?.contains(mark) == true }
    /// anything beyond drum, time and velocity
    public var isDecorated: Bool { sticking != nil || grace != nil || tremolo != nil || !(marks ?? []).isEmpty }
    /// identity for comparing charts: position (to 1/12 beat) and drum
    public var key: String { "\(Int((pos * 12).rounded())):\(piece.rawValue)" }
}

/// One version of a song's drum chart: `songs/<slug>/charts/v003.json`. Versions are never changed after writing;
/// accepting or reverting writes a new one.
public struct Chart: Codable, Sendable {
    public static let currentSchema = "localdrum.chart/1"
    public var schema = Chart.currentSchema
    public var version: Int
    public var parent: Int?
    public var createdAt: Date
    /// what made this version, in words: "first take 2026-01-01-120000", "accepted bars 9, 10", "reverted to v2"
    public var message: String
    public var notes: [ChartNote]
    /// made from the song's audio: which of its recordings (Recording 1, 2, …; see `SongFolder.recordings()`)
    public var recording: Int?
    /// dynamics, words and hairpins over the music (MusicXML: direction)
    public var directions: [ChartDirection]?
    /// rehearsal marks written into the chart (nil: guessed from the playing, see `ScoreMarks.sections`)
    public var sections: [ChartSection]?
    /// Optional short opening bar in quarters. Beat times and note positions stay fixed.
    public var pickup: Int?

    public init(version: Int, parent: Int?, createdAt: Date = Date(), message: String, notes: [ChartNote], recording: Int? = nil,
                directions: [ChartDirection]? = nil, sections: [ChartSection]? = nil) {
        self.version = version
        self.parent = parent
        self.createdAt = createdAt
        self.message = message
        self.recording = recording
        self.directions = directions?.isEmpty == true ? nil : directions?.sorted { $0.pos < $1.pos }
        self.sections = sections?.isEmpty == true ? nil : sections?.sorted { $0.bar < $1.bar }
        self.notes = notes.sorted { ($0.pos, $0.piece.rawValue) < ($1.pos, $1.piece.rawValue) }
    }

    public func notes(inBar bar: Int, beatsPerBar: Int) -> [ChartNote] {
        let lo = Double(bar * beatsPerBar), hi = Double((bar + 1) * beatsPerBar)
        return notes.filter { $0.pos >= lo - 1e-6 && $0.pos < hi - 1e-6 }
    }

    /// This chart with the given bars replaced.
    public func replacing(bars: [Int: [ChartNote]], beatsPerBar: Int) -> [ChartNote] {
        let keep = notes.filter { !bars.keys.contains(Int(floor(($0.pos + 1e-6) / Double(beatsPerBar)))) }
        return keep + bars.values.flatMap { $0 }
    }
}

public enum Quantizer {
    /// Nearest sixteenth or eighth-note triplet to a continuous beat position; straight wins unless the triplet is
    /// clearly closer (by more than `tripletBias` of a beat).
    public static func quantize(_ pos: Double, tripletBias: Double = 0.03) -> Double {
        let b = floor(pos), f = pos - b
        let q4 = (f * 4).rounded() / 4, q3 = (f * 3).rounded() / 3
        let q = abs(f - q3) + tripletBias < abs(f - q4) ? q3 : q4
        return b + q
    }

    /// Many positions at once, as a drummer writes them: each beat is either straight sixteenths or eighth-note
    /// triplets, never a mix (snapping note by note writes a beat with a sixteenth and a triplet in it whenever a
    /// note is a little late). Which one comes from the beat's notes together and from the song's feel:
    /// - straight songs (most): a beat is a triplet only if its notes fit triplets better *and* fill both triplet
    ///   off-beats — one late note is a late sixteenth, not a triplet;
    /// - triplet-feel songs (shuffles, 12/8: most off-beat notes sit on triplets): the other way round.
    public static func quantize(_ positions: [Double]) -> [Double] {
        func frac(_ p: Double, _ b: Double) -> Double { p - b }
        // the beat each note belongs to: that of its nearest sixteenth (3.97 is beat 4's downbeat)
        let beatOf = positions.map { floor(($0 * 4).rounded() / 4 + 1e-9) }
        // the song's feel, from notes clearly off the eighths
        var trip = 0, straight = 0
        for (p, b) in zip(positions, beatOf) {
            let f = frac(p, b), d4 = abs(f - (f * 4).rounded() / 4), d3 = abs(f - (f * 3).rounded() / 3)
            if abs(f) < 0.08 || abs(f - 0.5) < 0.04 { continue }       // downbeats and eighths fit both
            if d3 + 0.03 < d4 { trip += 1 } else if d4 + 0.03 < d3 { straight += 1 }
        }
        let tripletFeel = trip > straight
        var out = positions
        for (b, idx) in Dictionary(grouping: positions.indices, by: { beatOf[$0] }) {
            let fs = idx.map { frac(positions[$0], b) }
            let e4 = fs.reduce(0) { $0 + abs($1 - ($1 * 4).rounded() / 4) }
            let e3 = fs.reduce(0) { $0 + abs($1 - ($1 * 3).rounded() / 3) }
            let slots3 = Set(fs.map { Int(($0 * 3).rounded()) })
            let triplet = tripletFeel
                ? !(e4 + 0.03 * Double(fs.count) < e3)
                : e3 + 0.03 * Double(fs.count) < e4 && slots3.contains(1) && slots3.contains(2)
            for (i, f) in zip(idx, fs) { out[i] = b + (triplet ? (f * 3).rounded() / 3 : (f * 4).rounded() / 4) }
        }
        return out
    }

    /// A take's hits as chart notes on a song grid (flams and double triggers on the same slot and drum collapse
    /// into one note, keeping the loudest).
    public static func notes(from hits: [Hit], song ref: SongRef, grid: Grid) -> [ChartNote] {
        var best: [String: ChartNote] = [:]
        let timed = hits.compactMap { h in ref.songTime(h.t).map { (h, grid.position(at: $0)) } }
        for (h, pos) in zip(timed.map(\.0), quantize(timed.map(\.1))) {
            let n = ChartNote(pos: pos, piece: h.piece, velocity: h.velocity)
            if let old = best[n.key], old.velocity >= n.velocity { continue }
            best[n.key] = n
        }
        return best.values.sorted { ($0.pos, $0.piece.rawValue) < ($1.pos, $1.piece.rawValue) }
    }
}

// MARK: - comparing a take with the chart

/// How one take went against the chart, bar by bar.
public struct TakeVsChart: Sendable {
    public struct Bar: Sendable, Hashable, Identifiable {
        public var bar: Int
        public var expected: Int
        public var matched: Int
        public var missed: [ChartNote]
        public var wrongDrum: [(expected: DrumPiece, played: DrumPiece)]
        public var extra: [ChartNote]
        /// timing of matched hits relative to the chart (ms)
        public var deviationsMs: [Double]
        public var id: Int { bar }
        public var errors: Int { missed.count + wrongDrum.count + extra.count }
        /// errors per expected note (0 = played as written)
        public var errorRate: Double { Double(errors) / Double(max(1, expected)) }

        public static func == (a: Bar, b: Bar) -> Bool { a.bar == b.bar && a.matched == b.matched && a.errors == b.errors }
        public func hash(into h: inout Hasher) { h.combine(bar); h.combine(matched); h.combine(errors) }
    }
    public var bars: [Bar]
}

public enum ChartCompare {
    /// Bars fully inside the song time the take covers.
    public static func coveredBars(_ ref: SongRef, grid: Grid, beatsPerBar: Int) -> [Int] {
        coveredBars(ref, grid: grid, bars: BarMap(beatsPerBar: beatsPerBar))
    }

    public static func coveredBars(_ ref: SongRef, grid: Grid, bars map: BarMap) -> [Int] {
        var out: Set<Int> = []
        for r in ref.songRanges {
            let p0 = grid.position(at: r.lowerBound), p1 = grid.position(at: r.upperBound)
            var a = map.bar(at: p0); if abs(map.start(a) - p0) > 1e-6 { a += 1 }
            let b = map.bar(at: p1 + 1e-6) - 1
            if b >= a { out.formUnion(a...b) }
        }
        return out.sorted()
    }

    /// Note-by-note comparison: a chart note is matched by an unused hit on the same lane within `toleranceMs`;
    /// otherwise a hit on another lane at that moment makes it a wrong drum; otherwise it is missed. Hits left over
    /// are extra.
    public static func compare(take: Take, chart: Chart, song: Song, toleranceMs: Double = 70) -> TakeVsChart? {
        guard let ref = take.song, let grid = song.grid else { return nil }
        let map = song.bars
        let tol = toleranceMs / 1000
        let played: [(t: Double, piece: DrumPiece, vel: Int)] = take.hits.compactMap { h in
            ref.songTime(h.t).map { ($0, h.piece, h.velocity) }
        }
        var bars: [TakeVsChart.Bar] = []
        for bar in coveredBars(ref, grid: grid, bars: map) {
            let t0 = grid.time(atPosition: map.start(bar)) - tol
            let t1 = grid.time(atPosition: map.end(bar)) - tol
            let expected = chart.notes(inBar: bar, bars: map)
            let inBar = played.filter { $0.t >= t0 && $0.t < t1 }
            let m = NoteMatch.match(expected: expected.map { (grid.time(atPosition: $0.pos), $0.piece) },
                                    played: inBar.map { ($0.t, $0.piece) }, tolerance: tol)
            let r = TakeVsChart.Bar(
                bar: bar, expected: expected.count, matched: m.matched, missed: m.missed.map { expected[$0] },
                wrongDrum: m.wrongDrum.map { (expected[$0.expected].piece, inBar[$0.played].piece) },
                extra: m.extra.map { ChartNote(pos: Quantizer.quantize(grid.position(at: inBar[$0].t)), piece: inBar[$0].piece, velocity: inBar[$0].vel) },
                deviationsMs: m.deviationsMs)
            bars.append(r)
        }
        return TakeVsChart(bars: bars)
    }
}

// MARK: - proposals: how a take would change the chart

/// "Bar 12 as you played it" — waiting for the player to accept or reject. Identical proposals from several takes
/// collect support; a rejected one is not proposed again.
public struct BarProposal: Codable, Sendable, Hashable, Identifiable {
    public var bar: Int
    public var notes: [ChartNote]
    /// takes that played the bar exactly like this
    public var takes: [String]
    public var createdAt: Date
    public var id: String { "\(bar)#\(Self.hash(notes))" }

    public static func hash(_ notes: [ChartNote]) -> String { notes.map(\.key).sorted().joined(separator: ",") }

    public init(bar: Int, notes: [ChartNote], takes: [String], createdAt: Date = Date()) {
        self.bar = bar
        self.notes = notes
        self.takes = takes
        self.createdAt = createdAt
    }
}

/// `songs/<slug>/proposals.json`
public struct ProposalBook: Codable, Sendable {
    public var pending: [BarProposal] = []
    /// ids of rejected proposals
    public var rejected: [String] = []
    /// takes already turned into proposals (so re-opening a take doesn't count it twice)
    public var processedTakes: [String] = []
    public init() {}
}

public enum Proposals {
    /// Why a bar of a take is not proposed.
    public enum Skip: String, Sendable { case empty, sameAsChart, unsteady, rejected }

    /// Proposals from one take: for every bar the take covers completely, the bar as played — unless it is empty
    /// (you stopped), the same as the chart, or played unsteadily (median distance to the grid above `maxSpreadMs`:
    /// a guess, not a pattern).
    public static func fromTake(_ take: Take, name: String, song: Song, chart: Chart?, book: ProposalBook,
                                reference: [(t: Double, lane: Lane)] = [],
                                maxSpreadMs: Double = 35) -> (proposals: [BarProposal], skipped: [Int: Skip]) {
        guard let ref = take.song, let grid = song.grid else { return ([], [:]) }
        let map = song.bars
        // the take as meant: latency and lean removed, matched to the chart, snapped, cleaned (TakeCorrection)
        let notes = TakeCorrection.notes(take, song: song, chart: chart, reference: reference)?.notes
            ?? Quantizer.notes(from: take.hits, song: ref, grid: grid)
        let lag = TakeCorrection.globalLag(TakeCorrection.songHits(take), reference: reference)
        let lean = lag + TakeCorrection.lean(TakeCorrection.clean(TakeCorrection.songHits(take, lag: lag)).kept, grid: grid)
        var out: [BarProposal] = []
        var skipped: [Int: Skip] = [:]
        for bar in ChartCompare.coveredBars(ref, grid: grid, bars: map) {
            let lo = map.start(bar), hi = map.end(bar)
            let mine = notes.filter { $0.pos >= lo - 1e-6 && $0.pos < hi - 1e-6 }
            guard !mine.isEmpty else { skipped[bar] = .empty; continue }
            if let chart, BarProposal.hash(chart.notes(inBar: bar, bars: map)) == BarProposal.hash(mine) {
                skipped[bar] = .sameAsChart
                continue
            }
            // steadiness: how far the raw hits were from where they were quantised to
            let raw = take.hits.compactMap { h -> Double? in
                guard let st = ref.songTime(h.t).map({ $0 - lean }) else { return nil }
                let p = grid.position(at: st)
                guard p >= lo - 0.1 && p < hi - 0.1 else { return nil }
                return abs(grid.time(atPosition: Quantizer.quantize(p)) - st) * 1000
            }.sorted()
            if !raw.isEmpty && raw[raw.count / 2] > maxSpreadMs { skipped[bar] = .unsteady; continue }
            let p = BarProposal(bar: bar, notes: mine, takes: [name])
            if book.rejected.contains(p.id) { skipped[bar] = .rejected; continue }
            out.append(p)
        }
        return (out, skipped)
    }

    /// Add a take's proposals to the book (merging identical ones) — once per take.
    public static func merge(_ new: [BarProposal], take name: String, into book: inout ProposalBook) {
        guard !book.processedTakes.contains(name) else { return }
        book.processedTakes.append(name)
        for p in new {
            if let i = book.pending.firstIndex(where: { $0.id == p.id }) {
                if !book.pending[i].takes.contains(name) { book.pending[i].takes.append(name) }
            } else {
                book.pending.append(p)
            }
        }
        book.pending.sort { ($0.bar, -$0.takes.count) < ($1.bar, -$1.takes.count) }
    }
}

// MARK: - trouble spots and exercises

public enum PracticeLanes: String, Codable, Sendable, CaseIterable, Identifiable {
    case all, hands, feet
    public var id: String { rawValue }
    public var name: String { switch self { case .all: "Full kit"; case .hands: "Hands only"; case .feet: "Feet only" } }
    public func includes(_ p: DrumPiece) -> Bool {
        let foot = p == .kick || p == .hihatPedal
        switch self {
        case .all: return true
        case .hands: return !foot
        case .feet: return foot
        }
    }
}

/// A short loop from a song's chart to practise on its own.
public struct Exercise: Codable, Sendable, Hashable, Identifiable {
    public var songID: String
    public var songTitle: String
    public var firstBar: Int
    public var bars: Int
    public var beatsPerBar: Int
    /// the song's tempo
    public var baseBPM: Double
    /// 0.5 … 1.0
    public var speed: Double
    public var lanes: PracticeLanes
    /// notes relative to the loop start (pos 0 = first beat of `firstBar`)
    public var notes: [ChartNote]
    public var id: String { "\(songID)#\(firstBar)+\(bars)@\(speed)/\(lanes.rawValue)" }

    public var bpm: Double { (baseBPM * speed).rounded() }
    public var loopBeats: Int { bars * beatsPerBar }
    public var title: String {
        let range = bars == 1 ? "Bar \(firstBar + 1)" : "Bars \(firstBar + 1)–\(firstBar + bars)"
        return "\(range) · \(Int((speed * 100).rounded()))% · \(lanes.name)"
    }

    public init(song: Song, chart: Chart, firstBar: Int, bars: Int, speed: Double, lanes: PracticeLanes) {
        songID = song.id
        songTitle = song.title
        self.firstBar = firstBar
        self.bars = bars
        beatsPerBar = song.beatsPerBar
        baseBPM = song.bpm ?? 100
        self.speed = speed
        self.lanes = lanes
        let map = song.bars
        let start = map.start(firstBar), end = map.start(firstBar + bars)
        notes = chart.notes.filter { $0.pos >= start - 1e-6 && $0.pos < end - 1e-6 && lanes.includes($0.piece) }
            .map { var n = $0; n.pos -= start; return n }
    }
}

/// A place in a song that keeps going wrong, with the exercises that should help.
public struct TroubleSpot: Sendable, Hashable, Identifiable {
    public var firstBar: Int
    public var bars: Int
    /// takes (of the recent ones covering these bars) that had trouble here
    public var badTakes: Int
    public var takes: Int
    /// "Tom 1 missed", "extra kick", "wrong drum on crash", "late"
    public var problem: String
    public var exercises: [Exercise]
    public var id: Int { firstBar }
}

public enum Coach {
    /// Trouble spots from recent comparisons (newest first): bars with an error rate ≥ `threshold` (or two errors
    /// and ≥ 10%, or hits more than 30 ms off on average) in at least two takes and at least half of the takes covering them.
    /// Neighbouring bad bars are grouped (up to 4 bars).
    public static func troubleSpots(_ recent: [TakeVsChart], song: Song, chart: Chart, threshold: Double = 0.25,
                                    maxTakes: Int = 5) -> [TroubleSpot] {
        let takes = Array(recent.prefix(maxTakes))
        var perBar: [Int: [TakeVsChart.Bar]] = [:]
        for t in takes { for b in t.bars where b.expected > 0 { perBar[b.bar, default: []].append(b) } }
        func bad(_ b: TakeVsChart.Bar) -> Bool {
            let late = b.deviationsMs.isEmpty ? 0 : abs(b.deviationsMs.reduce(0, +) / Double(b.deviationsMs.count))
            return b.errorRate >= threshold || (b.errors >= 2 && b.errorRate >= 0.1) || late > 30
        }
        let badBars = perBar.filter { _, bs in
            let n = bs.filter(bad).count
            return n >= 2 && Double(n) >= Double(bs.count) / 2
        }.keys.sorted()
        // group neighbours
        var groups: [[Int]] = []
        for b in badBars {
            if let last = groups.last?.last, b == last + 1, groups[groups.count - 1].count < 4 { groups[groups.count - 1].append(b) }
            else { groups.append([b]) }
        }
        return groups.map { g in
            let rows = g.flatMap { perBar[$0] ?? [] }
            let covering = g.map { perBar[$0]?.count ?? 0 }.max() ?? 0
            let badCount = g.map { b in perBar[b]?.filter(bad).count ?? 0 }.max() ?? 0
            let problem = describe(rows)
            let wrong: [ChartNote] = rows.flatMap { (r: TakeVsChart.Bar) -> [ChartNote] in r.missed + r.extra }
            let feet = wrong.filter { (n: ChartNote) -> Bool in PracticeLanes.feet.includes(n.piece) }.count
            let all = wrong.count
            var ex = [Exercise(song: song, chart: chart, firstBar: g[0], bars: g.count, speed: 0.7, lanes: .all)]
            if all > 0 && feet * 2 >= all {
                ex.insert(Exercise(song: song, chart: chart, firstBar: g[0], bars: g.count, speed: 0.7, lanes: .feet), at: 0)
            } else if all > 0 && feet * 4 <= all {
                ex.insert(Exercise(song: song, chart: chart, firstBar: g[0], bars: g.count, speed: 0.7, lanes: .hands), at: 0)
            }
            ex.append(Exercise(song: song, chart: chart, firstBar: g[0], bars: g.count, speed: 0.85, lanes: .all))
            ex.append(Exercise(song: song, chart: chart, firstBar: g[0], bars: g.count, speed: 1.0, lanes: .all))
            return TroubleSpot(firstBar: g[0], bars: g.count, badTakes: badCount, takes: covering, problem: problem, exercises: ex)
        }
    }

    /// The most common problem in words.
    static func describe(_ rows: [TakeVsChart.Bar]) -> String {
        var counts: [String: Int] = [:]
        for r in rows {
            for n in r.missed { counts["\(n.piece.lane.name) missed", default: 0] += 1 }
            for n in r.extra { counts["Extra \(n.piece.lane.name.lowercased())", default: 0] += 1 }
            for w in r.wrongDrum { counts["\(w.played.lane.name) instead of \(w.expected.lane.name.lowercased())", default: 0] += 1 }
        }
        let devs = rows.flatMap(\.deviationsMs)
        let mean = devs.isEmpty ? 0 : devs.reduce(0, +) / Double(devs.count)
        if let top = counts.max(by: { $0.value < $1.value }), top.value >= 2 { return top.key }
        if abs(mean) > 20 { return mean > 0 ? "Late (\(Int(mean)) ms)" : "Rushing (\(Int(-mean)) ms early)" }
        return counts.max(by: { $0.value < $1.value })?.key ?? "Uneven"
    }
}

// MARK: - matching played hits to expected notes

public enum NoteMatch {
    public struct Result: Sendable {
        public var matched = 0
        public var missed: [Int] = []                       // indices into expected
        public var wrongDrum: [(expected: Int, played: Int)] = []
        public var extra: [Int] = []                        // indices into played
        public var deviationsMs: [Double] = []
        public var expected = 0
        public var score: Double { Double(matched) / Double(max(1, expected)) }
    }

    /// An expected note is matched by an unused played hit on the same lane within `tolerance` (s); otherwise a hit on
    /// another lane at that moment makes it a wrong drum; otherwise it is missed. Played hits left over are extra.
    public static func match(expected: [(t: Double, piece: DrumPiece)], played: [(t: Double, piece: DrumPiece)],
                             tolerance: Double) -> Result {
        var r = Result()
        r.expected = expected.count
        var used = Set<Int>()
        var unmatched: [Int] = []
        func closest(_ t: Double, _ ok: (Int) -> Bool) -> Int? {
            played.indices.filter { !used.contains($0) && abs(played[$0].t - t) <= tolerance && ok($0) }
                .min { abs(played[$0].t - t) < abs(played[$1].t - t) }
        }
        for (i, e) in expected.enumerated() {
            if let j = closest(e.t, { played[$0].piece.lane == e.piece.lane }) {
                used.insert(j)
                r.matched += 1
                r.deviationsMs.append((played[j].t - e.t) * 1000)
            } else {
                unmatched.append(i)
            }
        }
        for i in unmatched {
            if let j = closest(expected[i].t, { _ in true }) {
                used.insert(j)
                r.wrongDrum.append((i, j))
            } else {
                r.missed.append(i)
            }
        }
        r.extra = played.indices.filter { !used.contains($0) }
        return r
    }
}
