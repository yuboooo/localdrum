import Foundation

/// A hit found in the song's audio by the chart maker (song seconds).
public struct AudioNote: Codable, Sendable, Hashable {
    public var t: Double
    public var piece: DrumPiece
    public var velocity: Int
    public var confidence: Double
    /// for toms: the measured pitch (Hz), so toms can be told apart over the whole song
    public var pitch: Double?
    public init(t: Double, piece: DrumPiece, velocity: Int, confidence: Double, pitch: Double? = nil) {
        self.t = t
        self.piece = piece
        self.velocity = velocity
        self.confidence = confidence
        self.pitch = pitch
    }
}

extension AudioNote {
    /// Toms by pitch over the whole song: up to three groups, split where the pitches jump by more than 15%;
    /// the highest group is tom 1. (Per piece this would be inconsistent: the same drum could change names.)
    public static func sortToms(_ notes: [AudioNote]) -> [AudioNote] {
        let pitches = notes.compactMap { [.tom1, .tom2, .tom3, .tom4].contains($0.piece) ? $0.pitch : nil }.sorted()
        guard pitches.count >= 2 else { return notes }
        // the two biggest relative jumps between neighbouring pitches, if they are real jumps
        let gaps = zip(pitches.dropFirst(), pitches).enumerated().map { ($0.offset, $0.element.0 / max(1, $0.element.1)) }
            .filter { $0.1 > 1.15 }.sorted { $0.1 > $1.1 }.prefix(2).map { pitches[$0.0] }.sorted()
        func group(_ p: Double) -> Int { gaps.filter { p > $0 }.count }          // 0 = lowest
        let top = gaps.count
        return notes.map { n in
            guard let p = n.pitch, [.tom1, .tom2, .tom3, .tom4].contains(n.piece) else { return n }
            var m = n
            switch top - group(p) {                                                  // 0 = highest
            case 0: m.piece = .tom1
            case 1: m.piece = top == 1 ? .tom3 : .tom2
            default: m.piece = .tom3
            }
            return m
        }
    }
}

/// What the chart maker has heard of a song so far: `songs/<slug>/audio.json`. Only hits and covered time ranges —
/// never the audio itself. Pieces of the song arrive as it plays; later plays fill the gaps.
public struct AudioChart: Codable, Sendable {
    public static let currentSchema = "localdrum.audiochart/1"
    public var schema = AudioChart.currentSchema
    public var duration: Double
    /// song-time ranges that have been analysed, sorted, non-overlapping
    public var covered: [[Double]] = []
    public var notes: [AudioNote] = []
    public var method: String?
    public var updatedAt = Date()

    public init(duration: Double) { self.duration = duration }

    /// share of the song analysed (0…1)
    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, covered.reduce(0) { $0 + ($1[1] - $1[0]) } / duration)
    }
    /// counts as complete when ≥ 97% is covered, or everything but the last few seconds (often silence or a fade)
    public var isComplete: Bool { progress >= 0.97 || (covered.count == 1 && covered[0][0] <= 1 && covered[0][1] >= duration - 6) }

    public func isCovered(_ t: Double) -> Bool { covered.contains { t >= $0[0] && t < $0[1] } }

    /// Recorded from the very start to `end` with no gap at all (only sample-rounding seams, `seam` s).
    public func coversWithoutGaps(to end: Double, seam: Double = 0.02) -> Bool {
        covered.count == 1 && covered[0][0] <= seam && covered[0][1] >= end - seam
    }

    /// What is still missing of the song (stretches longer than `seam`).
    public func gaps(seam: Double = 0.02) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = [], a = 0.0
        for r in covered {
            if r[0] > a + seam { out.append(a...r[0]) }
            a = max(a, r[1])
        }
        if duration > a + seam { out.append(a...duration) }
        return out
    }

    /// The first stretch of the song not analysed yet, starting at or after `t`.
    public func nextGap(after t: Double) -> ClosedRange<Double>? {
        var a = max(0, t)
        for r in covered where r[1] > a {
            if r[0] > a + 0.5 { return a...r[0] }
            a = max(a, r[1])
        }
        return a < duration - 0.5 ? a...duration : nil
    }

    /// Add one analysed piece: its hits replace any earlier ones in that range.
    /// `seam`: pieces closer than this count as continuous (a second for analysed pieces; a recording uses almost none).
    public mutating func add(from: Double, to: Double, notes new: [AudioNote], method m: String?, seam: Double = 1.0) {
        guard to > from else { return }
        notes.removeAll { $0.t >= from && $0.t < to }
        notes.append(contentsOf: new.filter { $0.t >= from && $0.t < to })
        notes.sort { $0.t < $1.t }
        var rs = covered + [[from, to]]
        rs.sort { $0[0] < $1[0] }
        var merged: [[Double]] = []
        for r in rs {
            // pieces meet with small seams: count them as continuous
            if let last = merged.last, r[0] <= last[1] + seam { merged[merged.count - 1][1] = max(last[1], r[1]) }
            else { merged.append(r) }
        }
        covered = merged
        method = m ?? method
        updatedAt = Date()
    }
}

