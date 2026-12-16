import Foundation
import LocaldrumKit

/// A space's day, played block by block (the full-window guided session): each block's chart (or bars of it)
/// loops with the click at its tempo and is recorded as a take; every loop is judged, and after the block's number
/// of clean loops in a row the tempo goes up a step, up to its target. When the time is up the next block starts.
/// At the end the session is saved into the space, and the agent reviews it.
@MainActor @Observable
final class SessionRunner {
    enum Phase: Equatable { case ready, playing, review }
    let folder: SpaceFolder
    let space: Space
    let day: Space.Day
    private(set) var phase: Phase = .ready
    private(set) var index = 0
    private(set) var results: [Space.BlockResult] = []
    var note = ""
    /// hear the block's chart through the drum sound, along with the click (sample-locked to it)
    var hearChart = UserDefaults.standard.object(forKey: "sessionHearChart") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hearChart, forKey: "sessionHearChart"); scheduled = nil; if !hearChart { model?.audio.stopSong() } }
    }
    /// the loop's audio as scheduled: for which exercise start beat and tempo
    private var scheduled: (firstBeat: Int, bpm: Double)?
    // the block under way
    private(set) var bpm: Double = 0
    private(set) var startBpm: Double = 0
    private(set) var loops = 0
    private(set) var cleanLoops = 0
    private(set) var cleanInARow = 0
    private(set) var bestClean: Double?
    private(set) var lastLoop: String?
    private(set) var blockStarted = Date()
    private(set) var matched = 0
    private(set) var expected = 0
    private var judged = 0
    private var timer: Timer?
    private var take: String?
    private let startedAt = Date()
    /// the chart of the block under way (for the page)
    private(set) var song: Song?
    private(set) var chart: Chart?
    weak var model: AppModel?

    init(folder: SpaceFolder, space: Space, day: Space.Day, model: AppModel) {
        self.folder = folder; self.space = space; self.day = day; self.model = model
    }

    var block: Space.Block? { day.blocks.indices.contains(index) ? day.blocks[index] : nil }
    var elapsed: Double { phase == .playing ? Date().timeIntervalSince(blockStarted) : 0 }
    var remaining: Double { max(0, (block?.minutes ?? 0) * 60 - elapsed) }

    func start() { begin(0) }

    private func begin(_ i: Int) {
        guard let model else { return }
        index = i
        guard let b = block else { finish(); return }
        phase = .playing
        loops = 0; cleanLoops = 0; cleanInARow = 0; bestClean = nil; lastLoop = nil; matched = 0; expected = 0; judged = 0
        blockStarted = Date()
        song = nil; chart = nil
        if let name = b.chart, let f = model.songs.first(where: { $0.url.lastPathComponent == name }), let s = try? f.song(),
           let c = f.currentChart() {
            song = s; chart = c
            let range = b.barRange ?? 0...max(0, s.barCount - 1)
            bpm = space.nextBpm(b) ?? (s.tempos?.first?.bpm ?? s.bpm ?? 100)
            startBpm = bpm
            var ex = Exercise(song: s, chart: c, firstBar: range.lowerBound, bars: range.count, speed: 1, lanes: .all)
            ex.speed = bpm / max(1, ex.baseBPM)
            model.startExercise(ex, showPractice: false)
        } else {                                                        // no chart: playing with the click
            bpm = b.bpm ?? model.settings.bpm
            startBpm = bpm
            model.stopExercise()
            model.setTempo(bpm)
            if !model.isClicking { model.toggleClick() }
        }
        model.startRecording()
        take = model.recording?.folder.url.lastPathComponent
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        publish()
    }

    private func tick() {
        guard phase == .playing, let model, let b = block else { return }
        scheduleSound()
        if let run = model.exercise, run.passes.count > judged {
            for p in run.passes[judged...] {
                let r = p.result
                loops += 1
                matched += r.matched; expected += r.expected
                let clean = r.expected > 0 && r.matched == r.expected && r.wrongDrum.isEmpty && r.extra.isEmpty
                if clean { cleanLoops += 1; cleanInARow += 1; bestClean = max(bestClean ?? 0, bpm) } else { cleanInARow = 0 }
                lastLoop = clean ? "clean" : p.summary
                // a step faster after enough clean loops in a row, up to the target
                if let target = b.targetBpm, bpm < target, cleanInARow >= (b.cleanLoops ?? 3) {
                    bpm = min(target, bpm + (b.step ?? 4))
                    cleanInARow = 0
                    model.setExerciseTempo(bpm)
                    judged = 0
                    return
                }
            }
            judged = run.passes.count
        }
        if remaining <= 0 { next() }
    }

    /// A step faster or slower now (from the iPad), within the block's range.
    func nudge(_ delta: Double) {
        guard phase == .playing, model?.exercise != nil else { return }
        bpm = max(30, min(300, bpm + delta))
        cleanInARow = 0
        model?.setExerciseTempo(bpm)
        judged = 0
    }

    /// End this block (time's up, or the player moves on) and start the next.
    func next() {
        guard phase == .playing, let b = block else { return }
        endBlock(b)
        begin(index + 1)
    }

    /// Stop here: what's been played is kept.
    func end() {
        if phase == .playing, let b = block { endBlock(b) }
        finish()
    }

    private func endBlock(_ b: Space.Block) {
        timer?.invalidate()
        model?.audio.stopSong()
        scheduled = nil
        model?.stopRecording()
        model?.stopExercise()
        if model?.isClicking == true { model?.toggleClick() }
        let minutes = Date().timeIntervalSince(blockStarted) / 60
        guard minutes > 0.1 else { return }
        results.append(Space.BlockResult(block: b.id, minutes: (minutes * 10).rounded() / 10, startBpm: startBpm, endBpm: bpm,
                                         bestCleanBpm: bestClean, loops: loops, cleanLoops: cleanLoops,
                                         notesRight: expected > 0 ? Double(matched) / Double(expected) : nil, take: take))
    }

    // MARK: the chart, heard and followed

    /// quarter notes the loop is long, and where it starts in the chart
    private var loopQuarters: Double { model?.exercise.map { Double($0.exercise.loopBeats) } ?? 0 }
    private var loopStart: Double {
        guard let song, let b = block else { return 0 }
        return song.bars.start((b.barRange ?? 0...0).lowerBound)
    }

    /// The block's bars rendered at the tempo (drum plugin, else the Mac's kit), started on a loop start the
    /// metronome is coming up to — the same engine clock as the click, so they stay together to the sample.
    private func scheduleSound() {
        guard hearChart, let model, let run = model.exercise, let last = model.beats.last, let chart, loopQuarters > 0 else { return }
        if let s = scheduled, s.firstBeat == run.firstBeat, s.bpm == bpm { return }
        let p = 60 / bpm
        // the first loop start at least 0.3 s away
        var k = 0
        while let h = model.beatHost(Double(run.startBeat(ofPass: k))), h < HostClock.now() + 0.3 { k += 1; if k > 50 { return } }
        guard let heardAt = model.beatHost(Double(run.startBeat(ofPass: k))) else { return }
        _ = last
        let q0 = loopStart, len = loopQuarters
        let notes = chart.notes.filter { $0.pos >= q0 - 1e-6 && $0.pos < q0 + len - 1e-6 }.map { n -> ChartNote in var n = n; n.pos -= q0; return n }
        guard let grid = Grid(beats: (0...Int(len) + 2).map { Double($0) * p }, subdivision: 4) else { return }
        let url = FileManager.default.temporaryDirectory.appending(path: "localdrum-session-\(Int(bpm))-\(UUID().uuidString.prefix(6)).caf")
        guard let file = ChartRenderer.render(Performance.strokes(notes, grid: grid), duration: len * p, to: url) else { return }
        // beats are timed as heard; the engine schedules by when it renders
        let renderAt = heardAt - model.audio.deviceLatency - model.settings.outputLatencyMs / 1000
        model.audio.setMix(music: 0, songDrums: 0, chart: 1, mine: 0)
        if model.audio.play(AudioEngine.Tracks(chart: file), from: 0, loop: 0...(len * p), rate: 1, atHost: renderAt) {
            scheduled = (run.firstBeat, bpm)
        }
    }

    /// Where the loop is, for the cursor on the chart: seconds into the loop on a timeline whose beat 0 is the loop's
    /// first bar (see `cursorBeats`); before the count-in ends it's negative (no cursor).
    func cursorClock() -> NotationView.Clock {
        guard phase == .playing, let model, let run = model.exercise, let last = model.beats.last, loopQuarters > 0 else {
            return .init(pos: 0, playing: false, speed: 1, loop: nil, visible: false)
        }
        let p = 60 / last.bpm
        let nowBeat = Double(last.beat) + (HostClock.now() - last.host) / p
        let since = nowBeat - Double(run.startBeat(ofPass: 0))
        let inLoop = since < 0 ? since : since.truncatingRemainder(dividingBy: loopQuarters)
        return .init(pos: inLoop * p, playing: since >= 0, speed: 1, loop: 0...(loopQuarters * p), visible: since >= 0)
    }

    /// beat times for the cursor: the loop's first beat at 0 s, at the current tempo
    var cursorBeats: [Double] {
        let p = 60 / max(1, bpm), q0 = loopStart
        return (0...Int(q0 + max(loopQuarters, 4)) + 2).map { (Double($0) - q0) * p }
    }

    private func finish() {
        timer?.invalidate()
        phase = .review
        save(ended: true)
        publish()
    }

    private func save(ended: Bool) {
        guard var s = try? folder.load() else { return }
        s.sessions.removeAll { $0.startedAt == startedAt }
        s.sessions.append(Space.Session(day: day.day, startedAt: startedAt, endedAt: ended ? Date() : nil, blocks: results,
                                        note: note.isEmpty ? nil : note))
        try? folder.save(s)
    }

    /// Done with the review: the note is kept, and the agent reviews the session and adjusts the coming days.
    func close() {
        save(ended: true)
        model?.session = nil
        model?.refreshSpaces()
        if !results.isEmpty {
            model?.askAgent("I just finished day \(day.day) of this space\(note.isEmpty ? "" : " — my note: \(note)"). Review the session (localdrum space show current), write the review into journal.md, adjust the coming days if it helps (localdrum space plan), and update my profile if it shows something new.", in: folder.url)
        }
    }

    /// for the iPad: the block under way
    var stageBlock: Stage.Block? {
        guard phase == .playing, let b = block else { return nil }
        return Stage.Block(title: b.title, index: index, count: day.blocks.count, bpm: bpm, targetBpm: b.targetBpm, remaining: remaining,
                           loops: loops, cleanLoops: cleanLoops, last: lastLoop, focus: b.focus)
    }

    private func publish() {
        model?.agentLink.publish(AppContext(page: phase == .review ? "space" : "session", song: block?.chart, take: take,
                                            space: folder.name, day: day.day, block: phase == .playing ? block?.id : nil))
    }
}
