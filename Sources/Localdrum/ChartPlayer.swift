import CoreMIDI
import Foundation
import LocaldrumKit
import Observation

/// The song player: the song's recording and its chart together, like an editor's transport — play / pause,
/// seek anywhere, loop a range, slow down (pitch kept), balance song and drums.
///
/// *This Mac* renders the chart to audio and plays it on the same timeline as the recording (sample-locked).
/// *Your kit* sends the chart as MIDI to the drum module, early by the Mac's output latency so it lines up with the
/// recording you hear from the Mac. *Follow Spotify* plays the chart along with the music app instead.
@MainActor @Observable
final class ChartPlayer {
    enum Sound: String, CaseIterable, Identifiable {
        case mac, kit
        var id: String { rawValue }
    }

    private(set) var isPlaying = false
    /// following the music app instead of playing the recording
    private(set) var followsMusicApp = false
    var sound: Sound = .mac { didSet { if oldValue != sound { restart() } } }
    static let speedRange = 0.25...2.0
    private var playbackRate = 1.0
    var speed: Double {
        get { playbackRate }
        set {
            guard !isRecording, !followsMusicApp, Self.speedRange.contains(newValue), newValue != playbackRate else { return }
            let from = position
            playbackRate = newValue
            if isPlaying { start(at: from, followMusicApp: false) }
        }
    }

    func playbackSpeed(for song: Song) -> Double {
        songID == song.id && !followsMusicApp ? speed : 1
    }

    static func baseTempo(for song: Song) -> Double? {
        guard let bpm = song.tempos?.first?.bpm ?? song.bpm, bpm.isFinite, bpm > 0 else { return nil }
        return bpm
    }
    private(set) var loop: ClosedRange<Double>?
    /// What you hear: four tracks, each on or off with its own level (like a stem player).
    /// - music: the song without its drums (or the whole song, if it hasn't been split)
    /// - songDrums: the song's own drums, separated from the recording
    /// - chart: the chart shown on the page (the song's or mine), played by the sampled kit
    /// - take: one of your takes — what you played, kept in step with the song — played by the sampled kit
    var musicOn = true { didSet { applyMix() } }
    var songDrumsOn = true { didSet { applyMix() } }
    var chartOn = true { didSet { if oldValue != chartOn { restart() }; applyMix() } }
    var takeOn = false { didSet { if oldValue != takeOn { restart() }; applyMix() } }
    var musicLevel: Float = 1 { didSet { applyMix() } }
    var songDrumsLevel: Float = 1 { didSet { applyMix() } }
    var chartLevel: Float = 1 { didSet { applyMix() } }
    var takeLevel: Float = 1 { didSet { applyMix() } }
    /// the take on the "my take" track
    private(set) var mine: (name: String, url: URL, folder: TakeFolder, tightened: Bool)?

    private var chartVolume: Float { chartOn ? chartLevel : 0 }

    private func applyMix() {
        let split = folder?.hasStems == true
        let music: Float = musicOn ? musicLevel : 0
        // an unsplit song is one track: "music" then means the whole song
        let songDrums: Float = split ? (songDrumsOn ? songDrumsLevel : 0) : music
        model?.audio.setMix(music: music, songDrums: songDrums, chart: chartVolume, mine: takeOn && mine != nil ? takeLevel : 0)
    }

    /// In words, what you hear now.
    var hearing: String {
        let split = folder?.hasStems == true
        var parts: [String] = []
        if musicOn && folder?.hasAudio == false { parts.append("the click") }
        else if musicOn && (!split || songDrumsOn) { parts.append("the song") }
        else if musicOn { parts.append("the song without its drums") }
        else if split && songDrumsOn { parts.append("only the song's drums") }
        if chartOn { parts.append((isTakeChart ? "take chart" : line == .mine ? "my chart" : "the song's chart") + " (played by the kit)") }
        if takeOn, let m = mine { parts.append("my take of \(m.name) (what I played, in step with the song)") }
        return parts.isEmpty ? "Nothing — turn a track on" : "You hear " + parts.joined(separator: " + ")
    }

    /// Mute everything (tests), and back.
    func setMuted(_ on: Bool) {
        (musicLevel, songDrumsLevel, chartLevel, takeLevel) = on ? (0, 0, 0, 0) : (1, 1, 1, 1)
    }

