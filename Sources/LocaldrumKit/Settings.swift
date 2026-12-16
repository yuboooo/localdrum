import Foundation

/// The user's settings (`~/.config/localdrum/settings.json`). Every field has a default, and unknown or missing
/// keys are tolerated, so older files keep working.
public struct Settings: Codable, Sendable, Equatable {
    public var kit: KitMap = .generalMIDI
    /// whether the kit map was chosen automatically from the device name (replaced when another kit is plugged in)
    public var kitIsAutomatic = true
    /// notes actually received from the kit since the map was chosen — tells "confirmed" pads from preset guesses
    public var seenNotes: Set<Int> = []
    /// subtracted from every hit: time from striking the pad to the MIDI message arriving
    public var inputLatencyMs = 0.0
    /// added to every click: time from the app producing a click to the player hearing it (Bluetooth headphones!)
    public var outputLatencyMs = 0.0
    /// how much later you hear the music app than it reports its position (output buffering)
    public var songDelayMs = 0.0
    /// output delay the system doesn't report (Bluetooth headphones), learned from takes recorded in the song player
    public var playerDelayMs = 0.0
    /// start making a song's chart by itself when you play along with a song that has none
    public var autoChart = true
    /// keep each song's recording (song folder › recording.m4a) for practice and re-charting
    public var keepRecordings = true
    public var strictness: Strictness = .normal
    public var mode: PracticeMode = .click
    public var bpm = 90.0
    public var beatsPerBar = 4
    public var subdivision = 4
    public var clickVolume = 0.7
    public var accentFirstBeat = true
    /// play the kit through the Mac too (most players listen to the drum module instead)
    public var playKitSounds = false
    /// the instrument plugin (Audio Unit) that plays charts and takes; nil: the Mac's basic drum sounds
    public var drumPlugin: PluginRef?
    /// your name on charts you print or export ("Transcribed by …"); nil or empty: not shown
    public var yourName: String?
    /// show the screen on an iPad on the local network (the stage app); off until turned on
    public var stageOn = false
    public var recordVideo = false
    public var cameraID: String?
    public var microphoneID: String?
    /// speed trainer: add `trainerStep` BPM every `trainerBars` bars, up to `trainerMax`
    public var trainerOn = false
    public var trainerStep = 5.0
    public var trainerBars = 4
    public var trainerMax = 160.0
    /// gap click: after `gapPlayBars` audible bars, `gapMuteBars` silent ones (trains your inner clock)
    public var gapOn = false
    public var gapPlayBars = 2
    public var gapMuteBars = 2

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        kit = (try? c.decodeIfPresent(KitMap.self, forKey: .kit)) ?? d.kit
        kitIsAutomatic = (try? c.decodeIfPresent(Bool.self, forKey: .kitIsAutomatic)) ?? d.kitIsAutomatic
        seenNotes = (try? c.decodeIfPresent(Set<Int>.self, forKey: .seenNotes)) ?? d.seenNotes
        inputLatencyMs = (try? c.decodeIfPresent(Double.self, forKey: .inputLatencyMs)) ?? d.inputLatencyMs
        outputLatencyMs = (try? c.decodeIfPresent(Double.self, forKey: .outputLatencyMs)) ?? d.outputLatencyMs
        songDelayMs = (try? c.decodeIfPresent(Double.self, forKey: .songDelayMs)) ?? d.songDelayMs
        playerDelayMs = (try? c.decodeIfPresent(Double.self, forKey: .playerDelayMs)) ?? d.playerDelayMs
        autoChart = (try? c.decodeIfPresent(Bool.self, forKey: .autoChart)) ?? d.autoChart
        keepRecordings = (try? c.decodeIfPresent(Bool.self, forKey: .keepRecordings)) ?? d.keepRecordings
        strictness = (try? c.decodeIfPresent(Strictness.self, forKey: .strictness)) ?? d.strictness
        mode = (try? c.decodeIfPresent(PracticeMode.self, forKey: .mode)) ?? d.mode
        bpm = (try? c.decodeIfPresent(Double.self, forKey: .bpm)) ?? d.bpm
        beatsPerBar = (try? c.decodeIfPresent(Int.self, forKey: .beatsPerBar)) ?? d.beatsPerBar
        subdivision = (try? c.decodeIfPresent(Int.self, forKey: .subdivision)) ?? d.subdivision
        clickVolume = (try? c.decodeIfPresent(Double.self, forKey: .clickVolume)) ?? d.clickVolume
        accentFirstBeat = (try? c.decodeIfPresent(Bool.self, forKey: .accentFirstBeat)) ?? d.accentFirstBeat
        playKitSounds = (try? c.decodeIfPresent(Bool.self, forKey: .playKitSounds)) ?? d.playKitSounds
        drumPlugin = try? c.decodeIfPresent(PluginRef.self, forKey: .drumPlugin)
        yourName = try? c.decodeIfPresent(String.self, forKey: .yourName)
        stageOn = (try? c.decodeIfPresent(Bool.self, forKey: .stageOn)) ?? d.stageOn
        recordVideo = (try? c.decodeIfPresent(Bool.self, forKey: .recordVideo)) ?? d.recordVideo
        cameraID = try? c.decodeIfPresent(String.self, forKey: .cameraID)
        microphoneID = try? c.decodeIfPresent(String.self, forKey: .microphoneID)
        trainerOn = (try? c.decodeIfPresent(Bool.self, forKey: .trainerOn)) ?? d.trainerOn
        trainerStep = (try? c.decodeIfPresent(Double.self, forKey: .trainerStep)) ?? d.trainerStep
        trainerBars = (try? c.decodeIfPresent(Int.self, forKey: .trainerBars)) ?? d.trainerBars
        trainerMax = (try? c.decodeIfPresent(Double.self, forKey: .trainerMax)) ?? d.trainerMax
        gapOn = (try? c.decodeIfPresent(Bool.self, forKey: .gapOn)) ?? d.gapOn
        gapPlayBars = (try? c.decodeIfPresent(Int.self, forKey: .gapPlayBars)) ?? d.gapPlayBars
        gapMuteBars = (try? c.decodeIfPresent(Int.self, forKey: .gapMuteBars)) ?? d.gapMuteBars
    }

    public static func load(from url: URL = Paths.settingsFile) -> Settings {
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Settings.self, from: data) else {
            return Settings()
        }
        return s
    }

    public func save(to url: URL = Paths.settingsFile) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: url, options: .atomic)
    }
}

/// An installed Audio Unit, by its component code (type, subtype, manufacturer) and the names it shows.
public struct PluginRef: Codable, Sendable, Hashable {
    public var type: UInt32
    public var subType: UInt32
    public var manufacturer: UInt32
    public var name: String
    public var manufacturerName: String
    public init(type: UInt32, subType: UInt32, manufacturer: UInt32, name: String, manufacturerName: String) {
        self.type = type
        self.subType = subType
        self.manufacturer = manufacturer
        self.name = name
        self.manufacturerName = manufacturerName
    }
    /// a file-name-safe id
    public var id: String { [type, subType, manufacturer].map { String($0, radix: 16) }.joined(separator: "-") }
}
