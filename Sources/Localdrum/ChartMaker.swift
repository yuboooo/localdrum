import AVFoundation
import Foundation
import LocaldrumKit
import Observation
import UserNotifications

/// Makes a song's chart from a recording of the whole song.
///
/// While the song plays in the music app, its sound is recorded (stereo, placed by song position — skipping
/// around is fine, the parts are put together). An unfinished recording is kept in the song folder and continued
/// the next time the song plays. When the whole song has been heard, the recording is saved
/// (`recording.m4a`, lossless) and the chart maker (transcriber/, a separate Python process) charts it in one go.
@MainActor @Observable
final class ChartMaker {
    enum Phase: Equatable {
        case idle
        /// recording the song as it plays
        case listening
        case paused
        /// the recording is complete; the chart is being made from it
        case making
        case needsSetup
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var songID: String?
    private(set) var folder: SongFolder?
    /// share of the song recorded (while listening)
    private(set) var progress = 0.0
    /// what the chart maker is doing right now ("Separating the drums", …)
    private(set) var working: String?
    /// set when a song's chart was finished; the UI shows it once
    var finished: SongFolder?
    private(set) var lastError: String?
    /// the hit finder in use: "adtof" (best) or "nmf" (built in)
    private(set) var engine: String?
    /// bumped when a song's data changed (song views reload)
    private(set) var revision = 0
    /// keep recordings after charting (Settings › Charts)
    var keepRecordings = true

    @ObservationIgnored private let tap = AppAudioTap()
    @ObservationIgnored private var worker: Worker?
    @ObservationIgnored private var rec: Recording?
    @ObservationIgnored private var notifyAsked = false
    @ObservationIgnored private var lastAttempt = 0.0
    @ObservationIgnored private var lastSave = 0.0
    /// blocks waiting for the next position reading, and the last reading
    @ObservationIgnored private var held: [AppAudioTap.Block] = []
    @ObservationIgnored private var lastReading: NowPlaying.Track?

    /// The song being recorded: interleaved stereo over the whole song, and which parts have been heard.
    struct Recording {
        var rate: Double
        var duration: Double
        var samples: [Float]
        var covered: AudioChart
        /// song time where the last block ended (to continue seamlessly despite position jitter)
        var writeEnd: Double?

        init(rate: Double, duration: Double) {
            self.rate = rate
            self.duration = duration
            samples = [Float](repeating: 0, count: Int(duration * rate) * 2 + 2)
            covered = AudioChart(duration: duration)
        }

        /// a new stretch after a jump, held until there is enough of it (2 s) to line up with what's recorded
        var pending: (start: Double, samples: [Float])?

        /// Add samples that the music app places at song time `pos`.
        mutating func feed(_ block: [Float], at pos: Double) {
            if var p = pending {
                p.samples += block
                pending = p
                if Double(p.samples.count / 2) / rate >= 2 { placePending() }
                return
            }
            if let we = writeEnd, abs(we - pos) < 0.75 {
                write(block, at: we)                          // continuing: samples simply follow each other
            } else if covered.isCovered(pos) || covered.isCovered(pos + 1.5) {
                pending = (pos, block)                         // a jump into recorded audio: line it up first
                writeEnd = nil
            } else {
                write(block, at: pos)                          // new ground: nothing to line up with
            }
        }

        /// Place a held stretch where its waveform matches the recording (to the sample), or where the app said.
        mutating func placePending() {
            guard let p = pending else { return }
            pending = nil
            let maxLag = Int(0.12 * rate)
            let start = Int((p.start * rate).rounded()) - maxLag
            let frames = p.samples.count / 2
            var at = p.start
            if start >= 0, (start + frames + 2 * maxLag) * 2 <= samples.count {
                let mono = { (x: ArraySlice<Float>) -> [Float] in stride(from: x.startIndex, to: x.endIndex - 1, by: 2).map { (x[$0] + x[$0 + 1]) / 2 } }
                let existing = mono(samples[(start * 2)..<((start + frames + 2 * maxLag) * 2)])
                if let m = SeamAligner.align(existing: existing, new: mono(p.samples[...]), maxLag: maxLag), m.score > 0.6 {
                    at = p.start + Double(m.lag) / rate
                }
            }
            write(p.samples, at: at)
        }

