import Foundation

/// A space: things the player sees as belonging together — charts, songs, takes, notes — gathered in one place, with
/// its own agent conversation. It may have a plan (days of timed blocks, each a chart or part of one at a tempo) and
/// the sessions played from it; it doesn't have to. `<takes root>/spaces/<folder>/space.json` + `journal.md` (notes
/// and reviews, in words).
///
/// How a block is practised follows published practice (see the skill): start where it's clean, raise the tempo
/// in steps after several clean loops (as Soundslice's speed trainer and Melodics' Practice Mode do), count clean
/// repetitions rather than minutes (Duke, Simmons & Cash 2009).
public struct Space: Codable, Sendable, Hashable {
    public static let currentSchema = "localdrum.space/1"
    public var schema = Space.currentSchema
    public var title: String
    /// what it is, in the player's words (optional)
    public var about: String?
    public var createdAt: Date
    public var days: [Day]
    /// charts and songs in it (song folder names), besides those its plan uses
    public var materials: [String]
    /// takes in it (take folder names), besides those its sessions recorded
    public var takes: [String]
    public var sessions: [Session]

    public init(title: String, about: String? = nil, createdAt: Date = Date(), days: [Day] = [], materials: [String] = [],
                takes: [String] = [], sessions: [Session] = []) {
        self.title = title; self.about = about; self.createdAt = createdAt; self.days = days; self.materials = materials
        self.takes = takes; self.sessions = sessions
    }

    enum CodingKeys: String, CodingKey { case schema, title, about, createdAt, days, materials, takes, sessions }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema) ?? Space.currentSchema
        title = try c.decode(String.self, forKey: .title)
        about = try c.decodeIfPresent(String.self, forKey: .about)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        days = try c.decodeIfPresent([Day].self, forKey: .days) ?? []
        materials = try c.decodeIfPresent([String].self, forKey: .materials) ?? []
        takes = try c.decodeIfPresent([String].self, forKey: .takes) ?? []
        sessions = try c.decodeIfPresent([Session].self, forKey: .sessions) ?? []
    }

    /// every chart and song in it: those added, and those its plan uses
    public var charts: [String] {
        var out = materials
        for c in days.flatMap({ $0.blocks.compactMap(\.chart) }) where !out.contains(c) { out.append(c) }
        return out
    }
    /// every take in it: those added, and those its sessions recorded (newest first)
    public var allTakes: [String] {
        var out = takes
        for t in sessions.reversed().flatMap({ $0.blocks.compactMap(\.take) }) where !out.contains(t) { out.append(t) }
        return out
    }
    /// how much is in it, in words ("3 charts · 2 takes")
    public var summary: String {
        var parts: [String] = []
        if !charts.isEmpty { parts.append("\(charts.count) chart\(charts.count == 1 ? "" : "s")") }
        if !allTakes.isEmpty { parts.append("\(allTakes.count) take\(allTakes.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "Empty" : parts.joined(separator: " · ")
    }

    public struct Day: Codable, Sendable, Hashable, Identifiable {
        /// 1, 2, 3 … in order
        public var day: Int
        public var title: String?
        public var blocks: [Block]
        public var id: Int { day }
        public init(day: Int, title: String? = nil, blocks: [Block]) { self.day = day; self.title = title; self.blocks = blocks }
        public var minutes: Double { blocks.reduce(0) { $0 + $1.minutes } }
    }

    /// One timed part of a day: a chart (or some of its bars) at a tempo, raised towards a target as it gets clean.
    public struct Block: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var title: String
        /// the chart: a song folder name (nil: free playing with the click)
        public var chart: String?
        /// bars to loop, as printed ("1-8", "5"); nil: the whole chart
        public var bars: String?
        public var minutes: Double
        /// starting tempo; nil: the chart's own
        public var bpm: Double?
        /// tempo to work up to; nil: stay at `bpm`
        public var targetBpm: Double?
        /// raise by this many BPM …
        public var step: Double?
        /// … after this many clean loops in a row
        public var cleanLoops: Int?
        /// what to pay attention to
        public var focus: String?

        public init(id: String, title: String, chart: String? = nil, bars: String? = nil, minutes: Double, bpm: Double? = nil,
                    targetBpm: Double? = nil, step: Double? = nil, cleanLoops: Int? = nil, focus: String? = nil) {
            self.id = id; self.title = title; self.chart = chart; self.bars = bars; self.minutes = minutes; self.bpm = bpm
            self.targetBpm = targetBpm; self.step = step; self.cleanLoops = cleanLoops; self.focus = focus
        }

        /// bars as 0-based range
        public var barRange: ClosedRange<Int>? {
            guard let bars else { return nil }
            let p = bars.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let a = p.first, a >= 1 else { return nil }
            return (a - 1)...max(a - 1, (p.count > 1 ? p[1] : a) - 1)
        }
    }

    /// A practice session as it went.
    public struct Session: Codable, Sendable, Hashable, Identifiable {
        public var day: Int
        public var startedAt: Date
        public var endedAt: Date?
        public var blocks: [BlockResult]
        /// the player's own words afterwards
        public var note: String?
        public var id: Date { startedAt }
        public init(day: Int, startedAt: Date = Date(), endedAt: Date? = nil, blocks: [BlockResult] = [], note: String? = nil) {
            self.day = day; self.startedAt = startedAt; self.endedAt = endedAt; self.blocks = blocks; self.note = note
        }
        public var minutes: Double { blocks.reduce(0) { $0 + $1.minutes } }
    }

    public struct BlockResult: Codable, Sendable, Hashable {
        public var block: String
        public var minutes: Double
        public var startBpm: Double
        public var endBpm: Double
        /// fastest tempo with a clean loop (nil: none clean)
        public var bestCleanBpm: Double?
        /// loops played, and how many were clean (every note, on the right drum, nothing extra)
        public var loops: Int
        public var cleanLoops: Int
        /// share of the chart's notes played right, over all loops (0…1)
        public var notesRight: Double?
        /// the take recorded during the block (folder name)
        public var take: String?
        public init(block: String, minutes: Double, startBpm: Double, endBpm: Double, bestCleanBpm: Double? = nil, loops: Int = 0,
                    cleanLoops: Int = 0, notesRight: Double? = nil, take: String? = nil) {
            self.block = block; self.minutes = minutes; self.startBpm = startBpm; self.endBpm = endBpm; self.bestCleanBpm = bestCleanBpm
            self.loops = loops; self.cleanLoops = cleanLoops; self.notesRight = notesRight; self.take = take
        }
    }

    /// The day to play next: the first one without a finished session (after the last day: the last day again).
    public var today: Day? {
        let done = Set(sessions.filter { $0.endedAt != nil && !$0.blocks.isEmpty }.map(\.day))
        return days.first { !done.contains($0.day) } ?? days.last
    }
    public func isDone(_ day: Int) -> Bool { sessions.contains { $0.day == day && $0.endedAt != nil && !$0.blocks.isEmpty } }
    /// tempo a block starts at next time: where the last session got to cleanly, else its plan
    public func nextBpm(_ b: Block) -> Double? {
        let last = sessions.reversed().lazy.flatMap { $0.blocks.reversed() }.first { $0.block == b.id }
        guard let best = last?.bestCleanBpm, let plan = b.bpm else { return b.bpm }
        return max(plan, min(best, b.targetBpm ?? best))
    }
}