    // recording a take along with the song
    private(set) var isRecording = false
    @ObservationIgnored private var takeStartHost = 0.0
    @ObservationIgnored private var takeHits: [Hit] = []
    @ObservationIgnored private var takeControls: [ControlEvent] = []
    /// called with a finished take (the app saves it and files it under the song)
    @ObservationIgnored var onTake: ((Take) -> Void)?
    var recordingSince: Double? { isRecording ? takeStartHost : nil }

    // MARK: your take

    /// Record a take along with the song from where the playhead is (looping stops). Stop with `stopRecording()`.
    func record() {
        guard !isRecording, song != nil else { return }
        clearLoop()
        // you play the drums: hear the song without them, and no other drums
        musicOn = true
        if folder?.hasStems == true { songDrumsOn = false }
        chartOn = false
        takeOn = false
        if !isPlaying { play() }
        guard isPlaying, !followsMusicApp else { return }
        takeStartHost = HostClock.now()
        takeHits = []
        takeControls = []
        isRecording = true
    }

    /// A hit from the kit while recording (host time as struck).
    func recordHit(host: Double, note: Int, velocity: Int, piece: DrumPiece) {
        guard isRecording else { return }
        // you play to what you hear, which is the Mac's output: that late (plus what the system doesn't report,
        // learned from earlier takes)
        let t = host - (model?.audio.outputLatency ?? 0) - (model?.settings.playerDelayMs ?? 0) / 1000 - takeStartHost
        takeHits.append(Hit(t: t, note: note, velocity: velocity, piece: piece))
    }

    func recordControl(host: Double, controller: Int, value: Int) {
        guard isRecording else { return }
        takeControls.append(ControlEvent(t: host - takeStartHost, controller: controller, value: value))
    }

    func stopRecording() {
        guard isRecording, let song else { return }
        isRecording = false
        let end = HostClock.now()
        // song time = take time · speed + (song time where the take started)
        let songAtStart = startT + (takeStartHost - startHost) * speed
        let dur = end - takeStartHost
        var take = Take(mode: .free, beatsPerBar: song.beatsPerBar, duration: dur, device: model?.deviceName,
                        kit: model?.settings.kit ?? .generalMIDI, outputLatencyMs: (model?.audio.outputLatency ?? 0) * 1000,
                        hits: takeHits, controls: takeControls)
        take.song = SongRef(id: song.id, title: song.title, artist: song.artist, duration: song.duration,
                            segments: [.init(from: 0, to: dur, offset: songAtStart, rate: speed)])
        take.title = "\(song.title) — my take"
        onTake?(take)
    }

    /// Choose one of your takes as the drums (aligned to the song, or also tightened), rendering it if needed.
    func useTake(_ folder: TakeFolder, take: Take, tightened: Bool) {
        guard let song else { return }
        let guide = self.folder?.currentChart() ?? chart
        let lagRef = TakeCorrection.reference(audio: self.folder?.audioChart()?.notes, chart: guide, grid: song.grid)
        let hits = TakeCorrection.tightened(take, song: song, chart: guide, amount: tightened ? 0.5 : 0, reference: lagRef)
        let url = folder.url.appending(path: tightened ? "my-drums-tight-v2-\(ChartRenderer.soundTag).caf" : "my-drums-aligned-v2-\(ChartRenderer.soundTag).caf")
        if !FileManager.default.fileExists(atPath: url.path) {
            guard ChartRenderer.render(hits.map { ($0.t, $0.piece, $0.velocity) }, duration: song.duration, to: url) != nil else { return }
        }
        mine = (Format.takeLabel(take), url, folder, tightened)
        if takeOn { restart() } else { takeOn = true }
        applyMix()
    }

    /// Listen to a take: the song without its drums (if split) and your drums, from where the take starts.
    func listen(to folder: TakeFolder, take: Take, tightened: Bool) {
        useTake(folder, take: take, tightened: tightened)
        musicOn = true
        if self.folder?.hasStems == true { songDrumsOn = false }
        chartOn = false
        let from = take.song?.songRanges.first?.lowerBound ?? 0
        play(from: max(0, from - 1))
    }

    /// what is loaded
    private(set) var songID: String?
    @ObservationIgnored private var song: Song?
    @ObservationIgnored private var chart: Chart?
    @ObservationIgnored private var folder: SongFolder?
    @ObservationIgnored private var recording: URL?

    // playback clock
    @ObservationIgnored private var startHost = 0.0
    @ObservationIgnored private var startT = 0.0
    private var pausedAt = 0.0
    @ObservationIgnored private var rendered = false
    @ObservationIgnored private var timer: Timer?
    // MIDI (kit)
    @ObservationIgnored private var notes: [(t: Double, note: UInt8, vel: UInt8)] = []
    @ObservationIgnored private var scheduledUntil = 0.0          // virtual seconds already sent
    @ObservationIgnored private let midi = MIDIOut()
    @ObservationIgnored weak var model: AppModel?

