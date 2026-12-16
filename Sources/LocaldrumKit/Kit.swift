import Foundation

/// What a pad is, independent of which MIDI note a module sends for it.
public enum DrumPiece: String, Codable, CaseIterable, Sendable, Identifiable {
    case kick, snare, snareRim, hihatClosed, hihatOpen, hihatPedal
    case tom1, tom2, tom3, tom4, crash, crash2, ride, rideBell, splash, other
    /// cross-stick (side stick, GM 37), China cymbal (GM 52), cowbell (GM 56) — new in 0.8; older files never have them
    case crossStick, china, cowbell

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .kick: "Kick"
        case .snare: "Snare"
        case .snareRim: "Snare rim"
        case .hihatClosed: "Hi-hat"
        case .hihatOpen: "Hi-hat open"
        case .hihatPedal: "Hi-hat pedal"
        case .tom1: "Tom 1"
        case .tom2: "Tom 2"
        case .tom3: "Tom 3"
        case .tom4: "Tom 4"
        case .crash: "Crash"
        case .crash2: "Crash 2"
        case .ride: "Ride"
        case .rideBell: "Ride bell"
        case .splash: "Splash"
        case .other: "Other"
        case .crossStick: "Cross-stick"
        case .china: "China"
        case .cowbell: "Cowbell"
        }
    }

    /// The row a piece is drawn on (top to bottom, like a drum chart).
    public var lane: Lane {
        switch self {
        case .crash, .crash2, .splash, .china: .crash
        case .ride, .rideBell: .ride
        case .hihatClosed, .hihatOpen, .hihatPedal: .hihat
        case .tom1: .tom1
        case .tom2: .tom2
        case .tom3, .tom4: .floorTom
        case .snare, .snareRim, .crossStick: .snare
        case .kick: .kick
        case .other, .cowbell: .other
        }
    }

    /// Pieces the "learn pads" step asks for, in the order a drummer would hit them.
    public static let learnOrder: [DrumPiece] = [
        .kick, .snare, .snareRim, .hihatClosed, .hihatOpen, .hihatPedal,
        .tom1, .tom2, .tom3, .tom4, .crash, .crash2, .ride, .rideBell,
    ]
}

public enum Lane: Int, Codable, CaseIterable, Sendable, Identifiable, Comparable {
    case crash, ride, hihat, tom1, tom2, floorTom, snare, kick, other
    public var id: Int { rawValue }
    public static func < (a: Lane, b: Lane) -> Bool { a.rawValue < b.rawValue }
    public var name: String {
        switch self {
        case .crash: "Crash"
        case .ride: "Ride"
        case .hihat: "Hi-hat"
        case .tom1: "Tom 1"
        case .tom2: "Tom 2"
        case .floorTom: "Floor tom"
        case .snare: "Snare"
        case .kick: "Kick"
        case .other: "Other"
        }
    }
}

/// Maps MIDI note numbers to pieces. Modules differ, so the map is editable and "learn pads" fills it in.
public struct KitMap: Codable, Sendable, Equatable {
    public var name: String
    public var notes: [Int: DrumPiece]
    /// parts of MIDI device names this map is meant for (presets only)
    public var devices: [String]?

    public init(name: String, notes: [Int: DrumPiece], devices: [String]? = nil) {
        self.name = name
        self.notes = notes
        self.devices = devices
    }

    public func piece(for note: Int) -> DrumPiece { notes[note] ?? .other }

    /// Notes currently assigned to a piece (a pad can send more than one, e.g. head and rim zones).
    public func notes(for piece: DrumPiece) -> [Int] { notes.filter { $0.value == piece }.map(\.key).sorted() }

    /// General MIDI percussion (channel 10) — what most modules send by default.
    public static let generalMIDI = KitMap(name: "General MIDI", notes: [
        35: .kick, 36: .kick, 37: .crossStick, 38: .snare, 39: .snare, 40: .snare,
        41: .tom4, 43: .tom3, 45: .tom2, 47: .tom2, 48: .tom1, 50: .tom1,
        42: .hihatClosed, 44: .hihatPedal, 46: .hihatOpen,
        49: .crash, 52: .china, 55: .splash, 57: .crash2, 56: .cowbell,
        51: .ride, 59: .ride, 53: .rideBell,
    ])

    /// Presets: General MIDI, plus your own in `~/.config/localdrum/kits/*.json` (a kit map with an optional
    /// `devices` list — parts of MIDI device names it is meant for, e.g. `["My Module"]`).
    public static func allPresets(home: URL = Paths.home) -> [KitMap] { [.generalMIDI] + userPresets(in: home.appending(path: "kits")) }

    public static func userPresets(in dir: URL) -> [KitMap] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(KitMap.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name < $1.name }
    }

    /// A sensible starting map for a device: a preset that names it, else General MIDI.
    public static func preset(forDevice name: String, home: URL = Paths.home) -> KitMap {
        userPresets(in: home.appending(path: "kits")).first { p in
            (p.devices ?? []).contains { name.localizedCaseInsensitiveContains($0) }
        } ?? .generalMIDI
    }
}
