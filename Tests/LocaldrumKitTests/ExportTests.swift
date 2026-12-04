import Foundation
import Testing
@testable import LocaldrumKit

@Test func vlqEncoding() {
    #expect(MIDIFileWriter.vlq(0) == [0x00])
    #expect(MIDIFileWriter.vlq(0x7F) == [0x7F])
    #expect(MIDIFileWriter.vlq(0x80) == [0x81, 0x00])
    #expect(MIDIFileWriter.vlq(0x3FFF) == [0xFF, 0x7F])
}

@Test func midiFileStructure() {
    let take = Take(mode: .click, bpm: 120, duration: 2,
                    hits: [Hit(t: 0.5, note: 38, velocity: 100, piece: .snare), Hit(t: 1.0, note: 36, velocity: 90, piece: .kick)])
    let d = [UInt8](MIDIFileWriter.data(for: take, bpm: 120))
    #expect(Array(d[0..<4]) == Array("MThd".utf8))
    #expect(Array(d[14..<18]) == Array("MTrk".utf8))
    let len = Int(d[18]) << 24 | Int(d[19]) << 16 | Int(d[20]) << 8 | Int(d[21])
    #expect(len == d.count - 22)
    #expect(Array(d.suffix(3)) == [0xFF, 0x2F, 0x00])
    // first note-on at 0.5 s = 1 beat = 960 ticks → delta 0x87 0x40
    let i = d.firstIndex(of: 0x99)!
    #expect(Array(d[(i - 2)..<i]) == [0x87, 0x40])
    #expect(d[i + 1] == 38 && d[i + 2] == 100)
}

@Test func localcutExportUsesVideoClock() throws {
    let (hits, beats) = groove(bars: 4, period: { _ in 0.5 }, jitterMs: 0)
    let take = Take(mode: .click, bpm: 120, duration: 10,
                    clicks: beats.enumerated().map { ClickEvent(t: $0.element, beat: $0.offset, bpm: 120) },
                    hits: hits, video: VideoRef(file: "video.mov", start: 0.75))
    let a = try #require(Analyzer.analyze(take))
    let (b, d) = LocalcutExport.make(take: take, analysis: a)
    #expect(b.file == "video.mov")
    #expect(abs(b.beats[0] - 0.25) < 1e-6)            // first click at take 1.0 s → video 0.25 s
    #expect(b.downbeats.first == b.beats[0])
    #expect(b.downbeats.count == 4)
    #expect(abs(b.duration - 9.25) < 1e-6)
    #expect(abs(b.tempo_bpm - 120) < 0.05)
    #expect(!b.onsets_strong.isEmpty)
    #expect(d.hits.allSatisfy { $0.t >= 0 })
    #expect(d.video_start == 0.75)

    let dir = FileManager.default.temporaryDirectory.appending(path: "ld-export-\(UUID().uuidString)")
    let files = try LocalcutExport.write(take: take, analysis: a, to: dir)
    #expect(files.map(\.lastPathComponent) == ["video_beats.json", "video_drums.json", "video.mid"])
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: files[0])) as! [String: Any]
    for key in ["file", "duration", "tempo_bpm", "beat_interval_s", "beats", "downbeats", "onsets_strong", "sections", "energy_curve"] {
        #expect(json[key] != nil, "missing \(key)")
    }
    try? FileManager.default.removeItem(at: dir)
}

@Test func freePlayDownbeatFollowsKicks() throws {
    let (hits, _) = groove(bars: 12, period: { _ in 0.5 }, jitterMs: 2)
    let take = Take(mode: .free, duration: 30, hits: hits)
    let a = try #require(Analyzer.analyze(take))
    let phase = LocalcutExport.downbeatPhase(a, mode: .free)
    // the kick is on beats 1 and 3, so "1" is one of those two phases
    let kickBeats = Set(a.hits.filter { $0.hit.piece == .kick && $0.sub == 0 }.map { (($0.beat % 4) + 4) % 4 })
    #expect(kickBeats.contains(phase))
}

@Test func takeStoreFindsTakes() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-store-\(UUID().uuidString)")
    let f1 = TakeStore.newFolder(at: Date(timeIntervalSince1970: 1_000_000), root: root)
    try f1.save(Take(mode: .free, duration: 1))
    let f2 = TakeStore.newFolder(at: Date(timeIntervalSince1970: 2_000_000), root: root)
    try f2.save(Take(mode: .free, duration: 1))
    #expect(TakeStore.list(root: root).first == f2)
    #expect(TakeStore.find("latest", root: root) == f2)
    #expect(TakeStore.find(f1.url.path, root: root) == f1)
    #expect(FileManager.default.fileExists(atPath: f1.midiFile.path))
    try? FileManager.default.removeItem(at: root)
}

@Test func softTakesAreLeveledToFullStrength() {
    // a soft hi-hat (50s, an accent at 70) and kicks already at full strength
    let hh: [(Double, DrumPiece, Int)] = (0..<20).map { (Double($0) * 0.25, .hihatClosed, $0 % 4 == 0 ? 70 : 50) }
    let kick: [(Double, DrumPiece, Int)] = (0..<8).map { (Double($0), .kick, 120) }
    let out = Dynamics.leveled(hh + kick)
    let hv = out.filter { $0.1 == .hihatClosed }.map(\.2), kv = out.filter { $0.1 == .kick }.map(\.2)
    #expect(hv.max() == 118)                               // the accents become full hits
    #expect(hv.min()! > 50 && hv.min()! < hv.max()!)       // the rest louder, still softer than the accents
    #expect(kv.allSatisfy { $0 == 120 })                   // never softened
}

@Test func pluginKeysOverrideGeneralMIDI() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "ld-keys-\(UUID().uuidString).json")
    try #"{"name": "test", "keys": {"hihatClosed": 66, "ride": 200, "cowbell": 56}}"#.write(to: url, atomically: true, encoding: .utf8)
    let map = PluginKeys.load(url)
    #expect(map[.hihatClosed] == 66)          // overridden
    #expect(map[.ride] == 51)                 // out of range: GM kept
    #expect(map[.kick] == 36)                 // not listed: GM
    #expect(PluginKeys.load(URL(filePath: "/nonexistent")) == PluginKeys.generalMIDI)
    try? FileManager.default.removeItem(at: url)
}
