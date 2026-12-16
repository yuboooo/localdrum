import Foundation
import Testing
@testable import LocaldrumKit

private func groove(_ bars: Range<Int>) -> [ChartNote] {
    bars.flatMap { b -> [ChartNote] in
        let o = Double(b * 4)
        return (0..<8).filter { $0 != 5 }.map {   // beat 3 is a triplet: no eighth on its "and"
             ChartNote(pos: o + Double($0) / 2, piece: .hihatClosed, velocity: 80) }
            + [ChartNote(pos: o, piece: .kick, velocity: 100), ChartNote(pos: o + 1.5, piece: .kick, velocity: 100),
               ChartNote(pos: o + 1, piece: .snare, velocity: 90), ChartNote(pos: o + 3, piece: .snare, velocity: 90),
               ChartNote(pos: o + 2 + 1.0 / 3, piece: .tom1, velocity: 90), ChartNote(pos: o + 2 + 2.0 / 3, piece: .tom2, velocity: 90)]
    }
}

@Test func musicXMLComesBackAsTheSameChart() throws {
    let notes = groove(0..<4)
    let chart = Chart(version: 1, parent: nil, message: "t", notes: notes)
    let xml = MusicXML.document(chart: chart, info: ScoreInfo(title: "Exercise 1", artist: "Teacher", transcriber: nil, bpm: 96, beatsPerBar: 4),
                                barCount: 6)
    let back = try ChartImport.musicXML(Data(xml.utf8), fallbackTitle: "x")
    #expect(back.title == "Exercise 1" && back.artist == "Teacher" && back.bpm == 96 && back.beatsPerBar == 4 && back.bars == 6)
    #expect(Set(back.notes.map(\.key)) == Set(notes.map(\.key)))
}

@Test func aMIDIFileBecomesAChart() throws {
    // a Standard MIDI file written by hand: 480 per quarter, 100 BPM, 3/4, kick + snare on channel 10
    func vlq(_ v: Int) -> [UInt8] { MIDIFileWriter.vlq(v) }
    var track: [UInt8] = [0, 0xff, 0x51, 3, 0x09, 0x27, 0xc0, 0, 0xff, 0x58, 4, 3, 2, 24, 8]
    for (t, n) in [(0, 36), (480, 38), (480, 38)] { track += vlq(t) + [0x99, UInt8(n), 100] + vlq(10) + [0x89, UInt8(n), 0] }
    track += [0, 0xff, 0x2f, 0]
    let d = Data([0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0x01, 0xe0] + [0x4d, 0x54, 0x72, 0x6b] + MIDIFileWriter.be32(track.count) + track)
    let c = try ChartImport.midi(d, title: "Waltz")
    #expect(c.beatsPerBar == 3 && abs(c.bpm - 100) < 0.1)
    #expect(c.notes.map(\.piece) == [.kick, .snare, .snare])
    #expect(c.notes.map(\.pos).sorted() == [0, 1, 2])
}

@Test func editsAreNewVersionsNotInUse() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-edit-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let f = try SongLibrary.newChart(title: "Groove", bpm: 90, bars: 4, notes: groove(0..<4), message: "Written", root: root)
    let s = try f.song()
    #expect(s.currentVersion == 1 && s.barCount == 4 && !f.hasAudio && s.id.hasPrefix("local:"))
    // change bar 2 only: the other bars stay, v1 stays in use
    let bar2 = [ChartNote(pos: 8, piece: .crash, velocity: 120), ChartNote(pos: 8, piece: .kick, velocity: 120)]
    let v = try SongLibrary.propose(bar2 + [ChartNote(pos: 0, piece: .ride, velocity: 80)], bars: 2...2, message: "Crash on 3", in: f)
    let after = try f.song()
    #expect(v == 2 && after.currentVersion == 1)
    let c = try #require(f.chart(2))
    #expect(c.parent == 1 && c.notes(inBar: 2, beatsPerBar: 4).count == 2)
    #expect(c.notes(inBar: 0, beatsPerBar: 4).map(\.key) == f.chart(1)!.notes(inBar: 0, beatsPerBar: 4).map(\.key))   // the ride outside bar 2 is ignored
    try SongLibrary.resize(f, bars: 8)
    let grown = try f.song()
    #expect(grown.barCount == 8)
}

@Test func aSpaceKnowsTodayAndWhereTheTempoGotTo() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-space-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let f = try SpaceLibrary.create(title: "A week of rudiments", about: "30 min a day", root: root)
    var s = try f.load()
    let b = Space.Block(id: "d1-1", title: "Singles", minutes: 10, bpm: 80, targetBpm: 100, step: 4, cleanLoops: 3)
    s.days = [Space.Day(day: 1, blocks: [b]), Space.Day(day: 2, blocks: [b])]
    #expect(s.today?.day == 1 && s.nextBpm(b) == 80)
    s.sessions = [Space.Session(day: 1, endedAt: Date(), blocks: [Space.BlockResult(block: "d1-1", minutes: 10, startBpm: 80, endBpm: 92, bestCleanBpm: 88)])]
    #expect(s.today?.day == 2 && s.isDone(1) && s.nextBpm(b) == 88)        // tomorrow starts where it was clean
    try f.save(s)
    let again = try f.load()
    #expect(SpaceLibrary.list(root: root).count == 1 && again.sessions.count == 1)
    #expect(Space.Block(id: "x", title: "x", bars: "5-8", minutes: 1).barRange == 4...7)
}
