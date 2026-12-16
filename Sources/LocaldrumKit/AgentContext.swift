import Foundation

/// What the player is looking at in the app, for the agent beside it: "this bar", "here", "this take" mean what
/// is on screen. The app keeps `<takes root>/.app/context.json` current; agents read it (`localdrum status`).
public struct AppContext: Codable, Sendable, Equatable {
    public static let currentSchema = "localdrum.context/1"
    public var schema = AppContext.currentSchema
    /// "space", "session" (practising a space's day), "song", "take", "library", "takes", "practice", "kit"
    public var page: String
    /// the space on screen (folder name), its day shown, the block being practised
    public var space: String?
    public var day: Int?
    public var block: String?
    /// the song or chart on screen: its folder name (what `localdrum` commands take), title, artist
    public var song: String?
    public var title: String?
    public var artist: String?
    /// which chart: "song" (the song's chart) or "mine" (my chart); the version shown; one being compared with it
    public var line: String?
    public var version: Int?
    public var comparing: Int?
    /// the bar the player selected (1-based, as printed), and where playback is (bar, seconds in the song)
    public var selectedBar: Int?
    public var playheadBar: Int?
    public var playheadSeconds: Double?
    /// the take on screen: its folder name
    public var take: String?
    public var updatedAt: Date

    public init(page: String, song: String? = nil, title: String? = nil, artist: String? = nil, line: String? = nil,
                version: Int? = nil, comparing: Int? = nil, selectedBar: Int? = nil, playheadBar: Int? = nil,
                playheadSeconds: Double? = nil, take: String? = nil, space: String? = nil, day: Int? = nil, block: String? = nil,
                updatedAt: Date = Date()) {
        self.space = space; self.day = day; self.block = block
        self.page = page; self.song = song; self.title = title; self.artist = artist; self.line = line
        self.version = version; self.comparing = comparing; self.selectedBar = selectedBar; self.playheadBar = playheadBar
        self.playheadSeconds = playheadSeconds; self.take = take; self.updatedAt = updatedAt
    }

    public static var file: URL { Paths.takesRoot.appending(path: ".app/context.json") }

    public static func load() -> AppContext? {
        (try? Data(contentsOf: file)).flatMap { try? SongLibrary.decoder.decode(AppContext.self, from: $0) }
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SongLibrary.encoder.encode(self).write(to: Self.file, options: .atomic)
    }
}

/// The player's own files the agent keeps: who they are as a drummer, and what happened in practice. Plain
/// Markdown in the settings folder (never in the repository): the player can read and correct them.
public enum PlayerFiles {
    /// level, strengths, weaknesses, goals, kit, taste — with the evidence and dates behind each
    public static var profile: URL { Paths.home.appending(path: "profile.md") }
    /// dated notes: what was practised, how it went, what to do next
    public static var journal: URL { Paths.home.appending(path: "journal.md") }
    /// exercises and charts the agent found and imported, with where they came from
    public static var sources: URL { Paths.home.appending(path: "sources.md") }

    public static let profileTemplate = """
    # Drummer profile

    Kept by your agent from your takes, practice and what you tell it; correct anything that's wrong.
    Every judgement says what it's based on and when.

    ## Level
    _(not assessed yet)_

    ## Strengths

    ## To work on

    ## Goals

    ## Kit and setup

    ## Music and taste

    ## How I like to learn
    """

    /// Create the profile (and an empty journal) if missing. Never overwrites.
    public static func ensure() {
        try? FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: profile.path) { try? profileTemplate.write(to: profile, atomically: true, encoding: .utf8) }
        if !FileManager.default.fileExists(atPath: journal.path) { try? "# Practice journal\n".write(to: journal, atomically: true, encoding: .utf8) }
    }
}
