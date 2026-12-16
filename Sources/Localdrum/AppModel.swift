import AppKit
import Foundation
import LocaldrumKit
import PDFKit
import Observation

/// A hit as shown live. `host` is the corrected host time (s) at which the pad was struck.
struct LiveHit: Identifiable, Sendable {
    let id = UUID()
    var host: Double
    var note: Int
    var velocity: Int
    var piece: DrumPiece
    var deviationMs: Double?
    var grade: TimingGrade?
}

/// A metronome beat as the player heard it (host s).
struct LiveBeat: Sendable {
    var host: Double
    var beat: Int
    var bpm: Double
    var audible: Bool
}

/// Rolling numbers over the last hits.
struct LiveStats: Sendable {
    var inTime: Double?
    var meanMs: Double?
    var sdMs: Double?
    var bpm: Double?
}

struct Recording {
    var folder: TakeFolder
    var startHost: Double
    var startDate: Date
    var mode: PracticeMode
    var hits: [Hit] = []
    var clicks: [ClickEvent] = []
    var controls: [ControlEvent] = []
    var videoStartHost: Double?
    var device: String?
    /// the song playing when the take started, and (take time, song position) readings while it played
    var track: NowPlaying.Track?
    var songSamples: [(take: Double, song: Double)] = []
}

/// One run of an exercise: a loop of chart bars against the metronome, judged pass by pass.
struct ExerciseRun {
    var exercise: Exercise
    var passes: [Pass] = []
    struct Pass: Identifiable {
        var index: Int
        var result: NoteMatch.Result
        var id: Int { index }
        var summary: String {
            var parts = ["\(result.matched)/\(result.expected)"]
            if !result.missed.isEmpty { parts.append("\(result.missed.count) missed") }
            if !result.wrongDrum.isEmpty { parts.append("\(result.wrongDrum.count) wrong drum") }
            if !result.extra.isEmpty { parts.append("\(result.extra.count) extra") }
            return parts.joined(separator: " · ")
        }
    }
    /// count-in before the first pass
    var countInBeats: Int { exercise.beatsPerBar }
    /// the metronome beat the run started on (0 at the start; later when the tempo changed under way)
    var firstBeat = 0
    var countIn = true
    func startBeat(ofPass k: Int) -> Int { firstBeat + (countIn ? countInBeats : 0) + k * exercise.loopBeats }
}

struct Calibration {
    var startBeat: Int?
    var deviations: [Double] = []
    var beatsHeard = 0
    static let beats = 20
    static let skip = 4
}

enum SidebarItem: Hashable {
    case practice, kit
    case take(URL)
    case song(URL)
    case space(URL)
    /// every song and chart; every take
    case library, takes
}

@MainActor @Observable
final class AppModel {
    var settings: Settings {
        didSet { if settings != oldValue { applySettings(old: oldValue) } }
    }
    let audio = AudioEngine()
    let camera = Camera()
    @ObservationIgnored private let midi = MIDIInput()

    var selection: SidebarItem? = .practice
    var midiSources: [String] = []
    var cameras: [Camera.Device] = []
    var microphones: [Camera.Device] = []
    var cameraAllowed = false

    // live
    var hits: [LiveHit] = []
    var beats: [LiveBeat] = []
    var stats = LiveStats()
    var isClicking = false
    var lastHit: LiveHit?
    /// hits since the mode was chosen or the take started (`hits` only keeps the last few hundred for drawing)
    var hitCount = 0
    @ObservationIgnored var now: Double = HostClock.now()

