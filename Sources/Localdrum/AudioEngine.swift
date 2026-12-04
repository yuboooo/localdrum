import AVFoundation
import AudioToolbox
import Synchronization

/// A metronome beat leaving the engine. `host` = mach host time (s) at which its first sample reaches the output
/// device (before the user's own output-latency correction).
struct EngineBeat: Sendable {
    var host: Double
    var beat: Int
    var bpm: Double
    var audible: Bool
}

/// Sample-accurate metronome + optional kit sounds.
///
/// The click is synthesised inside an `AVAudioSourceNode` render block, counting samples, so beats never drift and
/// each beat's exact output time is known (render timestamp host time + frame offset + device latency). The same
/// mach host clock stamps incoming MIDI, which is what makes millisecond scoring possible. Pattern: Apple's
/// HelloMetronome sample, rewritten for AVAudioEngine.
final class AudioEngine: @unchecked Sendable {
    struct Click: Sendable {
        var running = false
        var bpm = 90.0
        var beatsPerBar = 4
        var accent = true
        var volume = 0.7
        var trainerOn = false
        var trainerStep = 5.0
        var trainerBars = 4
        var trainerMax = 160.0
        var gapOn = false
        var gapPlay = 2
        var gapMute = 2
        // render state
        var nextBeatSample = -1.0
        var beat = 0
        var voicePos = -1          // samples into the current click sound, -1 = silent
        var voiceFreq = 1000.0
        var voiceAmp = 0.0
        var pending: [EngineBeat] = []
    }

    private let engine = AVAudioEngine()
    private let sampler = AVAudioUnitSampler()
    /// the song's recording, for playing the chart along with it (speed changes keep the pitch)
    private let songPlayer = AVAudioPlayerNode()
    /// the chart rendered to audio, played sample-locked with the recording (same start, same speed change)
    private let drumPlayer = AVAudioPlayerNode()
    /// the song split in two: its music without drums, and its drums
    private let musicPlayer = AVAudioPlayerNode()
    private let songDrumsPlayer = AVAudioPlayerNode()
    /// your own take, rendered
    private let minePlayer = AVAudioPlayerNode()
    private let songMix = AVAudioMixerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var songFormat: AVAudioFormat?
    private var source: AVAudioSourceNode!
    /// Mutex is non-copyable, so it lives in a box the render block can capture
    final class Box: Sendable { let m = Mutex(Click()) }
    private let box = Box()
    private(set) var sampleRate = 48_000.0
    /// device output latency in seconds (hardware + safety offset)
    private(set) var deviceLatency = 0.0
    private let soundsOn = Atomic<Bool>(false)

