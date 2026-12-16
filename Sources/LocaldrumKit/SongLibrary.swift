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

    // "my chart": its own versions and proposals, next to the song's
    public var myChartsDir: URL { url.appending(path: "charts-mine") }
    public var myProposalsFile: URL { url.appending(path: "proposals-mine.json") }
    public func myChartFile(_ v: Int) -> URL { myChartsDir.appending(path: String(format: "v%03d.json", v)) }
    public func myVersions() -> [Int] {
        ((try? FileManager.default.contentsOfDirectory(atPath: myChartsDir.path)) ?? [])
            .compactMap { n in n.hasPrefix("v") && n.hasSuffix(".json") ? Int(n.dropFirst().dropLast(5)) : nil }.sorted()
    }
    public func myChart(_ v: Int) -> Chart? { try? SongLibrary.decoder.decode(Chart.self, from: Data(contentsOf: myChartFile(v))) }
    public func currentMyChart() -> Chart? { (try? song())?.myVersion.flatMap(myChart) }
    public func myProposals() -> ProposalBook {
        (try? SongLibrary.decoder.decode(ProposalBook.self, from: Data(contentsOf: myProposalsFile))) ?? ProposalBook()
    }
    public func saveMine(_ b: ProposalBook) throws { try SongLibrary.encoder.encode(b).write(to: myProposalsFile, options: .atomic) }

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
        try addToMyChart(take, name: name, in: folder)
        return folder
    }

    /// A take goes into **my chart** (never the song's): the first becomes my chart v1; later ones propose the bars
    /// they play differently. Corrected first (TakeCorrection), with the song's chart as the guide.
    public static func addToMyChart(_ take: Take, name: String, in folder: SongFolder) throws {
        var song = try folder.song()
        guard song.grid != nil else { return }
        _ = try? folder.takeChart(take, name: name)
        var book = folder.myProposals()
        guard !book.processedTakes.contains(name) else { return }
        let reference = TakeCorrection.reference(audio: folder.audioChart()?.notes, chart: folder.currentChart(), grid: song.grid)
        if let mine = folder.currentMyChart() {
            let (props, _) = Proposals.fromTake(take, name: name, song: song, chart: mine, book: book, reference: reference)
            Proposals.merge(props, take: name, into: &book)
        } else {
            guard let (notes, _) = TakeCorrection.notes(take, song: song, chart: folder.currentChart(), reference: reference),
                  !notes.isEmpty else { return }
            let chart = Chart(version: 1, parent: nil, message: "From your take \(name)", notes: notes)
            try FileManager.default.createDirectory(at: folder.myChartsDir, withIntermediateDirectories: true)
            try encoder.encode(chart).write(to: folder.myChartFile(1), options: .atomic)
            song.myVersion = 1
            try folder.save(song)
            book.processedTakes.append(name)
        }
        try folder.saveMine(book)
    }

    /// Songs from before "my chart": bars your takes proposed to the song's chart move to my chart instead.
    public static func migrateTakesToMyChart(_ folder: SongFolder, takesRoot: URL = Paths.takesRoot) {
        guard let song = try? folder.song(), song.myVersion == nil else { return }
        var book = folder.proposals()
        let before = book.pending.count
        book.pending.removeAll { !$0.takes.contains("song audio") }
        book.processedTakes.removeAll()
        if book.pending.count != before { try? folder.save(book) }
        for (f, t) in takes(forSongID: song.id, takesRoot: takesRoot).reversed() {   // oldest first
            try? addToMyChart(t, name: f.url.lastPathComponent, in: folder)
        }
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
    public enum Line: Sendable { case song, mine }

    @discardableResult
    public static func accept(_ ids: [String], in folder: SongFolder, line: Line = .song) throws -> Chart? {
        var song = try folder.song()
        var book = line == .song ? folder.proposals() : folder.myProposals()
        let chosen = book.pending.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return nil }
        var bars: [Int: [ChartNote]] = [:]
        for p in chosen { bars[p.bar] = p.notes }                // one per bar; later wins
        let base = line == .song ? folder.currentChart() : folder.currentMyChart()
        let next = ((line == .song ? folder.versions() : folder.myVersions()).last ?? 0) + 1
        let barList = bars.keys.sorted().map { String($0 + 1) }.joined(separator: ", ")
        let msg = base == nil ? "First chart (bars \(barList))" : "Accepted bar\(bars.count == 1 ? "" : "s") \(barList)"
        var chart = Chart(version: next, parent: base?.version, message: msg,
                          notes: (base?.notes ?? []).filter { bars[song.bars.bar(at: $0.pos)] == nil } + bars.values.flatMap { $0 })
        chart.pickup = base?.pickup
        chart.sections = base?.sections
        chart.directions = base?.directions
        let dir = line == .song ? folder.chartsDir : folder.myChartsDir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try encoder.encode(chart).write(to: line == .song ? folder.chartFile(next) : folder.myChartFile(next), options: .atomic)
        if line == .song { song.currentVersion = next } else { song.myVersion = next }
        try folder.save(song)
        book.pending.removeAll { bars.keys.contains($0.bar) }
        if line == .song { try folder.save(book) } else { try folder.saveMine(book) }
        return chart
    }

    public static func reject(_ ids: [String], in folder: SongFolder, line: Line = .song) throws {
        var book = line == .song ? folder.proposals() : folder.myProposals()
        book.rejected.append(contentsOf: ids.filter { !book.rejected.contains($0) })
        book.pending.removeAll { ids.contains($0.id) }
        if line == .song { try folder.save(book) } else { try folder.saveMine(book) }
    }

    /// Use version `v` of a chart line. Versions never change once written, so this only says which one is in use:
    /// every version stays, and you can switch between them any time.
    @discardableResult
    public static func revert(to v: Int, in folder: SongFolder, line: Line = .song) throws -> Chart? {
        guard let chart = line == .song ? folder.chart(v) : folder.myChart(v) else { return nil }
        var song = try folder.song()
        if line == .song {
            song = song.displaying(pickup: chart.pickup, replacing: folder.currentChart()?.pickup)
            song.currentVersion = v
        } else { song.myVersion = v }
        try folder.save(song)
        return chart
    }
}

extension SongFolder {
    /// A performance has its own score, independent of both editable version histories.
    /// Positions stay on the song timeline, including silence before a partial take.
    public func takeChart(_ take: Take, name: String) throws -> Chart? {
        let song = try song()
        guard take.song?.id == song.id, song.grid != nil, !name.isEmpty,
              !name.contains("/"), name != ".", name != ".." else { return nil }
        let dir = url.appending(path: "charts-takes")
        let file = dir.appending(path: name + ".json")
        if FileManager.default.fileExists(atPath: file.path) {
            return try SongLibrary.decoder.decode(Chart.self, from: Data(contentsOf: file))
        }
        let guide = currentChart()
        let reference = TakeCorrection.reference(audio: audioChart()?.notes, chart: guide, grid: song.grid)
        guard let result = TakeCorrection.notes(take, song: song, chart: guide, reference: reference),
              !result.notes.isEmpty else { return nil }
        let score = Chart(version: 1, parent: nil, createdAt: take.createdAt,
                          message: "From your take \(name)", notes: result.notes)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try SongLibrary.encoder.encode(score).write(to: file, options: .withoutOverwriting)
        return score
    }
}