public struct SpaceFolder: Sendable, Hashable, Identifiable {
    public let url: URL
    public var id: URL { url }
    public init(url: URL) { self.url = url }
    public var file: URL { url.appending(path: "space.json") }
    public var journal: URL { url.appending(path: "journal.md") }
    public var name: String { url.lastPathComponent }
    public func load() throws -> Space { try SongLibrary.decoder.decode(Space.self, from: Data(contentsOf: file)) }
    public func save(_ s: Space) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try SongLibrary.encoder.encode(s).write(to: file, options: .atomic)
    }
}

public enum SpaceLibrary {
    public static func root(_ takesRoot: URL = Paths.takesRoot) -> URL { takesRoot.appending(path: "spaces") }

    /// newest first
    public static func list(root: URL = root()) -> [SpaceFolder] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .map { SpaceFolder(url: root.appending(path: $0)) }
            .filter { FileManager.default.fileExists(atPath: $0.file.path) }
            .sorted { ((try? $0.load().createdAt) ?? .distantPast) > ((try? $1.load().createdAt) ?? .distantPast) }
    }

    public static func create(title: String, about: String? = nil, root: URL = root()) throws -> SpaceFolder {
        let base = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US_POSIX"))
            .lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        var slug = String(base).split(separator: "-").joined(separator: "-")
        if slug.isEmpty { slug = "space" }
        slug = String(slug.prefix(40)) + "-" + String(UUID().uuidString.prefix(6)).lowercased()
        let f = SpaceFolder(url: root.appending(path: slug))
        try f.save(Space(title: title, about: about?.isEmpty == true ? nil : about))
        try "# \(title)\n\n".write(to: f.journal, atomically: true, encoding: .utf8)
        return f
    }
}