    init() {
        let format = engine.outputNode.outputFormat(forBus: 0)
        sampleRate = format.sampleRate > 0 ? format.sampleRate : 48_000
        let sr = sampleRate
        let mono = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
        let clickLength = Int(0.045 * sr)
        source = AVAudioSourceNode(format: mono) { [box] _, timestamp, frameCount, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let ts = timestamp.pointee
            let hostBase = ts.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: ts.mHostTime) : HostClock.now()
            box.m.withLock { s in
                for f in 0..<Int(frameCount) {
                    let sample = ts.mSampleTime + Double(f)
                    if s.running {
                        if s.nextBeatSample < 0 { s.nextBeatSample = sample + 0.12 * sr }   // small lead-in
                        if sample >= s.nextBeatSample {
                            let bar = s.beat / max(1, s.beatsPerBar)
                            let audible = !s.gapOn || bar % max(1, s.gapPlay + s.gapMute) < s.gapPlay
                            let isOne = s.beat % max(1, s.beatsPerBar) == 0
                            if audible {
                                s.voicePos = 0
                                s.voiceFreq = isOne && s.accent ? 1760 : 1175
                                s.voiceAmp = s.volume * (isOne && s.accent ? 1.0 : 0.7)
                            }
                            s.pending.append(EngineBeat(host: hostBase + Double(f) / sr, beat: s.beat, bpm: s.bpm, audible: audible))
                            if s.pending.count > 256 { s.pending.removeFirst(s.pending.count - 256) }
                            s.beat += 1
                            if s.trainerOn && s.beat % max(1, s.beatsPerBar * s.trainerBars) == 0 {
                                s.bpm = min(s.trainerMax, s.bpm + s.trainerStep)
                            }
                            s.nextBeatSample += 60.0 / s.bpm * sr
                        }
                    }
                    var v: Float = 0
                    if s.voicePos >= 0 {
                        let t = Double(s.voicePos) / sr
                        let env = exp(-t * 90) * min(1, Double(s.voicePos) / 24)        // 0.5 ms attack, fast decay
                        v = Float(sin(2 * .pi * s.voiceFreq * t) * env * s.voiceAmp)
                        s.voicePos += 1
                        if s.voicePos >= clickLength { s.voicePos = -1 }
                    }
                    out[f] = v
                }
            }
            for b in buffers.dropFirst() {              // copy to any further channels
                if let d = b.mData { memcpy(d, out, Int(frameCount) * MemoryLayout<Float>.size) }
            }
            return noErr
        }
        engine.attach(source)
        engine.attach(sampler)
        engine.attach(songPlayer)
        engine.attach(drumPlayer)
        engine.attach(musicPlayer)
        engine.attach(songDrumsPlayer)
        engine.attach(minePlayer)
        engine.attach(songMix)
        engine.attach(timePitch)
        engine.connect(songMix, to: timePitch, format: nil)
        engine.connect(timePitch, to: engine.mainMixerNode, format: nil)
        engine.connect(source, to: engine.mainMixerNode, format: mono)
        engine.connect(sampler, to: engine.mainMixerNode, format: nil)
        loadDrumSounds()
        start()
    }

    /// The General MIDI drum kit that ships with macOS (no extra download, no licence to carry).
    private func loadDrumSounds() {
        let dls = URL(filePath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
        try? sampler.loadSoundBankInstrument(at: dls, program: 0, bankMSB: UInt8(kAUSampler_DefaultPercussionBankMSB),
                                             bankLSB: UInt8(kAUSampler_DefaultBankLSB))
    }

    func start() {
        engine.prepare()
        do { try engine.start() } catch { NSLog("localdrum: audio engine failed to start: \(error)") }
        let out = engine.outputNode
        deviceLatency = out.presentationLatency
    }

    /// Re-start after the output device changed (headphones plugged in etc.).
    func restartIfNeeded() {
        if !engine.isRunning { start() }
        deviceLatency = engine.outputNode.presentationLatency
    }

    var configurationChanges: NotificationCenter.Notifications {
        NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange, object: engine)
    }

    // MARK: metronome

    func configure(_ apply: @Sendable (inout Click) -> Void) { box.m.withLock { apply(&$0) } }

    func startClick() {
        box.m.withLock { s in
            s.running = true
            s.nextBeatSample = -1
            s.beat = 0
            s.pending.removeAll()
        }
    }

    func stopClick() { box.m.withLock { $0.running = false } }

    var isClicking: Bool { box.m.withLock { $0.running } }
    var currentBPM: Double { box.m.withLock { $0.bpm } }

    /// Beats rendered since the last call.
    func drainBeats() -> [EngineBeat] {
        box.m.withLock { s in
            defer { s.pending.removeAll(keepingCapacity: true) }
            return s.pending
        }
    }

    // MARK: kit sounds

    var playsKitSounds: Bool {
        get { soundsOn.load(ordering: .relaxed) }
        set { soundsOn.store(newValue, ordering: .relaxed) }
    }

    /// Called straight from the MIDI thread for the lowest latency.
    func playNote(_ note: UInt8, velocity: UInt8) {
        guard soundsOn.load(ordering: .relaxed) else { return }
        sampler.startNote(note, withVelocity: velocity, onChannel: 9)
    }

    // MARK: song recording

    struct Tracks {
        /// the whole song (used when it hasn't been split)
        var song: URL?
        /// the song without its drums, and its drums (when split)
        var music: URL?
        var songDrums: URL?
        /// the chart rendered to audio
        var chart: URL?
        /// your take rendered to audio
        var mine: URL?
    }

    /// Play the tracks from `from` seconds at `rate` (0.5…1), all starting at host time `atHost` on the same timeline —
    /// together to the sample, whatever the output device. With `loop`, play on to its end, then repeat it seamlessly.
    func play(_ tracks: Tracks, from: Double, loop: ClosedRange<Double>? = nil, rate: Double, atHost: Double) -> Bool {
        let nodes = [songPlayer, musicPlayer, songDrumsPlayer, drumPlayer, minePlayer]
        stopSong()
        timePitch.rate = Float(rate)
        var started: [AVAudioPlayerNode] = []
        for (node, u) in zip(nodes, [tracks.song, tracks.music, tracks.songDrums, tracks.chart, tracks.mine]) {
            guard let u else { continue }
            guard let file = try? AVAudioFile(forReading: u) else { NSLog("localdrum: can't open \(u.lastPathComponent)"); continue }
            let fmt = file.processingFormat
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: songMix, format: fmt)
            func frame(_ t: Double) -> AVAudioFramePosition { min(file.length, max(0, AVAudioFramePosition(t * fmt.sampleRate))) }
            let first = frame(from), end = loop.map { frame($0.upperBound) } ?? file.length
            guard first < end else { NSLog("localdrum: nothing to play in \(u.lastPathComponent) from \(from)"); continue }
            node.scheduleSegment(file, startingFrame: first, frameCount: AVAudioFrameCount(end - first), at: nil)
            if let loop {
                let a = frame(loop.lowerBound), b = frame(loop.upperBound)
                if b > a { for _ in 0..<200 { node.scheduleSegment(file, startingFrame: a, frameCount: AVAudioFrameCount(b - a), at: nil) } }
            }
            started.append(node)
        }
        guard !started.isEmpty else { return false }
        if !engine.isRunning { start() }
        guard engine.isRunning else { return false }
        // only players that are connected and have something scheduled: play() on an unconnected player raises an
        // Objective-C exception, which Swift can't recover from
        let when = AVAudioTime(hostTime: HostClock.ticks(atHost))
        started.forEach { $0.play(at: when) }
        playing = started
        return true
    }

    private var playing: [AVAudioPlayerNode] = []

    func stopSong() {
        playing.forEach { $0.stop() }
        playing = []
    }

    /// Volumes: the song's music (without drums), the song's drums, the chart's drums. An unsplit song plays at the
    /// louder of its two parts.
    func setMix(music: Float, songDrums: Float, chart: Float, mine: Float = 1) {
        musicPlayer.volume = music
        songDrumsPlayer.volume = songDrums
        songPlayer.volume = max(music, songDrums)
        drumPlayer.volume = chart
        minePlayer.volume = mine
    }

    /// Total output latency of the default output device (s): device + safety offset + stream + buffer — what the
    /// system reports, including Bluetooth codec delay where the driver states it.
    var outputLatency: Double {
        var dev = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return deviceLatency }
        func u32(_ sel: AudioObjectPropertySelector, _ obj: AudioObjectID) -> UInt32 {
            var v: UInt32 = 0
            var sz = UInt32(MemoryLayout<UInt32>.size)
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(obj, &a, 0, nil, &sz, &v) == noErr ? v : 0
        }
        var rate: Float64 = 0
        size = UInt32(MemoryLayout<Float64>.size)
        addr.mSelector = kAudioDevicePropertyNominalSampleRate
        AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &rate)
        guard rate > 0 else { return deviceLatency }
        var streams = [AudioObjectID](repeating: 0, count: 8)
        size = UInt32(MemoryLayout<AudioObjectID>.size * 8)
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                          mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &streams)
        let streamLatency = streams.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).first.map { u32(kAudioStreamPropertyLatency, $0) } ?? 0
        let frames = u32(kAudioDevicePropertyLatency, dev) + u32(kAudioDevicePropertySafetyOffset, dev) + streamLatency
            + u32(kAudioDevicePropertyBufferFrameSize, dev)
        return max(deviceLatency, Double(frames) / rate)
    }



    /// A short test hit (e.g. to check the output device).
    func preview(note: UInt8, velocity: UInt8 = 100) { sampler.startNote(note, withVelocity: velocity, onChannel: 9) }
}