    init(model: AppModel) { self.model = model }

    var duration: Double { song?.duration ?? 0 }
    var hasRecording: Bool { recording.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    /// Load a song and its chart (keeps position if it's the same song).
    /// which chart is loaded (rendered audio is cached per chart and version)
    private(set) var line: SongLibrary.Line = .song          // observed: the "You hear …" line names it

    private(set) var isTakeChart = false

    func load(song: Song, chart: Chart, folder: SongFolder, kit: KitMap, line: SongLibrary.Line = .song, isTakeChart: Bool = false) {
        self.isTakeChart = isTakeChart
        let same = songID == song.id && self.line == line && self.chart?.version == chart.version && self.chart?.notes == chart.notes
        self.line = line
        if songID != song.id { stop(); loop = nil; mine = nil }
        self.song = song
        self.chart = chart
        self.folder = folder
        songID = song.id
        recording = folder.recordingFile
        if !same, let grid = song.grid {
            notes = Performance.strokes(chart.notes, grid: grid).map { t, piece, v in
                let num = kit.notes(for: piece).first ?? KitMap.generalMIDI.notes(for: piece).first ?? 38
                return (t, UInt8(num), UInt8(max(1, min(127, v))))
            }
            if isPlaying { restart() }
        }
    }

    /// the song loaded (for the iPad's commands)
    var loadedSong: Song? { song }

    // MARK: position

    /// Song time now. Views poll the playback clock and observe seeks while paused.
    var position: Double {
        guard isPlaying else { return pausedAt }
        if followsMusicApp { return model?.nowPlaying.map { $0.position(at: HostClock.now()) } ?? pausedAt }
        return songTime(virtual: max(0, HostClock.now() - startHost) * speed)
    }

    /// song time at `v` seconds of (speed-scaled) playback since the start: on to the loop's end, then round the loop
    private func songTime(virtual v: Double) -> Double {
        let t = startT + v
        guard let l = loop, t > l.upperBound, l.upperBound > l.lowerBound else { return t }
        return l.lowerBound + (t - l.upperBound).truncatingRemainder(dividingBy: l.upperBound - l.lowerBound)
    }

    // MARK: transport

    func toggle() { isPlaying ? pause() : play() }

    func play(from t: Double? = nil) {
        guard song != nil, chart != nil else { NSLog("localdrum: play — nothing loaded"); return }
        let from = t ?? pausedAt
        let insideLoop = loop.map { from >= $0.lowerBound && from < $0.upperBound } ?? false
        start(at: !insideLoop && from >= duration - 0.5 ? 0 : from, followMusicApp: false)
    }

    /// Play the chart along with the song in the music app (it must be playing this song).
    func followMusicApp() { start(at: model?.nowPlaying?.position ?? 0, followMusicApp: true) }

    func pause() {
        if isRecording { stopRecording() }
        pausedAt = position
        halt()
    }

    /// Stop and go back to the start.
    func stop() {
        if isRecording { stopRecording() }
        halt()
        pausedAt = 0
    }

    /// Set the loop and move to its first beat, keeping the current play/pause state.
    func setLoop(_ range: ClosedRange<Double>) {
        guard !isRecording, !followsMusicApp else { return }
        loop = range
        seek(to: range.lowerBound)
    }

    func clearLoop() {
        guard loop != nil else { return }
        let from = position
        loop = nil
        if isPlaying && !followsMusicApp { start(at: from, followMusicApp: false) }
    }

    /// Jump to song time `t` (keeps playing if playing).
    func seek(to t: Double) {
        let c = max(0, min(duration, t))
        if isPlaying && !followsMusicApp { start(at: c, followMusicApp: false) } else { pausedAt = c }
    }

    private func restart() { if isPlaying && !followsMusicApp { start(at: position, followMusicApp: false) } }

    private func halt() {
        timer?.invalidate()
        timer = nil
        if rendered || hasRecording || folder?.hasAudio == false { model?.audio.stopSong() }
        isPlaying = false
        followsMusicApp = false
    }

    private func start(at from: Double, followMusicApp follow: Bool) {
        halt()
        guard let song, let chart, let folder, let audio = model?.audio else { NSLog("localdrum: start — not ready"); return }
        if let l = loop, !follow, from < l.lowerBound - 0.01 || from >= l.upperBound { loop = nil }
        startT = from
        startHost = HostClock.now() + 0.2
        followsMusicApp = follow
        rendered = false
        applyMix()
        if !follow {
            let drums = sound == .mac && chartOn
                ? ChartRenderer.render(chart, song: song, kit: model?.settings.kit ?? .generalMIDI, folder: folder, mine: line == .mine) : nil
            rendered = drums != nil
            let split = folder.hasStems
            // no recording (a chart written, imported, an exercise): the click is its music
            let click = !hasRecording ? ClickTrack.file(for: song, in: folder) : nil
            let tracks = AudioEngine.Tracks(song: hasRecording && !split ? recording : click,
                                            music: split ? folder.musicStemFile : nil, songDrums: split ? folder.drumsStemFile : nil,
                                            chart: drums, mine: takeOn ? mine?.url : nil)
            let ok = audio.play(tracks, from: from, loop: loop, rate: speed, atHost: startHost)
            if !ok, sound == .mac, chartOn { return }
        }
        if sound == .kit { midi.connect(preferring: model?.deviceName) }
        scheduledUntil = 0
        isPlaying = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let now = HostClock.now()
        if !followsMusicApp, loop == nil, position >= duration { stop(); return }
        guard (sound == .kit && chartOn) || followsMusicApp else { return }   // rendered audio needs nothing from us
        if followsMusicApp {
            guard let tr = model?.nowPlaying, tr.playing else { return }
            // send what the music app will play in the next 250 ms
            let delay = (model?.settings.songDelayMs ?? 0) / 1000 + (model?.audio.outputLatency ?? 0)
            let a = tr.position(at: now), b = tr.position(at: now + 0.25)
            for n in notes where n.t >= max(a, scheduledUntil) && n.t < b {
                emit(n, at: tr.host + (n.t - tr.position) + delay)
            }
            scheduledUntil = b
            return
        }
        // the recording plays from the Mac; the kit sounds at once: send early by the output latency
        let lag = model?.audio.outputLatency ?? 0
        let v0 = scheduledUntil, v1 = max(0, now + 0.25 - startHost) * speed
        guard v1 > v0 else { return }
        // walk the virtual timeline [v0, v1) in pieces that don't cross a loop seam
        var v = v0
        while v < v1 {
            let t = songTime(virtual: v)
            let segEnd = loop.map { $0.upperBound } ?? .infinity
            let step = min(v1 - v, segEnd - t)
            guard step > 0 else { v += 0.001; continue }
            for n in notes where n.t >= t && n.t < t + step {
                emit(n, at: startHost + (v + (n.t - t)) / speed + lag)
            }
            v += step
        }
        scheduledUntil = v1
    }

    private func emit(_ n: (t: Double, note: UInt8, vel: UInt8), at host: Double) {
        guard host > HostClock.now() - 0.03 else { return }
        if sound == .kit {
            midi.send(note: n.note, velocity: n.vel, at: host)
        } else {
            let a = model?.audio
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, host - HostClock.now())) { a?.preview(note: n.note, velocity: n.vel) }
        }
    }
}