        mutating func write(_ block: [Float], at t: Double) {
            let start = max(0, Int((t * rate).rounded())) * 2
            let n = min(block.count, samples.count - start)
            guard n > 0 else { return }
            samples.replaceSubrange(start..<(start + n), with: block[0..<n])
            let end = t + Double(n / 2) / rate
            covered.add(from: max(0, t), to: min(duration, end), notes: [], method: nil, seam: 0.02)    // exact: no gap counts
            writeEnd = end
        }
    }

    // MARK: setup

    static var pythonURL: URL {
        if let p = ProcessInfo.processInfo.environment["LOCALDRUM_TRANSCRIBER_ENV"], !p.isEmpty {
            return URL(filePath: p).appending(path: "bin/python")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share/localdrum/transcriber/bin/python")
    }

    static var scriptURL: URL? {
        if let p = ProcessInfo.processInfo.environment["LOCALDRUM_TRANSCRIBER_SCRIPT"], !p.isEmpty { return URL(filePath: p) }
        return Bundle.main.resourceURL?.appending(path: "transcriber/localdrum_transcribe.py")
    }

    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: pythonURL.path) && scriptURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }

    // MARK: listening

    var isListening: Bool { phase == .listening || phase == .paused }

    /// Start (or continue) recording the song that is playing, to chart it.
    func start(track: NowPlaying.Track) {
        guard Self.isInstalled else { phase = .needsSetup; return }
        lastAttempt = HostClock.now()
        let ref = SongRef(id: track.id, title: track.title, artist: track.artist, duration: track.duration)
        guard let f = try? SongLibrary.folder(for: ref) else { return }
        if songID != track.id { stop() }
        songID = track.id
        folder = f
        if (f.currentChart() != nil && !hasPartial(f)) || phase == .making { return }
        // a complete recording already there (e.g. charting failed last time): chart it
        if FileManager.default.fileExists(atPath: f.recordingFile.path), rec == nil {
            makeChart(from: f.recordingFile, folder: f, duration: track.duration)
            return
        }
        do {
            try tap.start(bundlePrefix: NowPlaying.spotifyBundleID)
            if rec == nil { rec = loadPartial(f, duration: track.duration) ?? Recording(rate: tap.sampleRate, duration: track.duration) }
            phase = track.playing ? .listening : .paused
            progress = min(rec?.covered.progress ?? 0, 0.99)
            ensureWorker()
            askToNotify()
        } catch {
            phase = .failed("\(error)")
        }
    }

    /// Stop recording; what was recorded is kept for next time.
    func stop() {
        tap.stop()
        rec?.placePending()
        held = []
        lastReading = nil
        savePartial()
        rec = nil
        if isListening { phase = .idle }
    }

