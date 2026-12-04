import AVFoundation
import Accelerate
import LocaldrumKit

/// Renders drum hits with a multi-sampled SFZ kit (offline): every matching region sounds — velocity layer, round
/// robin, and all of the kit's microphones (close, overhead, room) mixed as the kit's author set them — and a
/// closed hi-hat cuts the open one (off_by). Samples are loaded on first use and kept while the app runs.
final class KitSampler: @unchecked Sendable {
    /// The installed kit (scripts/install-drumkit.sh, or Settings › Sound), if any.
    static var installedKit: URL? {
        let base = ProcessInfo.processInfo.environment["LOCALDRUM_KITS"].map { URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share/localdrum/kits")
        let p = base.appending(path: "virtuosity-drums/Programs/02-full-kit.sfz")
        return FileManager.default.fileExists(atPath: p.path) ? p : nil
    }
    static let kitName = "Virtuosity Drums"

    static let shared: KitSampler? = installedKit.flatMap { try? KitSampler(sfz: $0) }

    let sfz: SFZ
    let rate = 44_100.0
    private var cache: [URL: (l: [Float], r: [Float])] = [:]
    /// frames of silence before each sample's attack
    private var leads: [URL: Int] = [:]
    private let lock = NSLock()

    init(sfz url: URL) throws { sfz = try SFZ.load(url) }

    private func sample(_ url: URL) -> (l: [Float], r: [Float])? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[url] { return c }
        guard let f = try? AVAudioFile(forReading: url),
              let inBuf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: inBuf)) != nil else { return nil }
        var buf = inBuf
        if f.processingFormat.sampleRate != rate,
           let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: f.processingFormat.channelCount, interleaved: false),
           let conv = AVAudioConverter(from: f.processingFormat, to: outFmt),
           let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(Double(f.length) * rate / f.processingFormat.sampleRate) + 16) {
            var fed = false
            _ = conv.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .endOfStream; return nil }
                fed = true
                status.pointee = .haveData
                return inBuf
            }
            buf = out
        }
        guard let ch = buf.floatChannelData else { return nil }
        let n = Int(buf.frameLength)
        let l = Array(UnsafeBufferPointer(start: ch[0], count: n))
        let r = buf.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: ch[1], count: n)) : l
        cache[url] = (l, r)
        // where the attack starts: the first frame above 5% of the peak
        var peak: Float = 0
        vDSP_maxmgv(l, 1, &peak, vDSP_Length(n))
        leads[url] = l.firstIndex { abs($0) > peak * 0.05 } ?? 0
        return (l, r)
    }

    private func lead(_ url: URL) -> Int { lock.lock(); defer { lock.unlock() }; return leads[url] ?? 0 }

    /// Hits (song seconds, MIDI note, velocity) → stereo audio file.
    func render(_ hits: [(t: Double, note: Int, velocity: Int)], duration: Double, to url: URL) -> URL? {
        let frames = Int((duration + 3) * rate)
        var L = [Float](repeating: 0, count: frames), R = [Float](repeating: 0, count: frames)
        // the kick gets its own channel (EQ and a beater click, as on a produced kit), mixed in before the drum bus
        var KL = [Float](repeating: 0, count: frames), KR = [Float](repeating: 0, count: frames)
        var counters: [Int: Int] = [:]
        // sounding voices that a later hit may cut (off_by)
        var chokeable: [(offBy: Int, start: Int, end: Int, l: [Float], r: [Float], gain: Float)] = []
        for h in hits.sorted(by: { $0.t < $1.t }) where h.t >= 0 {
            let start = Int(h.t * rate)
            guard start < frames else { continue }
            let c = counters[h.note, default: 0]
            counters[h.note] = c + 1
            // the hi-hat: one key, opened and closed by the pedal (cc4) — an open hat is the hat key with the pedal up
            let open = h.note == 46
            let key = open && sfz.regions.contains(where: { $0.lokey <= 42 && 42 <= $0.hikey && $0.ccHi[4] != nil }) ? 42 : h.note
            let regions = sfz.regions(note: key, velocity: max(1, min(127, h.velocity)), counter: c, cc: [4: open ? 0 : 127])
            // this hit's groups cut voices that are off_by them
            let groups = Set(regions.map(\.group))
            for i in chokeable.indices where groups.contains(chokeable[i].offBy) && chokeable[i].end > start {
                let v = chokeable[i]
                choke(&L, &R, voice: (v.start, v.end, v.l, v.r, v.gain), at: start, over: Int(0.04 * rate))
                chokeable[i].end = start
            }
            // line the hit up on its earliest attack (the close mic): the other mics keep their natural delay
            let loaded = regions.compactMap { r in sample(r.sample).map { (r, $0) } }
            let shift = loaded.map { lead($0.0.sample) }.min() ?? 0
            let at = max(0, start - shift)
            let isKick = h.note == 35 || h.note == 36
            for (reg, s) in loaded {
                let g = Float(SFZ.gain(reg, velocity: h.velocity))
                let n = min(s.l.count, frames - at)
                guard n > 0 else { continue }
                var gg = g
                if isKick {
                    Self.add(s.l, gain: gg, into: &KL, at: at, count: n)
                    Self.add(s.r, gain: gg, into: &KR, at: at, count: n)
                    continue
                }
                s.l.withUnsafeBufferPointer { src in
                    L.withUnsafeMutableBufferPointer { dst in vDSP_vsma(src.baseAddress!, 1, &gg, dst.baseAddress! + at, 1, dst.baseAddress! + at, 1, vDSP_Length(n)) }
                }
                s.r.withUnsafeBufferPointer { src in
                    R.withUnsafeMutableBufferPointer { dst in vDSP_vsma(src.baseAddress!, 1, &gg, dst.baseAddress! + at, 1, dst.baseAddress! + at, 1, vDSP_Length(n)) }
                }
                if let ob = reg.offBy { chokeable.append((ob, at, at + n, s.l, s.r, g)) }
            }
            if isKick, !loaded.isEmpty {
                Self.addClick(&KL, &KR, at: start, velocity: h.velocity, rate: rate)
                Self.addSub(&KL, &KR, at: start, velocity: h.velocity, rate: rate)
            }
            chokeable.removeAll { $0.end <= start }
        }
        // the kick channel: sub weight, less box, the beater's attack — then into the kit
        Self.process(&KL, &KR, rate: rate, eq: Self.kickEQ, compress: false)
        vDSP_vadd(L, 1, KL, 1, &L, 1, vDSP_Length(frames))
        vDSP_vadd(R, 1, KR, 1, &R, 1, vDSP_Length(frames))
        // the drum bus, as a producer would: a little low-end weight and air, gentle glue compression
        Self.process(&L, &R, rate: rate, eq: Self.busEQ, compress: true)
        // headroom: keep the peak under full scale
        var peak: Float = 0
        vDSP_maxmgv(L, 1, &peak, vDSP_Length(frames))
        var pr: Float = 0
        vDSP_maxmgv(R, 1, &pr, vDSP_Length(frames))
        peak = max(peak, pr)
        if peak > 0.95 {
            var k = 0.95 / peak
            vDSP_vsmul(L, 1, &k, &L, 1, vDSP_Length(frames))
            vDSP_vsmul(R, 1, &k, &R, 1, vDSP_Length(frames))
        }
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)), let ch = buf.floatChannelData else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        L.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress!, count: frames) }
        R.withUnsafeBufferPointer { ch[1].update(from: $0.baseAddress!, count: frames) }
        try? FileManager.default.removeItem(at: url)
        guard let file = try? AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate,
                                                                       AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24],
                                          commonFormat: .pcmFormatFloat32, interleaved: false) else { return nil }
        do { try file.write(from: buf) } catch { return nil }
        file.close()
        return url
    }

    struct Band { var type: AVAudioUnitEQFilterType; var hz: Float; var dB: Float; var octaves: Float = 1 }
    /// drum bus: low shelf +3 dB at 70 Hz, −2 dB around 400 Hz, high shelf +2 dB at 9 kHz
    static let busEQ = [Band(type: .lowShelf, hz: 70, dB: 3), Band(type: .parametric, hz: 400, dB: -2, octaves: 1.2),
                        Band(type: .highShelf, hz: 9000, dB: 2)]
    /// kick channel: +4 dB at 50 Hz, −3 dB of the boom at 120 Hz that bass guitars sit on, −4 dB of box at
    /// 350 Hz, +6 dB of beater at 3.5 kHz
    static let kickEQ = [Band(type: .parametric, hz: 50, dB: 4, octaves: 1.2), Band(type: .parametric, hz: 120, dB: -3, octaves: 0.8),
                         Band(type: .parametric, hz: 350, dB: -4, octaves: 1.2), Band(type: .parametric, hz: 3500, dB: 6, octaves: 1.5)]

    static func add(_ src: [Float], gain: Float, into dst: inout [Float], at: Int, count n: Int) {
        var g = gain
        src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in vDSP_vsma(s.baseAddress!, 1, &g, d.baseAddress! + at, 1, d.baseAddress! + at, 1, vDSP_Length(n)) }
        }
    }

    /// A sub layer under the kick (what a sub-kick mic or a producer's sine layer adds: these samples have little
    /// below 60 Hz, where a modern kick's weight is): a sine falling from 75 to 50 Hz, ~200 ms long.
    static func addSub(_ L: inout [Float], _ R: inout [Float], at: Int, velocity: Int, rate: Double) {
        let n = Int(0.25 * rate)
        let v = Float(max(1, min(127, velocity))) / 127
        let level = 0.55 * v * v
        var phase: Float = 0
        for i in 0..<n where at + i < L.count {
            let t = Float(i) / Float(rate)
            let hz = 50 + 25 * exp(-t / 0.03)
            phase += 2 * .pi * hz / Float(rate)
            let env = min(1, t / 0.002) * exp(-t / 0.07)
            let s = sin(phase) * env * level
            L[at + i] += s; R[at + i] += s
        }
    }

    /// The beater's click a close kick mic would catch (these samples have almost none above 2 kHz, so a kick
    /// disappears under bass and guitars): a few milliseconds of a 3 kHz tone and noise, louder for harder hits.
    static func addClick(_ L: inout [Float], _ R: inout [Float], at: Int, velocity: Int, rate: Double) {
        let n = Int(0.012 * rate)
        let v = Float(max(1, min(127, velocity))) / 127
        let level = 0.3 * v * v
        var seed = UInt32(truncatingIfNeeded: at &* 2654435761)
        for i in 0..<n where at + i < L.count {
            let t = Float(i) / Float(rate)
            seed = seed &* 1664525 &+ 1013904223
            let noise = Float(Int32(bitPattern: seed)) / Float(Int32.max)
            let s = (0.7 * sin(2 * .pi * 3000 * t) + 0.3 * noise) * exp(-t / 0.0025) * level
            L[at + i] += s; R[at + i] += s
        }
    }

    /// EQ bands, then (for the bus) a compressor (−20 dB threshold, fast attack, 120 ms release, make-up gain) —
    /// Apple's AUNBandEQ and AUDynamicsProcessor, run offline.
    static func process(_ L: inout [Float], _ R: inout [Float], rate: Double, eq bands: [Band], compress: Bool) {
        let n = L.count
        guard n > 0, let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let inBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)), let ic = inBuf.floatChannelData else { return }
        inBuf.frameLength = AVAudioFrameCount(n)
        L.withUnsafeBufferPointer { ic[0].update(from: $0.baseAddress!, count: n) }
        R.withUnsafeBufferPointer { ic[1].update(from: $0.baseAddress!, count: n) }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let eq = AVAudioUnitEQ(numberOfBands: bands.count)
        for (b, d) in zip(eq.bands, bands) {
            b.filterType = d.type; b.frequency = d.hz; b.gain = d.dB; b.bypass = false
            if d.type == .parametric { b.bandwidth = d.octaves }
        }
        let comp = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        for (n2, v) in [(kDynamicsProcessorParam_Threshold, -20.0), (kDynamicsProcessorParam_HeadRoom, 6.0),
                        (kDynamicsProcessorParam_AttackTime, 0.003), (kDynamicsProcessorParam_ReleaseTime, 0.12),
                        (kDynamicsProcessorParam_OverallGain, 4.0)] as [(AudioUnitParameterID, Double)] {
            AudioUnitSetParameter(comp.audioUnit, n2, kAudioUnitScope_Global, 0, AudioUnitParameterValue(v), 0)
        }
        [player, eq, comp].forEach(engine.attach)
        engine.connect(player, to: eq, format: fmt)
        if compress {
            engine.connect(eq, to: comp, format: fmt)
            engine.connect(comp, to: engine.mainMixerNode, format: fmt)
        } else {
            engine.connect(eq, to: engine.mainMixerNode, format: fmt)
        }
        guard (try? engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)) != nil,
              (try? engine.start()) != nil,
              let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096), let oc = out.floatChannelData else { return }
        player.scheduleBuffer(inBuf, at: nil)
        player.play()
        var done = 0
        while done < n {
            let want = AVAudioFrameCount(min(4096, n - done))
            guard (try? engine.renderOffline(want, to: out)) == .success else { break }
            let got = Int(out.frameLength)
            for i in 0..<got { L[done + i] = oc[0][i]; R[done + i] = oc[1][i] }
            done += got
            if got == 0 { break }
        }
        engine.stop()
    }

    /// Cut a voice that is still sounding at `at`: take its remaining part out of the mix, except a short fade.
    private func choke(_ L: inout [Float], _ R: inout [Float], voice v: (start: Int, end: Int, l: [Float], r: [Float], gain: Float),
                       at: Int, over: Int) {
        for f in at..<min(v.end, L.count) {
            let k = f - v.start
            guard k >= 0, k < v.l.count else { continue }
            let keep = max(0, 1 - Float(f - at) / Float(max(1, over)))     // 1 → 0 over the fade
            let cut = v.gain * (1 - keep)
            L[f] -= v.l[k] * cut
            R[f] -= v.r[k] * cut
        }
    }
}