/// Turns raw hits from audio into a clean chart: what a drummer would write down.
///
/// 1. Snap to the song's grid (sixteenths or triplets) and keep one note per drum per slot.
/// 2. Keep playable combinations supported at that instant. Repetition belongs in musical review.
public enum ChartCleanup {
    public struct Options: Sendable {
        public var minConfidence = 0.2
        public init() {}
    }


    /// Give each onset one vote, even for a chord. Follow local subdivisions
    /// through a fill without changing the feel of the surrounding groove.
    static func audioPositions(_ positions: [Double]) -> [Double] {
        let groups = Dictionary(grouping: Set(positions)) { floor($0 + 0.125) }
        var triplets = Set<Double>()
        for (beat, group) in groups {
            let offsets = group.map { $0 - beat }.filter { $0 > 0.125 }
            func cost(_ count: Double) -> Double {
                offsets.reduce(0) { $0 + abs($1 - ($1 * count).rounded() / count) }
            }
            if cost(3) + 0.02 < cost(4) { triplets.insert(beat) }
        }
        return positions.map { p in
            let count = triplets.contains(floor(p + 0.125)) ? 3.0 : 4.0
            return (p * count).rounded() / count
        }
    }

    public static func clean(_ raw: [AudioNote], grid: Grid, beatsPerBar bpb: Int, covered: (Double) -> Bool = { _ in true },
                             options o: Options = Options()) -> [ChartNote] {
        // 1. snap, one per (slot, piece)
        struct N { var pos: Double; var piece: DrumPiece; var vel: Int; var conf: Double }
        var best: [String: N] = [:]
        let eligible = raw.filter { $0.confidence >= o.minConfidence && $0.t.isFinite && covered($0.t) }
        let snapped = audioPositions(eligible.map { grid.position(at: $0.t) })
        for (a, pos) in zip(eligible, snapped) where pos >= 0 {
            let n = N(pos: pos, piece: a.piece, vel: a.velocity, conf: a.confidence)
            let key = ChartNote(pos: n.pos, piece: n.piece, velocity: 0).key
            if let old = best[key], old.conf >= n.conf { continue }
            best[key] = n
        }
        // 2. per slot: one hi-hat state, ≤ 2 hands, ≤ 2 feet
        var bySlot: [Int: [N]] = [:]
        for n in best.values { bySlot[Int((n.pos * 12).rounded()), default: []].append(n) }
        var notes: [N] = []
        for (_, ns) in bySlot {
            var slot = ns
            let hats = slot.filter { $0.piece.lane == .hihat }
            if hats.count > 1, let keep = hats.max(by: { ($0.conf, $0.piece.rawValue) < ($1.conf, $1.piece.rawValue) }) {
                slot.removeAll { $0.piece.lane == .hihat && $0.piece != keep.piece }
            }
            // A snare and a tom can be played together. Never infer a missing hand from another bar.
            func stronger(_ a: N, _ b: N) -> Bool {
                (-a.conf, a.piece.rawValue) < (-b.conf, b.piece.rawValue)
            }
            let h = slot.filter { $0.piece != .kick && $0.piece != .hihatPedal }.sorted(by: stronger)
            let f = slot.filter { $0.piece == .kick || $0.piece == .hihatPedal }.sorted(by: stronger)
            notes += Array(h.prefix(2)) + Array(f.prefix(2))
        }
        return notes.map { ChartNote(pos: $0.pos, piece: $0.piece, velocity: $0.vel) }
            .sorted { ($0.pos, $0.piece.rawValue) < ($1.pos, $1.piece.rawValue) }
    }

