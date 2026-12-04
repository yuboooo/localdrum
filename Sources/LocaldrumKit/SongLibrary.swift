import Foundation

/// Songs on disk: `<takes root>/songs/<slug>/`
///   song.json          the song and its beat grid
///   charts/v001.json   chart versions (never rewritten)
///   proposals.json     bar changes waiting to be accepted or rejected
public struct SongFolder: Sendable, Hashable, Identifiable {
    public let url: URL
    public var id: URL { url }
    public init(url: URL) { self.url = url }

    public var songFile: URL { url.appending(path: "song.json") }
    public var chartsDir: URL { url.appending(path: "charts") }
    public var proposalsFile: URL { url.appending(path: "proposals.json") }
    public func chartFile(_ v: Int) -> URL { chartsDir.appending(path: String(format: "v%03d.json", v)) }

    public func song() throws -> Song { try SongLibrary.decoder.decode(Song.self, from: Data(contentsOf: songFile)) }
    public func save(_ s: Song) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try SongLibrary.encoder.encode(s).write(to: songFile, options: .atomic)
    }

    public func versions() -> [Int] {
        ((try? FileManager.default.contentsOfDirectory(atPath: chartsDir.path)) ?? [])
            .compactMap { n in n.hasPrefix("v") && n.hasSuffix(".json") ? Int(n.dropFirst().dropLast(5)) : nil }.sorted()
    }
    public func chart(_ v: Int) -> Chart? { try? SongLibrary.decoder.decode(Chart.self, from: Data(contentsOf: chartFile(v))) }
    public func currentChart() -> Chart? { (try? song())?.currentVersion.flatMap(chart) }

    public func proposals() -> ProposalBook {
        (try? SongLibrary.decoder.decode(ProposalBook.self, from: Data(contentsOf: proposalsFile))) ?? ProposalBook()
    }
    public func save(_ b: ProposalBook) throws { try SongLibrary.encoder.encode(b).write(to: proposalsFile, options: .atomic) }
}

public enum SongLibrary {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public static func root(_ takesRoot: URL = Paths.takesRoot) -> URL { takesRoot.appending(path: "songs") }

