import AVFoundation
import AudioToolbox
import LocaldrumKit

/// Renders a chart to an audio file with the drum plugin, or the Mac's General MIDI drum kit (offline, faster than real time), so it
/// can play sample-locked with the song's recording. Cached per chart version in the song folder
/// (`chart-v001.caf`; derived — safe to delete).
@MainActor enum ChartRenderer {
    /// Cached per chart *content* (not just its version: the song's v1 and my v1 are different charts).
    static func file(for chart: Chart, in folder: SongFolder, mine: Bool = false) -> URL {
        var h: UInt64 = 1469598103934665603                      // FNV-1a over the notes (with how they're played)
        let text = chart.notes.map { "\($0.key)/\($0.velocity)/\($0.grace ?? 0)/\($0.tremolo ?? -1)/\($0.length ?? 0)" }.joined(separator: ",")
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return folder.url.appending(path: "\(mine ? "mychart" : "chart")-v\(String(format: "%03d", chart.version))-\(String(h, radix: 36))-\(soundTag).caf")
    }

    /// The rendered chart (rendering it first if needed). Drafts (version 0) are rendered to a temporary file.
    static func render(_ chart: Chart, song: Song, kit: KitMap, folder: SongFolder, mine: Bool = false) -> URL? {
        let url = chart.version > 0 ? file(for: chart, in: folder, mine: mine)
            : FileManager.default.temporaryDirectory.appending(path: "localdrum-draft-\(UUID().uuidString).caf")
        if chart.version > 0, FileManager.default.fileExists(atPath: url.path) { return url }
        guard let grid = song.grid else { return nil }
        let events = Performance.strokes(chart.notes, grid: grid)          // flams, drags and rolls as played
        return render(events, duration: song.duration, to: url)
    }

    /// Which sound renders: the chosen drum plugin once it's ready, else the Mac's General MIDI kit.
    static var soundName: String { PluginDrums.shared.status == .ready ? PluginDrums.shared.ref?.name ?? "Plugin" : "Mac drum sounds" }
    /// a tag in cache file names: another plugin, or other plugin settings, re-render
    static var soundTag: String { PluginDrums.shared.status == .ready ? PluginDrums.shared.tag + "-l" : "gm-l" }   // -l: velocities leveled

    /// Hits (song seconds, drum, velocity) → audio file — with the drum plugin if one is ready.
    static func render(_ played: [(Double, DrumPiece, Int)], duration: Double, to url: URL) -> URL? {
        let hits = Dynamics.leveled(played)                           // e-kit velocities → as a drummer plays
        if let out = PluginDrums.shared.render(hits, duration: duration, to: url) { return out }
        return renderGM(hits, duration: duration, to: url)
    }

    /// … with the Mac's General MIDI kit (AVAudioUnitSampler, offline).
    static func renderGM(_ hits: [(Double, DrumPiece, Int)], duration: Double, to url: URL) -> URL? {
        let sr = 44_100.0
        let events = hits.map { h -> (Double, UInt8, UInt8) in
            let num = KitMap.generalMIDI.notes(for: h.1).first ?? 38                // GM sounds: the Mac's kit is GM
            return (h.0, UInt8(num), UInt8(max(1, min(127, h.2))))
        }.filter { $0.0 >= 0 }.sorted { $0.0 < $1.0 }
        let total = AVAudioFramePosition((max(duration, (events.last?.0 ?? 0) + 2)) * sr)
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
