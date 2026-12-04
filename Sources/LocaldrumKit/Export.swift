import Foundation

// MARK: - Standard MIDI File

/// Writes a take as a Standard MIDI File (format 0, drums on channel 10), so it opens in any DAW or notation app.
/// The file has one tempo; hit times are kept exactly (ticks are computed from seconds at that tempo).
public enum MIDIFileWriter {
    public static let ppq = 960

    /// - Parameter offset: seconds subtracted from every event (e.g. the video start, so the file lines up with the
    ///   video). Events before 0 are dropped.
    public static func data(for take: Take, bpm: Double, offset: Double = 0) -> Data {
        let tempo = bpm > 0 ? bpm : 120
        let ticksPerSecond = Double(ppq) * tempo / 60
        func tick(_ t: Double) -> Int { Int(((t - offset) * ticksPerSecond).rounded()) }

        // (tick, order, bytes) — order keeps note-offs before note-ons at the same tick
        var events: [(Int, Int, [UInt8])] = []
        for c in take.controls where c.t >= offset {
            events.append((tick(c.t), 1, [0xB9, UInt8(clamping: c.controller & 0x7F), UInt8(clamping: c.value & 0x7F)]))
        }
        let noteLen = max(1, Int(0.05 * ticksPerSecond))     // drum notes are one-shots; 50 ms is plenty
        for h in take.hits where h.t >= offset {
            let n = UInt8(clamping: h.note & 0x7F), v = UInt8(clamping: max(1, min(127, h.velocity)))
            events.append((tick(h.t), 2, [0x99, n, v]))
            events.append((tick(h.t) + noteLen, 0, [0x89, n, 0]))
        }
        events.sort { ($0.0, $0.1) < ($1.0, $1.1) }

        var track: [UInt8] = []
        let usPerBeat = Int((60_000_000 / tempo).rounded())
        track += vlq(0) + [0xFF, 0x51, 0x03, UInt8((usPerBeat >> 16) & 0xFF), UInt8((usPerBeat >> 8) & 0xFF), UInt8(usPerBeat & 0xFF)]
        let bpb = UInt8(clamping: max(1, take.beatsPerBar))
        track += vlq(0) + [0xFF, 0x58, 0x04, bpb, 0x02, 24, 8]                  // time signature n/4
        let name = Array((take.title ?? "localdrum take").utf8.prefix(120))
        track += vlq(0) + [0xFF, 0x03] + vlq(name.count) + name
        var last = 0
        for (t, _, bytes) in events {
            track += vlq(max(0, t - last)) + bytes
            last = max(last, t)
        }
        track += vlq(0) + [0xFF, 0x2F, 0x00]

        var out: [UInt8] = Array("MThd".utf8) + be32(6) + [0, 0, 0, 1] + be16(ppq)
        out += Array("MTrk".utf8) + be32(track.count) + track
        return Data(out)
    }

