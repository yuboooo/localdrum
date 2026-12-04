import AVFoundation

/// Mixes audio files of the same song (same start, same rate) into one shareable file (AAC 256 kbps .m4a).
enum VersionMixer {
    static func mix(_ inputs: [URL], to out: URL) -> Bool {
        var sum: [[Float]] = [[], []]
        var rate = 44_100.0
        for u in inputs {
            guard let f = try? AVAudioFile(forReading: u),
                  let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
                  (try? f.read(into: buf)) != nil, let ch = buf.floatChannelData else { return false }
            rate = f.processingFormat.sampleRate
            let n = Int(buf.frameLength), chans = Int(buf.format.channelCount)
            for c in 0..<2 {
                if sum[c].count < n { sum[c] += [Float](repeating: 0, count: n - sum[c].count) }
                let src = ch[min(c, chans - 1)]
                for i in 0..<n { sum[c][i] += src[i] }
            }
        }
        let n = sum[0].count
        guard n > 0, let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData else { return false }
        buf.frameLength = AVAudioFrameCount(n)
        // keep it from clipping: scale down if the sum peaks above full scale
        let peak = max(sum[0].map(abs).max() ?? 0, sum[1].map(abs).max() ?? 0)
        let g: Float = peak > 0.98 ? 0.98 / peak : 1
        for c in 0..<2 { for i in 0..<n { ch[c][i] = sum[c][i] * g } }
        try? FileManager.default.removeItem(at: out)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                       AVEncoderBitRateKey: 256_000]
        guard let file = try? AVAudioFile(forWriting: out, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return false }
        do { try file.write(from: buf) } catch { return false }
        file.close()
        return true
    }
}
