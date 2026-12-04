import Foundation

/// One strike of a pad. `t` is seconds since the take started, already corrected for input latency.
public struct Hit: Codable, Sendable, Hashable {
    public var t: Double
    public var note: Int
    public var velocity: Int
    public var piece: DrumPiece

    public init(t: Double, note: Int, velocity: Int, piece: DrumPiece) {
        self.t = t
        self.note = note
        self.velocity = velocity
        self.piece = piece
    }
}

/// A MIDI control change (e.g. CC4 hi-hat openness), kept so a take can be replayed faithfully.
public struct ControlEvent: Codable, Sendable, Hashable {
    public var t: Double
    public var controller: Int
    public var value: Int
    public init(t: Double, controller: Int, value: Int) {
        self.t = t
        self.controller = controller
        self.value = value
    }
}

/// A metronome beat as the player heard it (output latency included). `beat` counts from 0; `beat % beatsPerBar == 0`
/// is a downbeat.
public struct ClickEvent: Codable, Sendable, Hashable {
    public var t: Double
    public var beat: Int
    public var bpm: Double
    /// false when the click was deliberately silent (gap-click training)
    public var audible: Bool
    public init(t: Double, beat: Int, bpm: Double, audible: Bool = true) {
        self.t = t
        self.beat = beat
        self.bpm = bpm
        self.audible = audible
    }
}

public enum PracticeMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// play to the metronome; timing is measured against the clicks
    case click
    /// play freely; tempo and grid are found afterwards
    case free
    public var id: String { rawValue }
    public var name: String { self == .click ? "Metronome" : "Free play" }
}

/// The camera recording that belongs to a take.
public struct VideoRef: Codable, Sendable, Hashable {
    /// file name inside the take folder
    public var file: String
    /// take time (s) at which the video's first frame was captured: video time = take time − `start`
    public var start: Double
    public init(file: String, start: Double) {
        self.file = file
        self.start = start
    }
}

/// Everything recorded in one take. Written as `take.json` in the take folder; the format is documented in
/// docs/take-format.md and versioned by `schema`.
public struct Take: Codable, Sendable {
    public static let currentSchema = "localdrum.take/1"

    public var schema: String = Take.currentSchema
    public var createdAt: Date
    public var title: String?
    public var mode: PracticeMode
    public var beatsPerBar: Int
    /// grid resolution used for scoring: notes per beat (1 = quarters, 2 = eighths, 4 = sixteenths, 3 = triplets)
    public var subdivision: Int
    /// tempo set at the start (metronome mode)
    public var bpm: Double?
    public var duration: Double
    public var device: String?
    public var kit: KitMap
    public var inputLatencyMs: Double
    public var outputLatencyMs: Double
    public var clicks: [ClickEvent]
    public var hits: [Hit]
    public var controls: [ControlEvent]
    public var video: VideoRef?
    /// the song that was playing, if any, and how take time maps to song time
    public var song: SongRef?

    public init(createdAt: Date = Date(), title: String? = nil, mode: PracticeMode, beatsPerBar: Int = 4,
                subdivision: Int = 4, bpm: Double? = nil, duration: Double = 0, device: String? = nil,
                kit: KitMap = .generalMIDI, inputLatencyMs: Double = 0, outputLatencyMs: Double = 0,
                clicks: [ClickEvent] = [], hits: [Hit] = [], controls: [ControlEvent] = [], video: VideoRef? = nil, song: SongRef? = nil) {
        self.createdAt = createdAt
        self.title = title
        self.mode = mode
        self.beatsPerBar = beatsPerBar
        self.subdivision = subdivision
        self.bpm = bpm
        self.duration = duration
        self.device = device
        self.kit = kit
        self.inputLatencyMs = inputLatencyMs
        self.outputLatencyMs = outputLatencyMs
        self.clicks = clicks
        self.hits = hits
        self.controls = controls
        self.video = video
        self.song = song
    }

    public static func decode(_ data: Data) throws -> Take {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(Take.self, from: data)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }
}
