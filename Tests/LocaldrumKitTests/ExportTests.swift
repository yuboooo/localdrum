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

@Test func sfzReadsADrumKit() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "ld-sfz-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir.appending(path: "Programs/keymaps"), withIntermediateDirectories: true)
    try """
    #define $SNARE 38
    #define $HH_CLOSED 42
    """.write(to: dir.appending(path: "Programs/keymaps/k.sfz"), atomically: true, encoding: .utf8)
    try """
    #include "keymaps/k.sfz"
    <control> set_cc101=127
    <global> amp_veltrack=0 // layers carry the loudness
    /* two velocity layers, two round robins each */
    <group> key=$SNARE locc101=1
    <region> sample=../Samples/snare vl1 rr1.flac hivel=64 seq_length=2
    <region> sample=../Samples/snare vl1 rr2.flac hivel=64 seq_length=2 seq_position=2
    <region> sample=../Samples/snare vl2 rr1.flac lovel=65 seq_length=2
    <region> sample=../Samples/snare vl2 rr2.flac lovel=65 seq_length=2 seq_position=2
    <group> key=$HH_CLOSED group=7 off_by=8 volume=-6
    <region> sample=../Samples/hh.flac
    <group> key=40 locc5=64
    <region> sample=../Samples/never.flac
    """.write(to: dir.appending(path: "Programs/kit.sfz"), atomically: true, encoding: .utf8)
    let kit = try SFZ.load(dir.appending(path: "Programs/kit.sfz"))
    #expect(kit.regions.count == 6)
    #expect(kit.regions(note: 40, velocity: 90, counter: 0).isEmpty)              // gated by cc5 ≥ 64 (0 here)
    #expect(kit.regions(note: 40, velocity: 90, counter: 0, cc: [5: 100]).count == 1)
    let soft1 = kit.regions(note: 38, velocity: 40, counter: 0), soft2 = kit.regions(note: 38, velocity: 40, counter: 1)
    #expect(soft1.map(\.sample.lastPathComponent) == ["snare vl1 rr1.flac"])
    #expect(soft2.map(\.sample.lastPathComponent) == ["snare vl1 rr2.flac"])
    #expect(kit.regions(note: 38, velocity: 100, counter: 0).map(\.sample.lastPathComponent) == ["snare vl2 rr1.flac"])
    #expect(soft1[0].sample.path.hasSuffix("/Samples/snare vl1 rr1.flac"))
    let hh = try #require(kit.regions(note: 42, velocity: 90, counter: 0).first)
    #expect(hh.group == 7 && hh.offBy == 8)
    #expect(abs(SFZ.gain(hh, velocity: 127) - 0.501) < 0.01)           // −6 dB, full velocity tracking
    #expect(SFZ.gain(soft1[0], velocity: 10) == 1)                     // amp_veltrack=0
    #expect(SFZ.noteNumber("c4") == 60 && SFZ.noteNumber("f#2") == 42)
    // a layer that reaches full level at its top velocity (amp_velcurve_42=1), and a kick that never drops below 0.4
    let layer = SFZ.Region(sample: dir, lokey: 49, hikey: 49, lovel: 1, hivel: 42, seqLength: 1, seqPosition: 1, volumeDB: 0,
                           velTrack: 100, group: 0, offBy: nil, velCurve: [42: 1])
    #expect(abs(SFZ.gain(layer, velocity: 21) - 0.5) < 0.01)
    #expect(SFZ.gain(layer, velocity: 42) == 1)
    let kick = SFZ.Region(sample: dir, lokey: 36, hikey: 36, lovel: 1, hivel: 127, seqLength: 1, seqPosition: 1, volumeDB: 0,
                          velTrack: 100, group: 0, offBy: nil, velCurve: [1: 0.4])
    #expect(SFZ.gain(kick, velocity: 1) == 0.4)
    #expect(abs(SFZ.gain(kick, velocity: 64) - 0.7) < 0.01)
    try? FileManager.default.removeItem(at: dir)
}

/// Not a check: prints what a real kit plays per drum (LOCALDRUM_KIT_SFZ=<path to .sfz>).
@Test func inspectKitIfAsked() throws {
    guard let p = ProcessInfo.processInfo.environment["LOCALDRUM_KIT_SFZ"] else { return }
    let kit = try SFZ.load(URL(filePath: p))
    print("KIT regions:", kit.regions.count)
    for (name, note) in [("kick", 36), ("snare", 38), ("hihat", 42), ("open hh", 46), ("crash", 49), ("ride", 51), ("tom hi", 48), ("tom lo", 41)] {
        for v in [40, 80, 120] {
            let r = kit.regions(note: note, velocity: v, counter: 0, cc: [4: note == 46 ? 0 : 127])
            let g = r.map { SFZ.gain($0, velocity: v) }
            print("KIT \(name) v\(v): \(r.count) regions, gains \(g.map { String(format: "%.2f", $0) }.joined(separator: " ")) e.g. \(r.first.map { $0.sample.lastPathComponent } ?? "-")")
        }
    }
}

@Test func inspectHatsIfAsked() throws {
    guard let p = ProcessInfo.processInfo.environment["LOCALDRUM_KIT_SFZ"] else { return }
    let kit = try SFZ.load(URL(filePath: p))
    for note in [42, 44, 46] {
        for c4 in [0, 40, 90, 127] {
            let r = kit.regions(note: note, velocity: 80, counter: 0, cc: [4: c4])
            print("HAT note \(note) cc4 \(c4): \(r.count) — \(Set(r.map { $0.sample.deletingLastPathComponent().lastPathComponent + "/" + $0.sample.lastPathComponent.replacingOccurrences(of: "_vl3_rr1.flac", with: "") }).sorted().prefix(6))")
        }
    }
    let k46 = kit.regions.filter { $0.lokey <= 46 && 46 <= $0.hikey }
    print("HAT key46 regions:", k46.count, k46.first.map { "\($0.ccLo) \($0.ccHi)" } ?? "")
}
