import Foundation

/// Changing a chart by hand or with an agent, and charts that don't come from a recording.
///
/// Every change is a new version that is **not** put in use: the player compares it with the one in use (notes
/// added in green, removed in red) and picks. Versions are never rewritten.
extension SongLibrary {
    /// A new version of the song's chart (`line: .song`) or of my chart (`.mine`) with these notes, not in use.
    /// `bars`: only these bars change (the notes given are for them; notes outside them are ignored); nil: the
    /// whole chart is replaced. Returns the new version number.
    @discardableResult
    public static func propose(_ notes: [ChartNote], bars: ClosedRange<Int>? = nil, message: String, in folder: SongFolder,
                               line: Line = .song, directions: [ChartDirection]? = nil, sections: [ChartSection]? = nil, pickup: Int? = nil) throws -> Int {
        let song = try folder.song()
        let map = song.bars
        let current = line == .song ? folder.currentChart() : folder.currentMyChart()
        func barOf(_ p: Double) -> Int { map.bar(at: p) }
        var out: [ChartNote]
        if let bars {
            out = (current?.notes ?? []).filter { !bars.contains(barOf($0.pos)) } + notes.filter { bars.contains(barOf($0.pos)) }
        } else {
            out = notes
        }
        // one note per drum per slot, within the song, on the grid the notation can write (sixteenths / triplets)
        var seen = Set<String>()
        out = out.filter { $0.pos >= 0 }.map { var n = $0; n.velocity = max(1, min(127, n.velocity)); return n }
            .filter { seen.insert($0.key).inserted }
        let versions = line == .song ? folder.versions() : folder.myVersions()
        let next = (versions.last ?? 0) + 1
        // directions and rehearsal marks: the ones given replace those of the bars changed (all of them without `bars`)
        func keep<T>(_ old: [T]?, _ new: [T]?, at: (T) -> Int) -> [T]? {
            guard let new else { return old }
            guard let bars else { return new }
            return (old ?? []).filter { !bars.contains(at($0)) } + new.filter { bars.contains(at($0)) }
        }
        let dirs = keep(current?.directions, directions) { barOf($0.pos) }
        let secs = keep(current?.sections, sections) { $0.bar }
        var chart = Chart(version: next, parent: current?.version, message: message, notes: out, directions: dirs, sections: secs)
        chart.pickup = pickup ?? current?.pickup
        let dir = line == .song ? folder.chartsDir : folder.myChartsDir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try encoder.encode(chart).write(to: line == .song ? folder.chartFile(next) : folder.myChartFile(next), options: .atomic)
        // the very first chart of a song goes straight into use (there is nothing to compare it with)
        if current == nil {
            var s = song
            if line == .song { s.currentVersion = next } else { s.myVersion = next }
            try folder.save(s)
        }
        return next
    }

    /// A chart that isn't made from a recording: written from scratch, imported, an exercise. Its grid is a
    /// steady tempo; it has no song audio (practice it with the click). `id` is `local:<uuid>`.
    public static func newChart(title: String, artist: String = "", bpm: Double, beatsPerBar: Int = 4, bars: Int,
                                notes: [ChartNote] = [], message: String = "New chart", source: String? = nil,
                                meters: [MeterChange]? = nil, tempos: [TempoChange]? = nil,
                                directions: [ChartDirection]? = nil, sections: [ChartSection]? = nil,
                                root: URL = root()) throws -> SongFolder {
        let id = "local:" + UUID().uuidString.lowercased()
        let ref = SongRef(id: id, title: title, artist: artist, duration: 0, segments: [])
        var folder = SongFolder(url: root.appending(path: slug(ref)))
        var n = 2
        while FileManager.default.fileExists(atPath: folder.url.path) {
            folder = SongFolder(url: root.appending(path: slug(ref) + "-\(n)")); n += 1
        }
        let first = meters?.first { $0.bar == 0 }
        var song = Song(id: id, title: title, artist: artist, duration: 0, beatsPerBar: first.map { max(1, Int($0.quarters.rounded())) } ?? beatsPerBar,
                        beatsSource: source ?? "tempo \(Int(bpm.rounded()))")
        song.meters = meters.flatMap { m in m.count == 1 && m[0].bar == 0 && m[0].beatType == 4 ? nil : m }
        let t = (tempos?.isEmpty == false ? tempos! : [TempoChange(pos: 0, bpm: bpm)])
        song.tempos = t.count > 1 || t[0].pos != 0 ? t : nil
        retime(&song, bars: bars, tempos: t)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.save(song)
        let v = try propose(notes, message: message, in: folder, directions: directions, sections: sections)
        song.currentVersion = v
        try folder.save(song)
        return folder
    }

    /// beats and duration of a chart without a recording, for `bars` bars at its tempo map
    static func retime(_ song: inout Song, bars: Int, tempos: [TempoChange]) {
        let quarters = song.bars.end(max(1, bars) - 1)
        song.beats = Song.beats(quarters: quarters, tempos: tempos)
        // ends exactly where the last bar does (a bar of 7/8 ends between two quarter beats)
        song.duration = Grid(beats: song.beats, subdivision: 4)?.time(atPosition: quarters) ?? (song.beats.last ?? 0)
    }

    /// Longer or shorter: a chart without audio grows by whole bars (to fit notes written past its end).
    public static func resize(_ folder: SongFolder, bars: Int) throws {
        var song = try folder.song()
        guard song.beats.count >= 2, !folder.hasAudio else { return }
        let bpm = song.bpm ?? 120
        retime(&song, bars: bars, tempos: song.tempos ?? [TempoChange(pos: 0, bpm: bpm)])
        try folder.save(song)
    }

    /// The tempo map of a chart without a recording, changed (e.g. by its agent).
    public static func setTempos(_ folder: SongFolder, _ tempos: [TempoChange]) throws {
        var song = try folder.song()
        guard !folder.hasAudio, !tempos.isEmpty else { return }
        let bars = song.barCount
        song.tempos = tempos.count > 1 || tempos[0].pos != 0 ? tempos : nil
        retime(&song, bars: bars, tempos: tempos)
        try folder.save(song)
    }

    /// Time signatures of a song or chart, changed. With a recording, the beats stay (bars are regrouped).
    public static func setMeters(_ folder: SongFolder, _ meters: [MeterChange]) throws {
        var song = try folder.song()
        let bars = song.barCount
        let first = meters.first { $0.bar == 0 }
        // The short opening measure of a recording does not define its main meter.
        if folder.hasAudio, meters.count == 2, let pickup = folder.currentChart()?.pickup,
           first == MeterChange(bar: 0, beats: pickup, beatType: 4),
           let main = meters.first(where: { $0.bar == 1 && $0.beatType == 4 && $0.beats > pickup }) {
            song.beatsPerBar = main.beats
        } else if let first { song.beatsPerBar = max(1, Int(first.quarters.rounded())) }
        song.meters = meters.count == 1 && meters[0].bar == 0 && meters[0].beatType == 4 ? nil : meters
        if !folder.hasAudio { retime(&song, bars: bars, tempos: song.tempos ?? [TempoChange(pos: 0, bpm: song.bpm ?? 120)]) }
        try folder.save(song)
    }
}

extension SongFolder {
    /// Charts made from the song's recording have one; charts written, imported or made for practice don't.
    public var hasAudio: Bool { FileManager.default.fileExists(atPath: recordingFile.path) }
}