    static func vlq(_ v: Int) -> [UInt8] {
        var v = max(0, v)
        var bytes = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return bytes
    }
    static func be32(_ v: Int) -> [UInt8] { [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    static func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
}

// MARK: - localcut hand-off

/// Files localcut reads to cut a drum video to what was actually played. All times are on the VIDEO's clock
/// (take time − video start), so they line up with the clip in a localcut project. Format: docs/take-format.md.
public enum LocalcutExport {
    /// Drop-in for localcut's `work/beats/<stem>_beats.json`: the real beat grid instead of a detected one.
    public struct Beats: Codable {
        public var file: String
        public var duration: Double
        public var tempo_bpm: Double
        public var beat_interval_s: Double
        public var beats: [Double]
        public var downbeats: [Double]
        /// accented hits (kick, snare, crash; loud) — good cut points
        public var onsets_strong: [Double]
        public var sections: [Section]
        public var energy_curve: [[Double]]
        public var source: String
        public struct Section: Codable { public var start: Double; public var end: Double; public var mean_db: Double; public var energy: String }
    }

    /// Everything about the performance, per hit and per bar — for picking takes, cutting on fills, overlays.
    public struct Drums: Codable {
        public var schema = "localdrum.drums/1"
        public var video: String?
        /// take time of the video's first frame (already subtracted from every time below)
        public var video_start: Double
        public var mode: String
        public var tempo_bpm: Double
        public var beats_per_bar: Int
        public var beats: [Double]
        public var downbeats: [Double]
        public var hits: [DrumHit]
        public var bars: [DrumBar]
        public var summary: String
        public struct DrumHit: Codable { public var t: Double; public var piece: String; public var lane: String; public var note: Int; public var velocity: Int; public var deviation_ms: Double; public var grade: String }
        public struct DrumBar: Codable { public var bar: Int; public var start: Double; public var bpm: Double; public var hits: Int; public var in_time: Double; public var mean_ms: Double; public var sd_ms: Double }
    }

    /// Which beat is "1": in metronome mode the clicks say so; in free play, the phase with the most kicks and
    /// crashes on the beat.
    public static func downbeatPhase(_ a: TakeAnalysis, mode: PracticeMode) -> Int {
        let bpb = max(1, a.beatsPerBar)
        if mode == .click { return 0 }
        var score = [Double](repeating: 0, count: bpb)
        for h in a.hits where h.sub == 0 {
            let w: Double = h.hit.piece == .kick ? 1 : (h.hit.piece.lane == .crash ? 1.5 : 0)
            score[((h.beat % bpb) + bpb) % bpb] += w
        }
        return score.indices.max { score[$0] < score[$1] } ?? 0
    }

    public static func make(take: Take, analysis a: TakeAnalysis) -> (beats: Beats, drums: Drums) {
        let start = take.video?.start ?? 0
        let duration = max(0, take.duration - start)
        let phase = downbeatPhase(a, mode: take.mode)
        let bpb = max(1, a.beatsPerBar)
        func r(_ x: Double) -> Double { (x * 10000).rounded() / 10000 }
        let beats = a.beats.map { r($0 - start) }
        let idx = beats.indices.filter { $0 >= 0 && (($0 - phase) % bpb + bpb) % bpb == 0 }
        let down = idx.map { beats[$0] }.filter { $0 >= 0 }
        let inVideo = a.hits.filter { $0.hit.t >= start && $0.hit.t <= take.duration }
        let accentVel = percentile(inVideo.map { Double($0.hit.velocity) }, 0.6)
        let strong = inVideo.filter {
            [.kick, .snare, .crash].contains($0.hit.piece.lane) && Double($0.hit.velocity) >= accentVel
        }.map { r($0.hit.t - start) }
        let interval = 60 / a.bpm
        let b = Beats(file: take.video?.file ?? "", duration: r(duration), tempo_bpm: (a.bpm * 10).rounded() / 10,
                      beat_interval_s: r(interval), beats: beats.filter { $0 >= 0 }, downbeats: down,
                      onsets_strong: strong,
                      sections: [.init(start: 0, end: r(duration), mean_db: 0, energy: "mid")],
                      energy_curve: [], source: "localdrum")
        let d = Drums(
            video: take.video?.file, video_start: r(start), mode: take.mode.rawValue, tempo_bpm: b.tempo_bpm,
            beats_per_bar: bpb, beats: b.beats, downbeats: down,
            hits: inVideo.map { .init(t: r($0.hit.t - start), piece: $0.hit.piece.rawValue, lane: "\($0.hit.piece.lane)",
                                      note: $0.hit.note, velocity: $0.hit.velocity,
                                      deviation_ms: ($0.deviationMs * 10).rounded() / 10, grade: $0.grade.rawValue) },
            bars: a.bars.filter { $0.start >= start }.map {
                .init(bar: $0.bar, start: r($0.start - start), bpm: ($0.bpm * 10).rounded() / 10, hits: $0.stats.count,
                      in_time: ($0.stats.inTime * 1000).rounded() / 1000, mean_ms: ($0.stats.meanMs * 10).rounded() / 10,
                      sd_ms: ($0.stats.sdMs * 10).rounded() / 10)
            },
            summary: a.summary)
        return (b, d)
    }

    static func percentile(_ x: [Double], _ q: Double) -> Double {
        guard !x.isEmpty else { return 0 }
        let s = x.sorted()
        return s[min(s.count - 1, Int(Double(s.count - 1) * q))]
    }

    /// Writes `<stem>_beats.json`, `<stem>_drums.json` and `<stem>.mid` into `dir` (stem = the video's file name
    /// without extension, or "take"). Returns the written files.
    @discardableResult
    public static func write(take: Take, analysis: TakeAnalysis, to dir: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = take.video.map { ($0.file as NSString).deletingPathExtension } ?? "take"
        let (b, d) = make(take: take, analysis: analysis)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        let files = [dir.appending(path: "\(stem)_beats.json"), dir.appending(path: "\(stem)_drums.json"),
                     dir.appending(path: "\(stem).mid")]
        try e.encode(b).write(to: files[0])
        try e.encode(d).write(to: files[1])
        try MIDIFileWriter.data(for: take, bpm: analysis.bpm, offset: take.video?.start ?? 0).write(to: files[2])
        return files
    }
}
