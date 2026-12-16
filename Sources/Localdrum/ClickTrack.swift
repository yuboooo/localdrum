import AVFoundation
import LocaldrumKit

/// The click as a track, for charts without a recording (written, imported, exercises): the metronome's own sound
/// (same pitch, accent on 1, envelope), rendered on the chart's beats so it plays sample-locked with the chart and
/// follows speed and loops like a song would.
enum ClickTrack {
    static func file(for song: Song, in folder: SongFolder) -> URL? {
        guard song.beats.count >= 2 else { return nil }
        var h: UInt64 = 1469598103934665603
        for b in song.beats.map({ Int(($0 * 1000).rounded()) }) + [song.beatsPerBar] + (song.meters ?? []).flatMap({ [$0.bar, $0.beats, $0.beatType] }) { h = (h ^ UInt64(bitPattern: Int64(b))) &* 1099511628211 }
        let url = folder.url.appending(path: "click-\(String(h, radix: 36)).caf")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let sr = 44_100.0
        let end = (song.beats.last ?? 0) + 1
        let frames = AVAudioFrameCount(end * sr)
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames), let out = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = frames
        for i in 0..<Int(frames) { out[i] = 0 }
        let len = Int(0.045 * sr)
        // a click on every beat — quarter notes in x/4, the beat groups in x/8 (3+3 in 6/8, 2+2+3 in 7/8) — the
        // first of each bar accented
        guard let grid = song.grid else { return nil }
        let map = song.bars
        var clicks: [(Double, Bool)] = []
        for bar in 0..<max(1, song.barCount) {
            let m = map.meter(bar), unit = 4 / Double(max(1, m.beatType))
            var p = map.start(bar)
            for (k, g) in m.groups.enumerated() { clicks.append((grid.time(atPosition: p), k == 0)); p += Double(g) * unit }
        }
        for (t, one) in clicks where t >= 0 {
            let freq = one ? 1760.0 : 1175.0, amp = one ? 0.8 : 0.56
            let start = Int(t * sr)
            for k in 0..<len where start + k < Int(frames) {
                let s = Double(k) / sr
                out[start + k] += Float(sin(2 * .pi * freq * s) * exp(-s * 90) * min(1, Double(k) / 24) * amp)
            }
        }
        // old clicks (another tempo or length) go
        for f in (try? FileManager.default.contentsOfDirectory(atPath: folder.url.path)) ?? [] where f.hasPrefix("click-") && f != url.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.url.appending(path: f))
        }
        guard let file = try? AVAudioFile(forWriting: url, settings: fmt.settings) else { return nil }
        do { try file.write(from: buf) } catch { return nil }
        return url
    }
}