    /// Called a few times a second with what the music app reports.
    func tick(track: NowPlaying.Track?) {
        if case .failed = phase, let track, track.id == songID, track.playing, HostClock.now() - lastAttempt > 3 {
            start(track: track)
        }
        guard isListening else { return }
        guard let track, track.id == songID else {
            // the song played to its end and the app moved on: that end is the song's end
            if let r = rec, let folder, endedNaturally(r, last: lastReading) { finishRecording(folder); return }
            stop(); return                                                 // another song: stop, keep what we have
        }
        let blocks = held + tap.drain()
        held = []
        let prev = lastReading
        lastReading = track
        guard track.playing else {
            if let r = rec, let folder, endedNaturally(r, last: prev) { finishRecording(folder); return }
            if phase != .paused { phase = .paused; rec?.placePending(); savePartial() }
            rec?.writeEnd = nil
            return
        }
        phase = .listening
        guard var r = rec else { return }
        let rate = tap.effectiveRate
        if abs(rate - r.rate) > 1, r.covered.progress < 0.02 { r = Recording(rate: rate, duration: r.duration) }  // rate settled
        // did the song jump between the last reading and this one?
        let jumped = prev.map { $0.playing && abs(track.position - $0.position(at: track.host)) > 0.3 } ?? false
        for b in blocks {
            // a block is placed only once a reading after it confirms where the song was (≤ 0.1 s later)
            if b.host > track.host { held.append(b); continue }
            // around a jump it's unclear which side a block belongs to: leave it out (≤ 0.1 s, filled on a later play)
            if jumped, let p = prev, b.host > p.host { continue }
            let pos = (jumped ? prev! : track).position(at: b.host)
            guard pos >= 0, pos < r.duration else { continue }
            r.feed(b.samples, at: pos)
        }
        rec = r
        progress = min(r.covered.progress, 0.99)                        // 100% only when it's really done
        if HostClock.now() - lastSave > 20 { savePartial() }
        // done only when the whole song is there, start to end, without a gap
        if Self.isDone(r, position: track.position(at: HostClock.now())), let folder { finishRecording(folder) }
    }

    /// The whole song is recorded: no gap anywhere — except that the music app's length can run up to about a second
    /// past the audio it plays, so once playback has reached the very end, a missing last second doesn't count.
    static func isDone(_ r: Recording, position: Double?) -> Bool {
        let gaps = r.covered.gaps()
        if gaps.isEmpty { return true }
        guard let position, gaps.count == 1, gaps[0].lowerBound >= r.duration - 1.2, position >= r.duration - 0.3 else { return false }
        return true
    }

    /// The song was played up to its end without a gap, and then the app stopped or went on to the next song. The
    /// app's reported length can run a little past the audio it plays, so what arrived up to there is the whole song.
    private func endedNaturally(_ r: Recording, last: NowPlaying.Track?) -> Bool {
        guard let last, last.playing, let we = r.writeEnd else { return false }
        return last.position(at: HostClock.now()) >= r.duration - 1.5 && we >= r.duration - 2.5 && r.covered.coversWithoutGaps(to: we)
    }

    func hasPartial(_ f: SongFolder) -> Bool { FileManager.default.fileExists(atPath: partialCoverage(f).path) }

    /// What is missing of a song's unfinished recording (song seconds), or nil when there is none.
    func missing(_ f: SongFolder) -> [ClosedRange<Double>]? {
        if songID == (try? f.song().id), let r = rec { return r.covered.gaps() }
        guard let data = try? Data(contentsOf: partialCoverage(f)), let cov = try? JSONDecoder().decode([[Double]].self, from: data),
              let d = try? f.song().duration else { return nil }
        var a = AudioChart(duration: d)
        a.covered = cov
        return a.gaps()
    }