    public static func list(root: URL = root()) -> [SongFolder] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .map { SongFolder(url: root.appending(path: $0)) }
            .filter { FileManager.default.fileExists(atPath: $0.songFile.path) }
            .sorted { ((try? $0.song().title) ?? "") < ((try? $1.song().title) ?? "") }
    }

    public static func folder(forSongID id: String, root: URL = root()) -> SongFolder? {
        list(root: root).first { (try? $0.song().id) == id }
    }

    /// ASCII folder name: "<title>-<id tail>".
    public static func slug(_ ref: SongRef) -> String {
        let base = ref.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US_POSIX"))
            .lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        var s = String(base).split(separator: "-").joined(separator: "-")
        if s.isEmpty { s = "song" }
        let tail = ref.id.split(separator: ":").last.map { String($0.suffix(6)) } ?? "x"
        return String(s.prefix(40)) + "-" + tail.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Takes played along with a song, newest first.
    public static func takes(forSongID id: String, takesRoot: URL = Paths.takesRoot) -> [(TakeFolder, Take)] {
        TakeStore.list(root: takesRoot).compactMap { f in
            guard let t = try? f.load(), t.song?.id == id else { return nil }
            return (f, t)
        }
    }

    /// File a take under its song: create the song (with a beat grid from this take) if it's new, and add the
    /// take's bar proposals. Returns the song folder, or nil if the take has no song or too little to work with.
    @discardableResult
    public static func ingest(_ take: Take, name: String, root: URL = root()) throws -> SongFolder? {
        guard let ref = take.song, !ref.segments.isEmpty else { return nil }
        let folder = folder(forSongID: ref.id, root: root) ?? SongFolder(url: root.appending(path: slug(ref)))
        var song = (try? folder.song()) ?? Song(id: ref.id, title: ref.title, artist: ref.artist, duration: ref.duration,
                                                 beatsPerBar: take.beatsPerBar)
        if song.beats.count < 2 {
            let inSong = take.hits.compactMap { h in ref.songTime(h.t).map { Hit(t: $0, note: h.note, velocity: h.velocity, piece: h.piece) } }
            guard let beats = Song.beats(fromTakeHits: inSong, duration: ref.duration, beatsPerBar: song.beatsPerBar) else {
                try folder.save(song)                    // keep the song; the grid comes with a longer take
                return folder
            }
            song.beats = beats
            song.beatsSource = "take \(name)"
        }
        try folder.save(song)
        // no chart yet (it is being made from the audio): the take waits, and proposes once the chart exists
        guard let chart = folder.currentChart() else { return folder }
        var book = folder.proposals()
        let (props, _) = Proposals.fromTake(take, name: name, song: song, chart: chart, book: book)
        Proposals.merge(props, take: name, into: &book)
        try folder.save(book)
        return folder
    }

    /// "Use my playing as the chart": a song without a chart gets v1 from one take (when there's no audio to make it
    /// from, or the player prefers their own version).
    @discardableResult
    public static func chartFromTake(_ take: Take, name: String, in folder: SongFolder) throws -> Chart? {
        guard let ref = take.song else { return nil }
        var song = try folder.song()
        if song.beats.count < 2 {
            let inSong = take.hits.compactMap { h in ref.songTime(h.t).map { Hit(t: $0, note: h.note, velocity: h.velocity, piece: h.piece) } }
            guard let beats = Song.beats(fromTakeHits: inSong, duration: ref.duration, beatsPerBar: song.beatsPerBar) else { return nil }
            song.beats = beats
            song.beatsSource = "take \(name)"
        }
        guard let grid = song.grid else { return nil }
        let next = (folder.versions().last ?? 0) + 1
        let notes = TakeCorrection.notes(take, song: song, chart: folder.currentChart())?.notes
            ?? Quantizer.notes(from: take.hits, song: ref, grid: grid)
        let chart = Chart(version: next, parent: song.currentVersion, message: "From your take \(name)", notes: notes)
        try FileManager.default.createDirectory(at: folder.chartsDir, withIntermediateDirectories: true)
        try encoder.encode(chart).write(to: folder.chartFile(next), options: .atomic)
        song.currentVersion = next
        try folder.save(song)
        var book = folder.proposals()
        book.processedTakes.append(name)
        try folder.save(book)
        return chart
    }

    /// Accept pending proposals (by id) into a new chart version. Accepting a bar drops the other proposals for it.
    @discardableResult
    public static func accept(_ ids: [String], in folder: SongFolder) throws -> Chart? {
        var song = try folder.song()
        var book = folder.proposals()
        let chosen = book.pending.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return nil }
        var bars: [Int: [ChartNote]] = [:]
        for p in chosen { bars[p.bar] = p.notes }                // one per bar; later wins
        let base = folder.currentChart()
        let next = (folder.versions().last ?? 0) + 1
        let barList = bars.keys.sorted().map { String($0 + 1) }.joined(separator: ", ")
        let msg = base == nil ? "First chart (bars \(barList))" : "Accepted bar\(bars.count == 1 ? "" : "s") \(barList)"
        let chart = Chart(version: next, parent: base?.version, message: msg,
                          notes: (base ?? Chart(version: 0, parent: nil, message: "", notes: [])).replacing(bars: bars, beatsPerBar: song.beatsPerBar))
        try FileManager.default.createDirectory(at: folder.chartsDir, withIntermediateDirectories: true)
        try encoder.encode(chart).write(to: folder.chartFile(next), options: .atomic)
        song.currentVersion = next
        try folder.save(song)
        book.pending.removeAll { bars.keys.contains($0.bar) }
        try folder.save(book)
        return chart
    }

    public static func reject(_ ids: [String], in folder: SongFolder) throws {
        var book = folder.proposals()
        book.rejected.append(contentsOf: ids.filter { !book.rejected.contains($0) })
        book.pending.removeAll { ids.contains($0.id) }
        try folder.save(book)
    }

    /// Go back to an older version — as a new version, so history only grows.
    @discardableResult
    public static func revert(to v: Int, in folder: SongFolder) throws -> Chart? {
        guard let old = folder.chart(v) else { return nil }
        var song = try folder.song()
        let next = (folder.versions().last ?? 0) + 1
        let chart = Chart(version: next, parent: song.currentVersion, message: "Back to v\(v)", notes: old.notes)
        try encoder.encode(chart).write(to: folder.chartFile(next), options: .atomic)
        song.currentVersion = next
        try folder.save(song)
        return chart
    }
}