    // songs
    var nowPlaying: NowPlaying.Track?
    var songs: [SongFolder] = []
    var spaces: [SpaceFolder] = []
    /// bumped when anything in a space changes
    var spacesRevision = 0
    /// a space's day being practised (the full-window guided session)
    var session: SessionRunner?
    var showNewSpace = false
    /// a chart or take to put in the space being made ("Add to Space › New Space…")
    var pendingSpaceItem: (name: String, take: Bool)?
    /// bumped when anything in a song folder changes, so song views reload
    var songsRevision = 0
    var exercise: ExerciseRun?
    @ObservationIgnored private let player = NowPlaying()
    let chartMaker = ChartMaker()
    @ObservationIgnored private(set) var chartPlayer: ChartPlayer!
    // the agent beside you (Claude Code or Codex in a terminal), and what it needs to know
    @ObservationIgnored let agents = Agents()
    @ObservationIgnored let agentSession = AgentSession()
    @ObservationIgnored let agentLink = AgentLink()
    /// the iPad on the music stand
    let stage = StageServer()
    var showAgent = UserDefaults.standard.object(forKey: "showAgent") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showAgent, forKey: "showAgent") }
    }
    /// new / imported charts (NewChartView)
    var showNewChart = false
    var showImportChart = false
    var importNote: String?
    func transcribeWithAgent(_ folder: SongFolder) {
        askAgent("Transcribe the entire recording for song folder \(folder.url.lastPathComponent) using the localdrum transcription SOP. Review the audio evidence and propose a new song chart.")
    }

    /// Ask the agent something about what's on screen (the panel opens if closed).
    func askAgent(_ text: String, in dir: URL? = nil) {
        showAgent = true
        if let dir, let a = agents.current { agentSession.start(a, in: dir) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(agentSession.running && agentSession.dir == (dir ?? agentSession.dir) ? 50 : 3000))
            agentSession.say(text)
        }
    }
    /// recent hit times, to notice that you've started playing along
    @ObservationIgnored private var recentHits: [Double] = []

    // recording / review
    var recording: Recording?
    var lastTake: (folder: TakeFolder, take: Take, analysis: TakeAnalysis?)?
    var takes: [TakeFolder] = []
    @ObservationIgnored private var takeCache: [URL: (Take, TakeAnalysis?)] = [:]
    var isSaving = false
    /// the song the last take was filed under
    var lastSong: SongFolder?

    // kit learning
    var learning: DrumPiece?
    var learnQueue: [DrumPiece] = []

    // latency calibration
    var calibration: Calibration?

    @ObservationIgnored private var lastFreeEstimate = 0.0
    @ObservationIgnored private var ticker: Timer?
    /// bumps when the drum plugin loads or its settings change (views showing the drum sound redraw)
    var drumSoundChanges = 0

    var kitConnected: Bool { !midiSources.isEmpty }
    var deviceName: String? { midiSources.first }

    init() {
        settings = Settings.load()
        audio.playsKitSounds = settings.playKitSounds
        chartMaker.keepRecordings = settings.keepRecordings
        pushClickSettings()
        let a = audio
        midi.start(playNote: { n, v in a.playNote(n, velocity: v) }) { [weak self] m in
            Task { @MainActor in self?.receive(m) }
        }
        Task { [weak self] in
            guard let stream = self?.midi.sourceNames() else { return }
            for await names in stream { self?.sourcesChanged(names) }
        }
        Task { [weak self] in
            guard let notes = self?.audio.configurationChanges else { return }
            for await _ in notes { self?.audio.restartIfNeeded() }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        refreshTakes()
        refreshSongs()
        songs.forEach { SongLibrary.migrateTakesToMyChart($0) }        // takes now go into "my chart"
        refreshSongs()
        refreshDevices()
        player.start { [weak self] t in Task { @MainActor in self?.trackChanged(t) } }
        if settings.recordVideo { Task { await enableCamera() } }
        chartPlayer = ChartPlayer(model: self)
        PluginDrums.shared.onChange = { [weak self] in self?.drumSoundChanges += 1 }
        Task { await PluginDrums.shared.load(settings.drumPlugin) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PluginDrums.shared.saveState() }   // a Task would never run: the app is quitting
        }
        chartPlayer.onTake = { [weak self] take in self?.saveSongTake(take) }
        // what the agent (or anything else) changes in the library shows up at once
        refreshSpaces()
        agentLink.watch([SongLibrary.root(), SpaceLibrary.root()]) { [weak self] in self?.refreshSongs(); self?.refreshSpaces() }
        stage.onCommand = { [weak self] c in self?.stageCommand(c) }
        if settings.stageOn { stage.start() }
        runSelfTestIfAsked()
        // LOCALDRUM_SHOW=kit | latest | song | library | space:<f> | song:<f> | take:<f> — open a page at launch (for checking the UI without clicking)
        switch ProcessInfo.processInfo.environment["LOCALDRUM_SHOW"] {
        case "kit": selection = .kit
        case "latest": if let f = takes.first { selection = .take(f.url) }
        case "song": if let f = songs.first { selection = .song(f.url) }
        case "library": selection = .library
        case let v? where v.hasPrefix("space:"):           // space:<folder name>; LOCALDRUM_SESSION=1 also opens today's session
            if let f = spaces.first(where: { $0.name == String(v.dropFirst(6)) }) {
                selection = .space(f.url)
                if ProcessInfo.processInfo.environment["LOCALDRUM_SESSION"] != nil, let sp = try? f.load(), let d = sp.today {
                    session = SessionRunner(folder: f, space: sp, day: d, model: self)
                }
            }
        case let v? where v.hasPrefix("take:"):            // take:<folder name>
            if let f = takes.first(where: { $0.url.lastPathComponent == String(v.dropFirst(5)) }) { selection = .take(f.url) }
        case let v? where v.hasPrefix("song:"):            // song:<folder name>
            if let f = songs.first(where: { $0.url.lastPathComponent == String(v.dropFirst(5)) }) { selection = .song(f.url) }
            // LOCALDRUM_AUTOPLAY=<seconds>: start the song player there, muted (for checking playback without clicking)
            if let at = ProcessInfo.processInfo.environment["LOCALDRUM_AUTOPLAY"].flatMap(Double.init) {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2.5))
                    chartPlayer.setMuted(true)
                    chartPlayer.play(from: at)
                    // LOCALDRUM_AUTORECORD=1: record a take meanwhile (pair with scripts/fake-kit.swift)
                    let rec = ProcessInfo.processInfo.environment["LOCALDRUM_AUTORECORD"] != nil
                    // a test take is never saved into the library: it only reports what it would have done
                    let saveTake = chartPlayer.onTake
                    if rec {
                        chartPlayer.onTake = { take in
                            let line = "AUTORECORD \(take.hits.count) hits, song from \(take.song?.segments.first?.offset ?? -1)"
                            try? line.write(toFile: NSTemporaryDirectory() + "localdrum-autorecord.txt", atomically: true, encoding: .utf8)
                        }
                        chartPlayer.record()
                    }
                    try? await Task.sleep(for: .seconds(8))
                    if rec { chartPlayer.stopRecording(); chartPlayer.onTake = saveTake }
                    chartPlayer.pause()
                    chartPlayer.setMuted(false)                 // never left muted
                }
            }
        case "exercise":                        // the first exercise of the first song's first trouble spot
            if let f = songs.first, let song = try? f.song(), let chart = f.currentChart() {
                let cmps = SongLibrary.takes(forSongID: song.id).compactMap { ChartCompare.compare(take: $0.1, chart: chart, song: song) }
                if let ex = Coach.troubleSpots(cmps, song: song, chart: chart).first?.exercises.first { startExercise(ex) }
            }
        default: break
        }
    }

    /// `LOCALDRUM_SELFTEST=<seconds>`: record one take of that length right after launch, print its summary on
    /// stdout and quit — for checking the whole path (MIDI → clock → take → analysis) without clicking.
    /// Combine with `LOCALDRUM_TAKES=<tmp dir>` so test takes don't land among real ones.
    private func runSelfTestIfAsked() {
        // LOCALDRUM_SELFTEST_EXPORT=<song folder name>[:mine]: export its chart to /tmp/ld-chart.pdf and
        // /tmp/ld-chart.musicxml (nothing written into the library), report to /tmp/ld-export.txt, quit
        if let v = ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST_EXPORT"] {
            Task { @MainActor in
                let parts = v.split(separator: ":"), mine = parts.count > 1 && parts[1] == "mine"
                var report = ""
                if let f = songs.first(where: { $0.url.lastPathComponent == String(parts[0]) }), let song = try? f.song(),
                   let chart = mine ? f.currentMyChart() : f.currentChart() {
                    let p = ScoreExport.payload(song: song, chart: chart, mine: mine, transcriber: f.hasAudio ? settings.yourName : nil)
                    do {
                        try await ScoreExport.pdf(p, to: URL(filePath: "/tmp/ld-chart.pdf"))
                        try ScoreExport.musicXML(chart: chart, info: p.info!, barCount: song.barCount, sections: p.sections,
                                                 to: URL(filePath: "/tmp/ld-chart.musicxml"))
                        report = "pages \(PDFDocument(url: URL(filePath: "/tmp/ld-chart.pdf"))?.pageCount ?? 0), sections \(p.sections.map { $0 + 1 })"
                    } catch { report = "failed: \(error)" }
                } else { report = "no such song or chart" }
                try? report.write(toFile: "/tmp/ld-export.txt", atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        // LOCALDRUM_SELFTEST_PLUGIN=<name>: load that drum plugin (not saved in settings), hit every drum once a
        // second, write /tmp/ld-plugin.caf and a report to /tmp/ld-plugin.txt, quit
        if let name = ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST_PLUGIN"] {
            Task { @MainActor in
                var report = ""
                if let c = PluginDrums.installed().first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
                    let t0 = Date()
                    await PluginDrums.shared.load(PluginDrums.ref(c))
                    report += "\(c.name): \(PluginDrums.shared.status) after \(String(format: "%.1f", Date().timeIntervalSince(t0))) s\n"
                    if ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST_PLUGIN_WINDOW"] != nil {      // and show its window
                        PluginDrums.shared.openWindow()
                        try? await Task.sleep(for: .seconds(6))
                    }
                    report += PluginDrums.shared.diagnose()
                    if ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST_PLUGIN_SCAN"] != nil {    // every key, 0.6 s apart
                        _ = PluginDrums.shared.renderNotes((0..<128).map { (Double($0) * 0.6 + 0.2, $0, 110) }, duration: 128 * 0.6,
                                                           to: URL(filePath: "/tmp/ld-plugin-scan.caf"))
                    }
                    let pieces = DrumPiece.allCases.filter { $0 != .other }
                    report += "order: " + pieces.map { "\($0)=\(PluginDrums.shared.note(for: $0))" }.joined(separator: " ") + "\n"
                    let hits = pieces.enumerated().map { (Double($0.offset) + 0.5, $0.element, 110) }
                    let t1 = Date()
                    let out = PluginDrums.shared.render(hits, duration: Double(pieces.count) + 1, to: URL(filePath: "/tmp/ld-plugin.caf"))
                    report += "render: \(out?.path ?? "failed") in \(String(format: "%.2f", Date().timeIntervalSince(t1))) s\n"
                } else {
                    report += "no plugin matching \(name): \(PluginDrums.installed().map(\.name))\n"
                }
                try? report.write(toFile: "/tmp/ld-plugin.txt", atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        // LOCALDRUM_SELFTEST_RENDER=<song folder name>: render its chart to audio, print the file, quit
        if let name = ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST_RENDER"] {
            Task { @MainActor in
                let f = songs.first { $0.url.lastPathComponent == name }
                let out = f.flatMap { f in (try? f.song()).flatMap { s in f.currentChart().flatMap { ChartRenderer.render($0, song: s, kit: settings.kit, folder: f) } } }
                try? (out?.path ?? "failed").write(toFile: "/tmp/ld-render.txt", atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        // LOCALDRUM_SELFTEST_TAP=<file>: listen to the music app for 6 s, write what arrived to <file>, quit
        if let out = ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST_TAP"] {
            Task { @MainActor in
                let tap = AppAudioTap()
                var report = "processes: \(AppAudioTap.audioProcesses(bundlePrefix: NowPlaying.spotifyBundleID))\n"
                do {
                    try tap.start(bundlePrefix: NowPlaying.spotifyBundleID)
                    try? await Task.sleep(for: .seconds(6))
                    let blocks = tap.drain()
                    let n = blocks.reduce(0) { $0 + $1.samples.count }
                    let rms = (blocks.flatMap(\.samples).reduce(Float(0)) { $0 + $1 * $1 } / Float(max(1, n))).squareRoot()
                    report += "callbacks \(tap.callbacks.load(ordering: .relaxed)) layout \(tap.lastLayout.withLock { $0 }) format \(tap.formatNote)\n\(tap.startNote)\n"
                    report += "rate \(tap.sampleRate) blocks \(blocks.count) samples \(n) (\(Double(n) / tap.sampleRate) s) rms \(rms)\n"
                    if let f = blocks.first, let l = blocks.last { report += "host span \(l.host - f.host)\n" }
                } catch { report += "error: \(error)\n" }
                tap.stop()
                try? report.write(toFile: out, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
            return
        }
        // LOCALDRUM_SELFTEST_CHART=<audio file>: chart that file as a test song, print the result and quit
        if let f = ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST_CHART"] {
            Task { @MainActor in
                let ref = SongRef(id: "test:selftest", title: "Self-test song", artist: "localdrum", duration: 36)
                guard let folder = try? SongLibrary.folder(for: ref) else { print("SELFTEST no folder"); NSApp.terminate(nil); return }
                let t0 = Date()
                chartMaker.analyseFile(URL(filePath: f), for: folder)
                try? await Task.sleep(for: .milliseconds(300))
                while chartMaker.phase == .making && Date().timeIntervalSince(t0) < 300 {
                    if case let .failed(m) = chartMaker.phase { print("SELFTEST failed: \(m)"); break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let song = try? folder.song(), shown = SongLibrary.displayChart(folder)
                print(String(format: "SELFTEST chart %@ · %.0f%% covered · %.1f BPM · %d notes · v%@ · %.0f s",
                             shown?.isDraft == true ? "draft" : "final", (folder.audioChart()?.progress ?? 0) * 100, song?.bpm ?? 0,
                             shown?.chart.notes.count ?? 0, song?.currentVersion.map(String.init) ?? "-", Date().timeIntervalSince(t0)))
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        guard let v = ProcessInfo.processInfo.environment["LOCALDRUM_SELFTEST"], let secs = Double(v) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            startRecording()
            try? await Task.sleep(for: .seconds(secs))
            stopRecording()
            while isSaving { try? await Task.sleep(for: .milliseconds(100)) }
            let out = lastTake.map { "\($0.folder.url.path)\t\($0.take.hits.count) hits\t\($0.take.clicks.count) clicks\t\($0.analysis?.summary ?? "no analysis")" }
                ?? "no take saved"
            print("SELFTEST \(out)")
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    // MARK: settings

    private func applySettings(old: Settings) {
        try? settings.save()
        if settings.stageOn != old.stageOn { settings.stageOn ? stage.start() : stage.stop() }
        audio.playsKitSounds = settings.playKitSounds
        chartMaker.keepRecordings = settings.keepRecordings
        pushClickSettings()
        if settings.recordVideo && (!old.recordVideo || settings.cameraID != old.cameraID || settings.microphoneID != old.microphoneID) {
            Task { await enableCamera() }
        } else if !settings.recordVideo && old.recordVideo {
            camera.stop()
        }
        if settings.mode != old.mode {
            stopClick()
            stats = LiveStats()
            hitCount = 0
        }
    }

    private func pushClickSettings() {
        guard exercise == nil, calibration == nil else { return }   // those run their own click
        let s = settings
        audio.configure { c in
            if !c.running { c.bpm = s.bpm }
            c.beatsPerBar = s.beatsPerBar
            c.accent = s.accentFirstBeat
            c.volume = s.clickVolume
            c.trainerOn = s.trainerOn
            c.trainerStep = s.trainerStep
            c.trainerBars = s.trainerBars
            c.trainerMax = s.trainerMax
            c.gapOn = s.gapOn
            c.gapPlay = s.gapPlayBars
            c.gapMute = s.gapMuteBars
        }
    }

    func setTempo(_ bpm: Double) {
        let v = min(300, max(20, bpm.rounded()))
        settings.bpm = v
        audio.configure { $0.bpm = v }
    }

    private func sourcesChanged(_ names: [String]) {
        midiSources = names
        if settings.kitIsAutomatic, let n = names.first {
            let preset = KitMap.preset(forDevice: n)
            if settings.kit.name != preset.name {
                settings.kit = preset
                settings.seenNotes = []
            }
        }
    }

    func refreshDevices() {
        cameras = Camera.cameras()
        microphones = Camera.microphones()
    }

    func enableCamera() async {
        cameraAllowed = await Camera.requestAccess()
        refreshDevices()
        if cameraAllowed && settings.recordVideo { camera.start(cameraID: settings.cameraID, microphoneID: settings.microphoneID) }
    }

    // MARK: metronome

    func toggleClick() {
        if exercise != nil { stopExercise(); return }
        isClicking ? stopClick() : startClick()
    }

    func startClick() {
        guard settings.mode == .click || calibration != nil else { return }
        setTempo(settings.bpm)
        audio.startClick()
        isClicking = true
        beats.removeAll()
    }

    func stopClick() {
        audio.stopClick()
        isClicking = false
        audio.configure { [bpm = settings.bpm] in $0.bpm = bpm }   // undo the speed trainer
    }

    /// heard time of a click: engine output time + device latency + the user's correction
    private func heard(_ host: Double) -> Double { host + audio.deviceLatency + settings.outputLatencyMs / 1000 }

    private func tick() {
        now = HostClock.now()
        for b in audio.drainBeats() {
            let beat = LiveBeat(host: heard(b.host), beat: b.beat, bpm: b.bpm, audible: b.audible)
            beats.append(beat)
            if var r = recording {
                r.clicks.append(ClickEvent(t: beat.host - r.startHost, beat: b.beat, bpm: b.bpm, audible: b.audible))
                recording = r
            }
            if calibration != nil { calibrationBeat(beat) }
        }
        if beats.count > 64 { beats.removeFirst(beats.count - 64) }
        if hits.count > 400 { hits.removeFirst(hits.count - 400) }
        if settings.mode == .free, now - lastFreeEstimate > 1 {
            lastFreeEstimate = now
            let recent = hits.filter { now - $0.host < 12 }.map { Hit(t: $0.host, note: $0.note, velocity: $0.velocity, piece: $0.piece) }
            stats.bpm = BeatTracker.track(recent)?.bpm
        }
        if exercise != nil { judgeExercise() }
    }

    // MARK: hits

    private func receive(_ m: MIDIHit) {
        switch m.kind {
        case let .control(cc, value):
            chartPlayer?.recordControl(host: m.host, controller: cc, value: value)
            if var r = recording {
                r.controls.append(ControlEvent(t: m.host - settings.inputLatencyMs / 1000 - r.startHost, controller: cc, value: value))
                recording = r
            }
        case let .note(note, velocity):
            if let piece = learning {
                assign(note: note, to: piece)
            }
            if !settings.seenNotes.contains(note) { settings.seenNotes.insert(note) }
            maybeStartChartFromPlaying(at: m.host)
            chartPlayer?.recordHit(host: m.host - settings.inputLatencyMs / 1000, note: note, velocity: velocity,
                                   piece: settings.kit.piece(for: note))
            let t = m.host - settings.inputLatencyMs / 1000
            var h = LiveHit(host: t, note: note, velocity: velocity, piece: settings.kit.piece(for: note))
            if isClicking, let d = deviation(at: t) {
                h.deviationMs = d
                h.grade = settings.strictness.grade(d)
            }
            hits.append(h)
            hitCount += 1
            lastHit = h
            if h.grade != nil { updateStats() }
            if var r = recording {
                r.hits.append(Hit(t: t - r.startHost, note: note, velocity: velocity, piece: h.piece))
                if r.device == nil { r.device = m.source }
                recording = r
            }
            if calibration != nil, let d = h.deviationMs { calibration?.deviations.append(d) }
        }
    }

    /// Deviation (ms) from the nearest grid slot, extrapolating from the latest heard click.
    private func deviation(at t: Double) -> Double? {
        guard let last = beats.last(where: { $0.host <= t + 0.25 }) ?? beats.last else { return nil }
        let step = 60 / last.bpm / Double(max(1, calibration == nil ? settings.subdivision : 1))
        let k = ((t - last.host) / step).rounded()
        return (t - (last.host + k * step)) * 1000
    }

    private func updateStats() {
        let recent = hits.suffix(48).compactMap(\.deviationMs)
        guard !recent.isEmpty else { return }
        let m = recent.reduce(0, +) / Double(recent.count)
        let sd = recent.count > 1 ? (recent.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(recent.count - 1)).squareRoot() : 0
        let inTime = Double(recent.filter { settings.strictness.grade($0) == .inTime }.count) / Double(recent.count)
        stats = LiveStats(inTime: inTime, meanMs: m, sdMs: sd, bpm: isClicking ? audio.currentBPM : stats.bpm)
    }

    // MARK: recording

    func toggleRecording() { recording == nil ? startRecording() : stopRecording() }

    func startRecording() {
        guard recording == nil, !isSaving else { return }
        let folder = TakeStore.newFolder()
        try? FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        recording = Recording(folder: folder, startHost: HostClock.now(), startDate: Date(), mode: settings.mode,
                              device: deviceName, track: nowPlaying)
        hits.removeAll()
        hitCount = 0
        stats = LiveStats()
        if settings.mode == .click && !isClicking { startClick() }
        if settings.recordVideo && cameraAllowed {
            camera.startRecording(to: folder.url.appending(path: "video.mov")) { [weak self] host in
                Task { @MainActor in self?.recording?.videoStartHost = host }
            }
        }
    }

    func stopRecording() {
        guard let r = recording else { return }
        recording = nil
        let end = HostClock.now()
        if isClicking { stopClick() }
        isSaving = true
        let s = settings
        var take = Take(createdAt: r.startDate, mode: r.mode, beatsPerBar: s.beatsPerBar, subdivision: s.subdivision,
                        bpm: r.mode == .click ? s.bpm : nil, duration: end - r.startHost, device: r.device, kit: s.kit,
                        inputLatencyMs: s.inputLatencyMs, outputLatencyMs: s.outputLatencyMs + audio.deviceLatency * 1000,
                        clicks: r.clicks, hits: r.hits, controls: r.controls)
        if let tr = r.track {
            let delay = s.songDelayMs / 1000 + audio.deviceLatency
            let segs = SongRef.segments(from: r.songSamples).map { SongRef.Segment(from: $0.from, to: $0.to, offset: $0.offset - delay) }
            if !segs.isEmpty {
                take.song = SongRef(id: tr.id, title: tr.title, artist: tr.artist, duration: tr.duration, segments: segs)
            }
        }
        let finish: @MainActor (URL?) -> Void = { [weak self] url in
            guard let self else { return }
            if url != nil, let v = r.videoStartHost {
                take.video = VideoRef(file: "video.mov", start: v - r.startHost)
            }
            self.save(take, in: r.folder)
        }
        if s.recordVideo && cameraAllowed {
            camera.stopRecording { url in Task { @MainActor in finish(url) } }
        } else {
            finish(nil)
        }
    }

    private func save(_ take: Take, in folder: TakeFolder) {
        defer { isSaving = false }
        guard !take.hits.isEmpty || take.video != nil else {
            try? FileManager.default.removeItem(at: folder.url)         // nothing played: don't keep an empty take
            return
        }
        do { try folder.save(take) } catch { NSLog("localdrum: saving take failed: \(error)") }
        let a = Analyzer.analyze(take, strictness: settings.strictness)
        takeCache[folder.url] = (take, a)
        lastTake = (folder, take, a)
        if take.song != nil {
            lastSong = try? SongLibrary.ingest(take, name: folder.url.lastPathComponent)
            refreshSongs()
        } else {
            lastSong = nil
        }
        refreshTakes()
    }

    func refreshTakes() { takes = TakeStore.list() }

    /// A take recorded in the song player: save it, file it under the song (its bars are compared with the chart).
    private func saveSongTake(_ take: Take) {
        let folder = TakeStore.newFolder(at: take.createdAt)
        guard !take.hits.isEmpty, (try? folder.save(take)) != nil else { return }
        // learn the delay the system doesn't report: how late this take was against the song's own drums
        if let ref = take.song, let sf = songFolder(id: ref.id), let s = try? sf.song() {
            let lag = TakeCorrection.globalLag(TakeCorrection.songHits(take),
                                               reference: TakeCorrection.reference(audio: sf.audioChart()?.notes, chart: sf.currentChart(), grid: s.grid))
            if abs(lag) > 0.02 { settings.playerDelayMs = max(0, min(600, settings.playerDelayMs + lag * 1000)).rounded() }
        }
        lastSong = try? SongLibrary.ingest(take, name: folder.url.lastPathComponent)
        lastSongTake = folder
        refreshTakes()
        refreshSongs()
    }

    /// the last take recorded in the song player (the song page shows what became of it)
    var lastSongTake: TakeFolder?

    /// Choose the drum plugin (nil: the Mac's basic drums); renders made with another sound aren't reused.
    func setDrumPlugin(_ r: PluginRef?) {
        settings.drumPlugin = r
        Task { await PluginDrums.shared.load(r) }
    }

    /// Export "my version": the song's music (without its drums, if split) with the take's drums, as an m4a in the
    /// take folder; shown in Finder.
    func exportVersion(_ folder: TakeFolder, tightened: Bool) {
        guard let take = try? folder.load(), let ref = take.song, let sf = songFolder(id: ref.id), let song = try? sf.song() else { return }
        let lagRef = TakeCorrection.reference(audio: sf.audioChart()?.notes, chart: sf.currentChart(), grid: song.grid)
        let hits = TakeCorrection.tightened(take, song: song, chart: sf.currentChart(), amount: tightened ? 0.5 : 0, reference: lagRef)
        let drums = folder.url.appending(path: tightened ? "my-drums-tight-v2-\(ChartRenderer.soundTag).caf" : "my-drums-aligned-v2-\(ChartRenderer.soundTag).caf")
        if !FileManager.default.fileExists(atPath: drums.path) {
            guard ChartRenderer.render(hits.map { ($0.t, $0.piece, $0.velocity) }, duration: song.duration, to: drums) != nil else { return }
        }
        let music = sf.hasStems ? sf.musicStemFile : sf.recordingFile
        let out = folder.url.appending(path: tightened ? "my-version-tightened.m4a" : "my-version-aligned.m4a")
        Task.detached {
            if VersionMixer.mix([music, drums], to: out) {
                await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([out]) }
            }
        }
    }

    func load(_ folder: TakeFolder) -> (Take, TakeAnalysis?)? {
        if let c = takeCache[folder.url] { return c }
        guard let t = try? folder.load() else { return nil }
        let a = Analyzer.analyze(t, strictness: settings.strictness)
        takeCache[folder.url] = (t, a)
        return (t, a)
    }

    func rename(_ folder: TakeFolder, to title: String) {
        guard var t = load(folder)?.0 else { return }
        t.title = title.isEmpty ? nil : title
        try? folder.save(t)
        takeCache[folder.url] = (t, Analyzer.analyze(t, strictness: settings.strictness))
        refreshTakes()
    }

    func trash(_ folder: TakeFolder) {
        try? FileManager.default.trashItem(at: folder.url, resultingItemURL: nil)
        takeCache[folder.url] = nil
        if lastTake?.folder == folder { lastTake = nil }
        if selection == .take(folder.url) { selection = .practice }
        refreshTakes()
    }

    @discardableResult
    func exportForLocalcut(_ folder: TakeFolder) -> [URL] {
        guard let (t, a) = load(folder), let a else { return [] }
        let files = (try? LocalcutExport.write(take: t, analysis: a, to: folder.localcutDir)) ?? []
        if let f = files.first { NSWorkspace.shared.activateFileViewerSelecting([f]) }
        return files
    }

    // MARK: songs

    private func trackChanged(_ t: NowPlaying.Track?) {
        let newSong = t?.id != nowPlaying?.id
        if t != nowPlaying { nowPlaying = t }
        chartMaker.tick(track: t)
        player.setFast(chartMaker.isListening)
        // a song we started charting before comes back: carry on where we left off
        if newSong, let t, t.playing, !chartMaker.isListening, let f = songFolder(id: t.id),
           f.currentChart() == nil || chartMaker.hasPartial(f), (recordedShare(f) ?? 0) > 0 {
            chartMaker.start(track: t)
        }
        guard var r = recording, let t, t.playing else { return }
        if r.track == nil { r.track = t }                       // the song started after the take
        guard r.track?.id == t.id else { return }               // only the first song of a take
        r.songSamples.append((take: t.host - r.startHost, song: t.position))
        recording = r
    }

    /// Share of a song recorded so far by an unfinished recording (nil if none).
    func recordedShare(_ f: SongFolder) -> Double? {
        if chartMaker.songID == (try? f.song().id), chartMaker.isListening { return chartMaker.progress }
        guard let data = try? Data(contentsOf: f.url.appending(path: "recording-partial.json")),
              let cov = try? JSONDecoder().decode([[Double]].self, from: data), let d = try? f.song().duration, d > 0 else { return nil }
        return min(0.99, cov.reduce(0) { $0 + $1[1] - $1[0] } / d)      // unfinished: never shown as 100%
    }

    func songFolder(id: String) -> SongFolder? { songs.first { (try? $0.song().id) == id } ?? SongLibrary.folder(forSongID: id) }

    /// "Make a chart" for the song that is playing.
    func makeChart() {
        guard let t = nowPlaying else { return }
        chartMaker.start(track: t)
        refreshSongs()
    }

    /// You started playing along with a song that has no chart: start making one.
    private func maybeStartChartFromPlaying(at t: Double) {
        recentHits.append(t)
        recentHits.removeAll { t - $0 > 10 }
        guard settings.autoChart, recentHits.count >= 8, let track = nowPlaying, track.playing, !chartMaker.isListening,
              chartMaker.phase != .needsSetup else { return }
        if let f = songFolder(id: track.id), f.currentChart() != nil || f.audioChart()?.isComplete == true { return }
        chartMaker.start(track: track)
        refreshSongs()
    }

    /// "Use my playing as the chart" (no audio to work from, or you prefer your own version).
    func chartFromTake(_ take: TakeFolder, in folder: SongFolder) {
        guard let t = try? take.load() else { return }
        _ = try? SongLibrary.chartFromTake(t, name: take.url.lastPathComponent, in: folder)
        refreshSongs()
    }

    /// A command from the iPad: for the guided session when one is on, else for the chart player.
    func stageCommand(_ c: Stage.Command) {
        if let run = session {
            switch c {
            case .toggle: if run.phase == .ready { run.start() }
            case .nextBlock: run.next()
            case .endSession: run.end()
            case .faster: run.nudge(4)
            case .slower: run.nudge(-4)
            default: break
            }
            return
        }
        guard let p = chartPlayer, let song = p.loadedSong, let g = song.grid else { return }
        let map = song.bars
        switch c {
        case .toggle: p.toggle()
        case .rewind: p.stop()
        case .previousBar, .nextBar:
            let b = map.bar(at: g.position(at: p.position) + 0.05) + (c == .nextBar ? 1 : -1)
            p.seek(to: max(0, g.time(atPosition: map.start(max(0, b)))))
        case .faster: p.speed = min(ChartPlayer.speedRange.upperBound, ((p.speed + 0.05) * 20).rounded() / 20)
        case .slower: p.speed = max(ChartPlayer.speedRange.lowerBound, ((p.speed - 0.05) * 20).rounded() / 20)
        default: break
        }
    }

    /// A song or chart into the Trash (from there it can be put back); its takes stay.
    func trash(_ f: SongFolder) {
        if case .song(let u) = selection, u == f.url { selection = .library }
        try? FileManager.default.trashItem(at: f.url, resultingItemURL: nil)
        refreshSongs()
    }

    func refreshSpaces() {
        spaces = SpaceLibrary.list()
        spacesRevision += 1
    }

    func newSpace(title: String, about: String) {
        guard let f = try? SpaceLibrary.create(title: title, about: about) else { return }
        if let p = pendingSpaceItem { pendingSpaceItem = nil; toggle(p.name, take: p.take, in: f) }
        refreshSpaces()
        selection = .space(f.url)
    }

    /// Put a chart, song or take into a space (or take it out).
    func toggle(_ item: String, take: Bool, in f: SpaceFolder) {
        guard var s = try? f.load() else { return }
        if take { if s.takes.contains(item) { s.takes.removeAll { $0 == item } } else { s.takes.append(item) } }
        else { if s.materials.contains(item) { s.materials.removeAll { $0 == item } } else { s.materials.append(item) } }
        try? f.save(s)
        refreshSpaces()
    }

    func refreshSongs() {
        songs = SongLibrary.list()
        songsRevision += 1
    }

    /// Song folder of the track that is playing, if it is in the library.
    var nowPlayingSong: SongFolder? {
        guard let id = nowPlaying?.id else { return nil }
        return songs.first { (try? $0.song().id) == id }
    }

    func acceptProposals(_ ids: [String], in folder: SongFolder, line: SongLibrary.Line = .song) {
        _ = try? SongLibrary.accept(ids, in: folder, line: line)
        refreshSongs()
    }

    func rejectProposals(_ ids: [String], in folder: SongFolder, line: SongLibrary.Line = .song) {
        try? SongLibrary.reject(ids, in: folder, line: line)
        refreshSongs()
    }

    func revert(_ folder: SongFolder, to v: Int, line: SongLibrary.Line = .song) {
        _ = try? SongLibrary.revert(to: v, in: folder, line: line)
        refreshSongs()
    }

    // MARK: exercises

    func startExercise(_ ex: Exercise, showPractice: Bool = true) {
        if recording != nil { stopRecording() }
        stopClick()
        if settings.mode != .click { settings.mode = .click }
        if showPractice { selection = .practice }
        exercise = ExerciseRun(exercise: ex)
        audio.configure { c in
            c.bpm = ex.bpm
            c.beatsPerBar = ex.beatsPerBar
            c.trainerOn = false
            c.gapOn = false
        }
        audio.startClick()
        isClicking = true
        beats.removeAll()
        hits.removeAll()
        stats = LiveStats()
    }

    func stopExercise() {
        exercise = nil
        audio.stopClick()
        isClicking = false
        pushClickSettings()
        audio.configure { [bpm = settings.bpm] in $0.bpm = bpm }
    }

    /// Another tempo while it runs (no count-in, the loop starts again on the next beat; recording goes on).
    func setExerciseTempo(_ bpm: Double) {
        guard var run = exercise, let last = beats.last else { return }
        var ex = run.exercise
        ex.speed = bpm / max(1, ex.baseBPM)
        run = ExerciseRun(exercise: ex)
        run.firstBeat = last.beat + 1
        run.countIn = false
        exercise = run
        let newBPM = ex.bpm
        audio.configure { $0.bpm = newBPM }
    }

    func changeExerciseSpeed(by delta: Double) {
        guard let ex = exercise?.exercise else { return }
        var e = ex
        e.speed = min(1.2, max(0.4, ((ex.speed + delta) * 20).rounded() / 20))
        startExercise(e)
    }

    /// Host time of a (fractional) metronome beat, from the latest heard click.
    func beatHost(_ b: Double) -> Double? {
        guard let last = beats.last else { return nil }
        return last.host + (b - Double(last.beat)) * 60 / last.bpm
    }

    /// Target notes of the exercise around now (for drawing): (host time, piece).
    func exerciseTargets(from t0: Double, to t1: Double) -> [(Double, DrumPiece)] {
        guard let run = exercise, let last = beats.last else { return [] }
        let p = 60 / last.bpm
        let ex = run.exercise
        let firstPass = max(0, Int(floor((Double(last.beat) + (t0 - last.host) / p - Double(run.countInBeats)) / Double(ex.loopBeats))))
        var out: [(Double, DrumPiece)] = []
        for k in firstPass...(firstPass + 2) {
            for n in ex.notes {
                guard let h = beatHost(Double(run.startBeat(ofPass: k)) + n.pos), h >= t0, h <= t1 else { continue }
                out.append((h, n.piece))
            }
        }
        return out
    }

    private func judgeExercise() {
        guard var run = exercise, let _ = beats.last else { return }
        let k = run.passes.count
        guard let end = beatHost(Double(run.startBeat(ofPass: k + 1))), now > end + 0.15,
              let start = beatHost(Double(run.startBeat(ofPass: k))) else { return }
        let ex = run.exercise
        let tol = 0.07
        let expected = ex.notes.compactMap { n in beatHost(Double(run.startBeat(ofPass: k)) + n.pos).map { ($0, n.piece) } }
        let played = hits.filter { $0.host >= start - tol && $0.host < end - tol && ex.lanes.includes($0.piece) }
            .map { ($0.host, $0.piece) }
        run.passes.append(.init(index: k, result: NoteMatch.match(expected: expected, played: played, tolerance: tol)))
        exercise = run
    }

    // MARK: kit

    func startLearning() {
        learnQueue = DrumPiece.learnOrder
        learning = learnQueue.first
    }

    func learn(_ piece: DrumPiece) {
        learnQueue = []
        learning = piece
    }

    func skipLearning() {
        if !learnQueue.isEmpty { learnQueue.removeFirst() }
        learning = learnQueue.first
    }

    func stopLearning() {
        learnQueue = []
        learning = nil
    }

    private func assign(note: Int, to piece: DrumPiece, advance: Bool = true) {
        var k = settings.kit
        k.notes[note] = piece
        if !k.name.hasSuffix("(custom)") { k.name += " (custom)" }
        settings.kitIsAutomatic = false
        settings.kit = k
        settings.seenNotes.insert(note)
        if advance { skipLearning() }
    }

    func useKitPreset(_ preset: KitMap) {
        settings.kitIsAutomatic = false
        settings.kit = preset
        settings.seenNotes = []
    }

    /// A pad is confirmed once the kit has actually sent one of its notes.
    func isConfirmed(_ piece: DrumPiece) -> Bool {
        settings.kit.notes(for: piece).contains { settings.seenNotes.contains($0) }
    }

    /// Notes the kit sent that the map doesn't know (they'd show up as "Other").
    var unassignedNotes: [Int] {
        settings.seenNotes.filter { settings.kit.notes[$0] == nil }.sorted()
    }

    func assign(note: Int, toPiece piece: DrumPiece) { assign(note: note, to: piece, advance: false) }

    // MARK: calibration

    func startCalibration() {
        stopClick()
        calibration = Calibration()
        audio.configure { $0.bpm = 90; $0.trainerOn = false; $0.gapOn = false }
        audio.startClick()
        isClicking = true
        beats.removeAll()
    }

    private func calibrationBeat(_ b: LiveBeat) {
        guard var c = calibration else { return }
        c.beatsHeard += 1
        calibration = c
        if c.beatsHeard >= Calibration.beats + 1 { finishCalibration() }
    }

    private func finishCalibration() {
        guard let c = calibration else { return }
        calibration = nil
        audio.stopClick()
        isClicking = false
        pushClickSettings()
        let ds = Array(c.deviations.dropFirst(Calibration.skip)).sorted()
        guard ds.count >= 6 else { return }
        let median = ds[ds.count / 2]
        settings.outputLatencyMs = (settings.outputLatencyMs + median).rounded()
    }

    func cancelCalibration() {
        calibration = nil
        stopClick()
        pushClickSettings()
    }
}