    /// Open a finished recording again to record what it is missing: digital silence at its end (or a stretch of it
    /// inside, half a second or more) is taken as not recorded. The recording becomes an unfinished one; the old
    /// file is kept in `_legacy/`. Playing those parts of the song fills them in; then the song is charted again.
    /// Returns the missing stretches (empty: nothing seems missing — record it again from the start instead).
    @discardableResult
    func reopenRecording(_ f: SongFolder, fromScratch: Bool = false) -> [ClosedRange<Double>] {
        guard let song = try? f.song(), let file = try? AVAudioFile(forReading: f.recordingFile),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buf)) != nil, let ch = buf.floatChannelData else { return [] }
        let rate = file.processingFormat.sampleRate
        var r = Recording(rate: rate, duration: song.duration)
        let n = min(Int(buf.frameLength), r.samples.count / 2)
        let right = buf.format.channelCount > 1 ? 1 : 0
        var ranges: [[Double]] = []
        if !fromScratch {
            for i in 0..<n { r.samples[2 * i] = ch[0][i]; r.samples[2 * i + 1] = ch[right][i] }
            // runs of exact zeros ≥ 0.5 s (or at the very end, any length over 20 ms) are holes
            var start = 0, i = 0
            let minRun = Int(0.5 * rate)
            while i < n {
                if ch[0][i] == 0 && ch[right][i] == 0 {
                    var j = i
                    while j < n && ch[0][j] == 0 && ch[right][j] == 0 { j += 1 }
                    if j - i >= minRun || (j >= n && j - i > Int(0.02 * rate)) {
                        if i > start { ranges.append([Double(start) / rate, Double(i) / rate]) }
                        start = j
                    }
                    i = j
                } else { i += 1 }
            }
            if n > start { ranges.append([Double(start) / rate, Double(n) / rate]) }
        }
        r.covered.covered = ranges
        let gaps = r.covered.gaps()
        guard fromScratch || !gaps.isEmpty else { return [] }
        // keep the old recording
        let legacy = f.url.appending(path: "_legacy")
        try? FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        try? FileManager.default.moveItem(at: f.recordingFile, to: legacy.appending(path: "recording-\(stamp).m4a"))
        if Self.write(r.samples, rate: rate, to: partialFile(f), lossless: true) {
            try? JSONEncoder().encode(ranges).write(to: partialCoverage(f))
        }
        revision += 1
        return gaps
    }

    /// Chart the song again from its complete recording: the result is a new version, used once the player picks it.
    func remake(_ f: SongFolder) {
        guard Self.isInstalled else { phase = .needsSetup; return }
        guard phase != .making, FileManager.default.fileExists(atPath: f.recordingFile.path), let song = try? f.song() else { return }
        folder = f
        songID = song.id
        makeChart(from: f.recordingFile, folder: f, duration: song.duration)
    }

    // MARK: recording files

    private func partialFile(_ f: SongFolder) -> URL { f.url.appending(path: "recording-partial.caf") }
    private func partialCoverage(_ f: SongFolder) -> URL { f.url.appending(path: "recording-partial.json") }

    private func savePartial() {
        guard let r = rec, let folder, r.covered.progress > 0, !Self.isDone(r, position: nil) else { return }
        lastSave = HostClock.now()
        if Self.write(r.samples, rate: r.rate, to: partialFile(folder), lossless: true) {
            try? JSONEncoder().encode(r.covered.covered).write(to: partialCoverage(folder))
        }
    }

    private func loadPartial(_ f: SongFolder, duration: Double) -> Recording? {
        guard let data = try? Data(contentsOf: partialCoverage(f)), let cov = try? JSONDecoder().decode([[Double]].self, from: data),
              let file = try? AVAudioFile(forReading: partialFile(f)),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buf)) != nil, let ch = buf.floatChannelData else { return nil }
        var r = Recording(rate: file.processingFormat.sampleRate, duration: duration)
        let n = min(Int(buf.frameLength), r.samples.count / 2)
        let right = buf.format.channelCount > 1 ? 1 : 0
        for i in 0..<n { r.samples[2 * i] = ch[0][i]; r.samples[2 * i + 1] = ch[right][i] }
        r.covered.covered = cov
        return r
    }

    private func finishRecording(_ folder: SongFolder) {
        tap.stop()
        guard let r = rec else { return }
        rec = nil
        let url = folder.recordingFile
        guard Self.write(r.samples, rate: r.rate, to: url, lossless: true) else { phase = .failed("Couldn't save the recording"); return }
        try? FileManager.default.removeItem(at: partialFile(folder))
        try? FileManager.default.removeItem(at: partialCoverage(folder))
        makeChart(from: url, folder: folder, duration: r.duration)
    }

    /// Chart a complete recording of the song (or an imported audio file) in one go.
    private func makeChart(from audio: URL, folder: SongFolder, duration: Double, keepAudio: Bool = true) {
        ensureWorker()
        guard let worker, let song = try? folder.song() else { return }
        phase = .making
        working = "Getting ready"
        // the chart maker reads WAV: a temporary copy, deleted afterwards
        let wav = FileManager.default.temporaryDirectory.appending(path: "localdrum-\(UUID().uuidString).wav")
        guard Self.convertToWAV(audio, wav) else { phase = .failed("Couldn't read the recording"); return }
        worker.submit(.init(audio: wav, out: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json"),
                            offset: 0, keep: (0, duration), folder: folder, songID: song.id,
                            stems: FileManager.default.temporaryDirectory.appending(path: "localdrum-stems-\(UUID().uuidString)")))
        revision += 1
    }

    /// Split a song that was charted before tracks were kept: its drums, and the music without them.
    private(set) var separating: String?
    func separateTracks(_ folder: SongFolder) {
        guard Self.isInstalled, !folder.hasStems, separating == nil, phase != .making,
              FileManager.default.fileExists(atPath: folder.recordingFile.path), let song = try? folder.song() else { return }
        ensureWorker()
        let wav = FileManager.default.temporaryDirectory.appending(path: "localdrum-\(UUID().uuidString).wav")
        guard Self.convertToWAV(folder.recordingFile, wav) else { return }
        separating = song.id
        worker?.submit(.init(audio: wav, out: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json"),
                             offset: 0, keep: (0, song.duration), folder: folder, songID: song.id,
                             stems: FileManager.default.temporaryDirectory.appending(path: "localdrum-stems-\(UUID().uuidString)"),
                             stemsOnly: true))
    }

    /// Keep the separated tracks (lossless) in the song folder.
    private func keepStems(_ job: Worker.Job) {
        guard let dir = job.stems else { return }
        defer { try? FileManager.default.removeItem(at: dir) }
        guard keepRecordings else { return }
        _ = Self.convert(dir.appending(path: "drums.wav"), job.folder.drumsStemFile, lossless: true)
        _ = Self.convert(dir.appending(path: "music.wav"), job.folder.musicStemFile, lossless: true)
    }

    /// Analyse an audio file of the song (it must start where the song starts); it is kept as the recording.
    func analyseFile(_ url: URL, for folder: SongFolder) {
        guard Self.isInstalled else { phase = .needsSetup; return }
        guard let song = try? folder.song() else { return }
        self.folder = folder
        songID = song.id
        let dest = folder.recordingFile
        try? FileManager.default.removeItem(at: dest)
        guard Self.convert(url, dest, lossless: true) else { phase = .failed("Couldn't read that audio file"); return }
        let dur = (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? song.duration
        makeChart(from: dest, folder: folder, duration: dur)
    }

    // MARK: chart maker process

    private func ensureWorker() {
        guard worker == nil, let script = Self.scriptURL else { return }
        let w = Worker(python: Self.pythonURL, script: script)
        w.onEvent = { [weak self] e in Task { @MainActor in self?.handle(e) } }
        w.start()
        worker = w
    }

    private func handle(_ e: Worker.Event) {
        switch e {
        case let .progress(_, stage): working = separating != nil ? "Separating the tracks" : stage
        case let .engine(e): engine = e
        case let .done(job):
            working = nil
            keepStems(job)
            if job.stemsOnly {
                try? FileManager.default.removeItem(at: job.out)
                try? FileManager.default.removeItem(at: job.audio)
                separating = nil
                revision += 1
                return
            }
            let notes = Self.readNotes(job.out)
            try? FileManager.default.removeItem(at: job.out)
            try? FileManager.default.removeItem(at: job.audio)          // the temporary WAV
            if !keepRecordings { try? FileManager.default.removeItem(at: job.folder.recordingFile) }
            lastError = nil
            if let notes, job.folder.currentChart() != nil {
                // a song that has a chart: the new one is another version, to compare and pick
                if let r = try? SongLibrary.remakeChart(notes: notes.notes, method: notes.method, in: job.folder) {
                    // the recording (and its split tracks) sat off the song's timeline by the same lag: move them,
                    // so the music and the chart play together again
                    if abs(r.lag) >= 0.005 {
                        let f = job.folder
                        for url in [f.recordingFile, f.drumsStemFile, f.musicStemFile] where FileManager.default.fileExists(atPath: url.path) {
                            _ = Self.shift(url, by: r.lag)
                        }
                    }
                    finished = job.folder
                    notifyFinished(job.folder)
                }
            } else if let notes, (try? SongLibrary.addAudio(from: job.keep.0, to: job.keep.1, notes: notes.notes, method: notes.method,
                                                              in: job.folder)) == true {
                finished = job.folder
                notifyFinished(job.folder)
            }
            if phase == .making { phase = .idle }
            revision += 1
        case let .failed(job, message):
            working = nil
            if let job {
                try? FileManager.default.removeItem(at: job.audio)
                if let d = job.stems { try? FileManager.default.removeItem(at: d) }
                if job.stemsOnly { separating = nil; lastError = message; return }
            }
            phase = .failed(message)
            revision += 1
        case .exited:
            worker = nil
            working = nil
        }
    }

    // MARK: helpers

    /// Interleaved stereo → audio file (lossless ALAC in .m4a/.caf, or float WAV).
    static func write(_ s: [Float], rate: Double, to url: URL, lossless: Bool) -> Bool {
        let frames = s.count / 2
        guard frames > 0, let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)), let ch = buf.floatChannelData
        else { return false }
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { ch[0][i] = s[2 * i]; ch[1][i] = s[2 * i + 1] }
        let settings: [String: Any] = lossless
            ? [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24]
            : fmt.settings
        try? FileManager.default.removeItem(at: url)
        guard let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { return false }
        do { try file.write(from: buf) } catch { return false }
        file.close()
        return true
    }

    /// Move an audio file on its timeline: `lag` > 0 drops its first `lag` seconds (it was late), < 0 puts silence
    /// before it; the length stays. Written lossless, in place.
    static func shift(_ url: URL, by lag: Double) -> Bool {
        guard let f = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: buf)) != nil, let ch = buf.floatChannelData else { return false }
        let n = Int(buf.frameLength), rate = f.processingFormat.sampleRate
        let d = Int((lag * rate).rounded())
        let right = buf.format.channelCount > 1 ? 1 : 0
        var out = [Float](repeating: 0, count: n * 2)
        for i in 0..<n {
            let j = i + d
            guard j >= 0, j < n else { continue }
            out[2 * i] = ch[0][j]; out[2 * i + 1] = ch[right][j]
        }
        let tmp = url.deletingLastPathComponent().appending(path: ".shift-\(UUID().uuidString).m4a")
        guard write(out, rate: rate, to: tmp, lossless: true) else { return false }
        return (try? FileManager.default.replaceItemAt(url, withItemAt: tmp)) != nil
    }

    /// Any audio file → float WAV (for the chart maker).
    static func convertToWAV(_ src: URL, _ dst: URL) -> Bool { convert(src, dst, lossless: false) }

    /// Any audio file → float WAV, or lossless ALAC (.m4a) for keeping.
    static func convert(_ src: URL, _ dst: URL, lossless: Bool) -> Bool {
        guard let inF = try? AVAudioFile(forReading: src),
              let buf = AVAudioPCMBuffer(pcmFormat: inF.processingFormat, frameCapacity: AVAudioFrameCount(inF.length)),
              (try? inF.read(into: buf)) != nil else { return false }
        let f = inF.processingFormat
        let settings: [String: Any] = lossless
            ? [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: f.sampleRate, AVNumberOfChannelsKey: f.channelCount,
               AVEncoderBitDepthHintKey: 24]
            : f.settings
        try? FileManager.default.removeItem(at: dst)
        guard let out = try? AVAudioFile(forWriting: dst, settings: settings, commonFormat: .pcmFormatFloat32,
                                         interleaved: false) else { return false }
        do { try out.write(from: buf) } catch { return false }
        out.close()
        return true
    }

    static func readNotes(_ url: URL) -> (notes: [AudioNote], method: String?)? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["notes"] as? [[String: Any]] else { return nil }
        let notes = raw.compactMap { n -> AudioNote? in
            guard let t = n["t"] as? Double, let p = (n["piece"] as? String).flatMap(DrumPiece.init(rawValue:)) else { return nil }
            return AudioNote(t: t, piece: p, velocity: n["velocity"] as? Int ?? 90, confidence: n["confidence"] as? Double ?? 0.5,
                             pitch: n["pitch_hz"] as? Double)
        }
        return (notes, obj["method"] as? String)
    }

    private func askToNotify() {
        guard !notifyAsked else { return }
        notifyAsked = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notifyFinished(_ folder: SongFolder) {
        guard let song = try? folder.song() else { return }
        let c = UNMutableNotificationContent()
        c.title = "Automatic draft ready"
        c.body = "\(song.title) — \(song.barCount) bars. Open localdrum to see it and play along."
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "chart-\(song.id)", content: c, trigger: nil))
    }
}