    /// A remake keeps the recording clock. Propose a different first bar only
    /// when repeated pairs of kicks and crash accents agree on its phase.
    static func openingBar(_ notes: [ChartNote]) -> Int? {
        var kicks = Set<Int>(), crashes = Set<Int>()
        for n in notes where n.pos == n.pos.rounded() {
            if n.piece == .kick { kicks.insert(Int(n.pos)) }
            if n.piece.lane == .crash { crashes.insert(Int(n.pos)) }
        }
        let pairs = kicks.filter { kicks.contains($0+1) && !kicks.contains($0-1) }
        let accents = crashes.intersection(kicks)
        guard pairs.count >= 8, accents.count >= 4 else { return nil }
        for phase in 1...3 {
            if pairs.filter({ $0 % 4 == phase }).count * 3 >= pairs.count * 2,
               accents.filter({ $0 % 4 == phase }).count * 2 > accents.count {
                return phase
            }
        }
        return nil
    }

    /// A beat grid from audio hits (same tracker as free play), beat 1 on the kicks and crashes, over the whole song.
    public static func beats(from notes: [AudioNote], duration: Double, beatsPerBar: Int) -> [Double]? {
        let hits = notes.filter { $0.confidence >= 0.3 }.map { Hit(t: $0.t, note: 0, velocity: $0.velocity, piece: $0.piece) }
        return Song.beats(fromTakeHits: hits, duration: duration, beatsPerBar: beatsPerBar, crashWeight: 3)
    }
}

extension SongFolder {
    public var audioFile: URL { url.appending(path: "audio.json") }
    /// the song's recording (lossless), kept for practice and re-charting
    public var recordingFile: URL { url.appending(path: "recording.m4a") }
    /// the song split in two (Demucs): its drums, and everything else — for drumless practice and listening to the drums
    public var drumsStemFile: URL { url.appending(path: "stem-drums.m4a") }
    public var musicStemFile: URL { url.appending(path: "stem-music.m4a") }
    public var hasStems: Bool {
        FileManager.default.fileExists(atPath: drumsStemFile.path) && FileManager.default.fileExists(atPath: musicStemFile.path)
    }
    public func audioChart() -> AudioChart? {
        try? SongLibrary.decoder.decode(AudioChart.self, from: Data(contentsOf: audioFile))
    }
    public func save(_ a: AudioChart) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try SongLibrary.encoder.encode(a).write(to: audioFile, options: .atomic)
    }
}

extension SongLibrary {
    /// Folder for a song (created if new).
    public static func folder(for ref: SongRef, beatsPerBar: Int = 4, root: URL = root()) throws -> SongFolder {
        if let f = folder(forSongID: ref.id, root: root) { return f }
        let f = SongFolder(url: root.appending(path: slug(ref)))
        try f.save(Song(id: ref.id, title: ref.title, artist: ref.artist, duration: ref.duration, beatsPerBar: beatsPerBar))
        return f
    }

    /// Add a piece of chart-maker output to a song and bring its draft up to date: the beat grid follows the audio
    /// until the song has a chart, and when the whole song is covered the draft becomes chart v1 (if there is none).
    /// Later pieces for a song that already has a chart become "new bars" proposals instead.
    /// Returns true when this piece completed the song's chart.
    @discardableResult
    public static func addAudio(from: Double, to: Double, notes: [AudioNote], method: String?, in folder: SongFolder) throws -> Bool {
        var song = try folder.song()
        var audio = folder.audioChart() ?? AudioChart(duration: song.duration)
        let wasComplete = audio.isComplete
        audio.add(from: from, to: to, notes: notes, method: method)
        try folder.save(audio)
        if song.currentVersion == nil, let beats = ChartCleanup.beats(from: audio.notes, duration: song.duration, beatsPerBar: song.beatsPerBar) {
            song.beats = beats
            song.beatsSource = "audio"
            try folder.save(song)
        }
        guard let grid = song.grid else { return false }
        let draft = ChartCleanup.clean(AudioNote.sortToms(audio.notes), grid: grid, beatsPerBar: song.beatsPerBar, covered: audio.isCovered)
        if song.currentVersion == nil {
            if audio.isComplete {
                let chart = Chart(version: 1, parent: nil, message: "Made from the song's audio (automatic draft)", notes: draft,
                                  recording: folder.recordingInUse)
                try FileManager.default.createDirectory(at: folder.chartsDir, withIntermediateDirectories: true)
                try encoder.encode(chart).write(to: folder.chartFile(1), options: .atomic)
                song.currentVersion = 1
                try folder.save(song)
                // takes recorded before the chart existed go into my chart now
                _ = chart
                for (f, t) in takes(forSongID: song.id).reversed() { try? addToMyChart(t, name: f.url.lastPathComponent, in: folder) }
            }
        } else if let chart = folder.currentChart() {
            // bars the chart doesn't have yet, newly heard: propose them
            let map = song.bars
            let lo = grid.position(at: from), hi = grid.position(at: to)
            let a = max(0, map.bar(at: lo)), b = map.bar(at: hi)
            if b >= a {
                var book = folder.proposals()
                for bar in a...b where map.start(bar) >= lo && map.end(bar) <= hi && chart.notes(inBar: bar, bars: map).isEmpty {
                    let ns = draft.filter { map.bar(at: $0.pos) == bar }
                    guard !ns.isEmpty else { continue }
                    let p = BarProposal(bar: bar, notes: ns, takes: ["song audio"])
                    if !book.rejected.contains(p.id) && !book.pending.contains(where: { $0.id == p.id }) { book.pending.append(p) }
                }
                book.pending.sort { $0.bar < $1.bar }
                try folder.save(book)
            }
        }
        return !wasComplete && audio.isComplete
    }

