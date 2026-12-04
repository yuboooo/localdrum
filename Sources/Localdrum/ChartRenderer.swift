import AVFoundation
import AudioToolbox
import LocaldrumKit

/// Renders a chart to an audio file with the Mac's General MIDI drum kit (offline, faster than real time), so it
/// can play sample-locked with the song's recording. Cached per chart version in the song folder
/// (`chart-v001.caf`; derived — safe to delete).
enum ChartRenderer {
    static func file(for chart: Chart, in folder: SongFolder) -> URL {
        folder.url.appending(path: String(format: "chart-v%03d.caf", chart.version))
    }

    /// The rendered chart (rendering it first if needed). Drafts (version 0) are rendered to a temporary file.
    static func render(_ chart: Chart, song: Song, kit: KitMap, folder: SongFolder) -> URL? {
        let url = chart.version > 0 ? file(for: chart, in: folder)
            : FileManager.default.temporaryDirectory.appending(path: "localdrum-draft-\(UUID().uuidString).caf")
        if chart.version > 0, FileManager.default.fileExists(atPath: url.path) { return url }
        guard let grid = song.grid else { return nil }
        let sr = 44_100.0
        let events = chart.notes.map { n -> (Double, UInt8, UInt8) in
            let num = KitMap.generalMIDI.notes(for: n.piece).first ?? 38           // GM sounds: the Mac's kit is GM
            return (grid.time(atPosition: n.pos), UInt8(num), UInt8(max(1, min(127, n.velocity))))
        }.sorted { $0.0 < $1.0 }
        let total = AVAudioFramePosition((max(song.duration, (events.last?.0 ?? 0) + 2)) * sr)
        let engine = AVAudioEngine()
        let sampler = AVAudioUnitSampler()
        engine.attach(sampler)
        engine.connect(sampler, to: engine.mainMixerNode, format: nil)
        let dls = URL(filePath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
        try? sampler.loadSoundBankInstrument(at: dls, program: 0, bankMSB: UInt8(kAUSampler_DefaultPercussionBankMSB), bankLSB: 0)
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2),
              (try? engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 64)) != nil,
              (try? engine.start()) != nil,
              let out = try? AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: sr,
                                                                     AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16],
                                         commonFormat: .pcmFormatFloat32, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 64) else { return nil }
        var i = 0
        while engine.manualRenderingSampleTime < total {
            let now = engine.manualRenderingSampleTime
            while i < events.count, AVAudioFramePosition(events[i].0 * sr) <= now {
                sampler.startNote(events[i].1, withVelocity: events[i].2, onChannel: 9)
                i += 1
            }
            guard (try? engine.renderOffline(64, to: buf)) == .success, (try? out.write(from: buf)) != nil else { return nil }
        }
        out.close()
        engine.stop()
        return url
    }
}