/// The chart maker process (`localdrum_transcribe.py --serve`): one job at a time, the model stays loaded.
final class Worker: @unchecked Sendable {
    struct Job: Sendable {
        var audio: URL
        var out: URL
        var offset: Double
        var keep: (Double, Double)
        var folder: SongFolder
        var songID: String
        var keepAudio = false
        /// where the separated tracks are written (then kept in the song folder)
        var stems: URL?
        var stemsOnly = false
    }
    enum Event: Sendable {
        case progress(Double, String)
        /// which hit finder the chart maker loaded ("adtof" or "nmf")
        case engine(String)
        case done(Job)
        case failed(Job?, String)
        case exited
    }

    var onEvent: (@Sendable (Event) -> Void)?
    private let python: URL, script: URL
    private var process: Process?
    private var input: FileHandle?
    private let lock = NSLock()
    private var jobs: [Job] = []
    private var current: Job?
    private var ready = false
    private var buffer = ""

    init(python: URL, script: URL) {
        self.python = python
        self.script = script
    }

    func start() {
        let p = Process()
        p.executableURL = python
        p.arguments = ["-B", script.path, "--serve"]
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
            self?.received(s)
        }
        p.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let job = self.current
            self.current = nil
            self.lock.unlock()
            if let job { self.onEvent?(.failed(job, "The chart maker stopped unexpectedly.")) }
            self.onEvent?(.exited)
        }
        do { try p.run() } catch { onEvent?(.failed(nil, "Can't start the chart maker: \(error.localizedDescription)")); return }
        process = p
        input = inPipe.fileHandleForWriting
    }

    func submit(_ j: Job) {
        lock.lock()
        jobs.append(j)
        lock.unlock()
        next()
    }

    private func next() {
        lock.lock()
        guard ready, current == nil, !jobs.isEmpty else { lock.unlock(); return }
        let j = jobs.removeFirst()
        current = j
        lock.unlock()
        var obj: [String: Any] = ["audio": j.audio.path, "out": j.out.path, "offset": j.offset, "keep": [j.keep.0, j.keep.1]]
        if let st = j.stems { obj["stems"] = st.path }
        if j.stemsOnly { obj["stems_only"] = true }
        if var d = try? JSONSerialization.data(withJSONObject: obj) {
            d.append(0x0A)
            input?.write(d)
        }
    }

    private func received(_ s: String) {
        lock.lock()
        buffer += s
        var lines = buffer.components(separatedBy: "\n")
        buffer = lines.removeLast()
        lock.unlock()
        for line in lines {
            if line.hasPrefix("READY") {
                lock.lock(); ready = true; lock.unlock()
                onEvent?(.engine(line.split(separator: " ").dropFirst().first.map(String.init) ?? "nmf"))
                next()
            } else if line.hasPrefix("PROGRESS ") {
                let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                if parts.count == 3 { onEvent?(.progress(Double(parts[1]) ?? 0, parts[2])) }
            } else if line.hasPrefix("DONE ") || line.hasPrefix("ERROR ") {
                lock.lock()
                let job = current
                current = nil
                lock.unlock()
                if let job {
                    onEvent?(line.hasPrefix("DONE ") ? .done(job) : .failed(job, String(line.dropFirst(6))))
                }
                next()
            }
        }
    }

    func terminate() { process?.terminate() }
}