    /// The song charted again from a new analysis of its whole recording: a new version, **not in use** until the
    /// player picks it (Versions › Use). A new recording can sit a little earlier or later on the song's timeline
    /// than the one the beat grid came from (the music app's reported position and what it plays differ by its
    /// output buffering, and that changes between plays and devices). So the new hits are first lined up with the
    /// chart the grid was made with (cross-correlation, ±0.5 s, as for takes) — else every note would land a
    /// fraction of a beat off and be written as triplets. The old analysis is kept in `_legacy/`; the beat grid
    /// stays, so every version and my chart still line up. Returns the new version and the lag removed (seconds:
    /// positive = the new recording was late; move its audio by that much too).
    @discardableResult
    public static func remakeChart(notes raw: [AudioNote], method: String?, in folder: SongFolder) throws -> (version: Int, lag: Double) {
        let song = try folder.song()
        guard let grid = song.grid, let current = folder.currentChart() else { throw CocoaError(.fileReadNoSuchFile) }
        // the chart the grid came from: the first one made from the audio (else the one in use)
        let gridChart = song.beatsSource == "audio" ? (folder.chart(1) ?? current) : current
        let reference = gridChart.notes.map { (t: grid.time(atPosition: $0.pos), lane: $0.piece.lane) }
        let hits = raw.filter { $0.confidence >= 0.3 }.map { TakeCorrection.SongHit(t: $0.t, piece: $0.piece, velocity: $0.velocity) }
        let lag = TakeCorrection.globalLag(hits, reference: reference)
        let notes = raw.map { n -> AudioNote in var n = n; n.t -= lag; return n }.filter { $0.t >= 0 && $0.t < song.duration }
        let old = folder.url.appending(path: "audio.json")
        if FileManager.default.fileExists(atPath: old.path) {
            let legacy = folder.url.appending(path: "_legacy")
            try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
            try? FileManager.default.moveItem(at: old, to: legacy.appending(path: "audio-\(stamp).json"))
        }
        var audio = AudioChart(duration: song.duration)
        audio.add(from: 0, to: song.duration, notes: notes, method: method)
        try folder.save(audio)
        let draft = ChartCleanup.clean(AudioNote.sortToms(audio.notes), grid: grid, beatsPerBar: song.beatsPerBar, covered: audio.isCovered)
        let next = (folder.versions().last ?? 0) + 1
        let msg = abs(lag) >= 0.005 ? "Made again from the song's audio (lined up by \(Int((lag * 1000).rounded())) ms)"
                                    : "Made again from the song's audio"
        var chart = Chart(version: next, parent: current.version, message: msg, notes: draft, recording: folder.recordingInUse)
        chart.pickup = current.pickup
        if current.pickup == nil, song.meters == nil, song.beatsPerBar == 4, song.beatsSource == "audio" {
            chart.pickup = ChartCleanup.openingBar(draft)
        }
        try encoder.encode(chart).write(to: folder.chartFile(next), options: .atomic)
        return (next, lag)
    }

    /// The chart to show and compare against: the current version, or — while the song is still being charted —
    /// the draft from what has been heard so far.
    public static func displayChart(_ folder: SongFolder) -> (chart: Chart, isDraft: Bool)? {
        if let c = folder.currentChart() { return (c, false) }
        guard let song = try? folder.song(), let grid = song.grid, let audio = folder.audioChart() else { return nil }
        let notes = ChartCleanup.clean(AudioNote.sortToms(audio.notes), grid: grid, beatsPerBar: song.beatsPerBar, covered: audio.isCovered)
        return (Chart(version: 0, parent: nil, message: "Draft from the song's audio", notes: notes), true)
    }
}