/// MIDI out to the drum module (its USB MIDI input plays its own sounds), with host-time scheduling.
final class MIDIOut {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var dest: MIDIEndpointRef = 0

    func connect(preferring name: String?) {
        if client == 0 {
            MIDIClientCreateWithBlock("localdrum-out" as CFString, &client, nil)
            MIDIOutputPortCreate(client, "out" as CFString, &port)
        }
        var found: MIDIEndpointRef = 0
        for i in 0..<MIDIGetNumberOfDestinations() {
            let d = MIDIGetDestination(i)
            var n: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(d, kMIDIPropertyDisplayName, &n)
            let s = (n?.takeRetainedValue() as String?) ?? ""
            if let name, s == name { found = d; break }
            if found == 0, !s.localizedCaseInsensitiveContains("IAC"), !s.localizedCaseInsensitiveContains("network") { found = d }
        }
        dest = found
    }

    func send(note: UInt8, velocity: UInt8, at host: Double) {
        guard dest != 0 else { return }
        let ticks = HostClock.ticks(host)
        var list = MIDIPacketList()
        var p = MIDIPacketListInit(&list)
        let on: [UInt8] = [0x99, note, velocity], off: [UInt8] = [0x89, note, 0]
        p = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, p, ticks, 3, on)
        p = MIDIPacketListAdd(&list, MemoryLayout<MIDIPacketList>.size, p, ticks + HostClock.ticks(0.06), 3, off)
        MIDISend(port, dest, &list)
    }
}
