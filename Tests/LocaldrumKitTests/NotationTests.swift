import Foundation
import Testing
@testable import LocaldrumKit

@Test func barMapHandlesTimeSignatureChanges() {
    // 2 bars of 4/4, then 7/8, then 6/8
    let m = BarMap(beatsPerBar: 4, changes: [MeterChange(bar: 2, beats: 7, beatType: 8), MeterChange(bar: 3, beats: 6, beatType: 8)])
    #expect(m.start(2) == 8 && m.length(2) == 3.5 && m.start(3) == 11.5 && m.start(4) == 14.5)
    #expect(m.bar(at: 11.4) == 2 && m.bar(at: 11.5) == 3 && m.bar(at: 0) == 0 && m.bar(at: -0.5) == -1)
    #expect(m.meter(2).groups == [2, 2, 3] && m.meter(3).groups == [3, 3] && MeterChange(bar: 0, beats: 12, beatType: 8).groups == [3, 3, 3, 3])
    #expect(MeterChange(bar: 0, beats: 4, beatType: 8).groups == [2, 2] && MeterChange(bar: 0, beats: 5, beatType: 8).groups == [2, 3])
}

@Test func everyDrumNotationSurvivesMusicXML() throws {
    let notes: [ChartNote] = [
        ChartNote(pos: 0, piece: .snare, velocity: 118, sticking: "R", marks: ["accent"]),
        ChartNote(pos: 0.5, piece: .snare, velocity: 40, sticking: "L", marks: ["ghost"]),
        ChartNote(pos: 1, piece: .snare, velocity: 96, sticking: "R", grace: 1),             // flam
        ChartNote(pos: 2, piece: .snare, velocity: 96, grace: 2),                            // drag
        ChartNote(pos: 3, piece: .snare, velocity: 96, tremolo: 0, length: 1),               // buzz roll
        ChartNote(pos: 4, piece: .snare, velocity: 96, tremolo: 2, length: 1),               // sixteenth roll
        ChartNote(pos: 5, piece: .hihatClosed, velocity: 96, marks: ["half-muted"]),
        ChartNote(pos: 5.5, piece: .hihatClosed, velocity: 96, marks: ["stopped"]),
        ChartNote(pos: 6, piece: .crash, velocity: 120, marks: ["strong-accent", "choke"]),
        ChartNote(pos: 6.5, piece: .crossStick, velocity: 80, marks: ["staccato"]),
        ChartNote(pos: 7, piece: .china, velocity: 100, marks: ["tenuto", "fermata"]),
        ChartNote(pos: 8, piece: .cowbell, velocity: 90),
        ChartNote(pos: 9.5, piece: .kick, velocity: 100),                                     // in the 7/8 bar
    ]
    let dirs = [ChartDirection(pos: 0, kind: "dynamics", text: "mf"), ChartDirection(pos: 2, kind: "wedge", text: "crescendo"),
                ChartDirection(pos: 3.5, kind: "wedge", text: "stop"), ChartDirection(pos: 4, kind: "words", text: "Groove")]
    let chart = Chart(version: 1, parent: nil, message: "t", notes: notes, directions: dirs, sections: [ChartSection(bar: 1, label: "Verse")])
    let meters = [MeterChange(bar: 0, beats: 4, beatType: 4), MeterChange(bar: 2, beats: 7, beatType: 8)]
    let tempos = [TempoChange(pos: 0, bpm: 90), TempoChange(pos: 8, bpm: 132)]
    let info = ScoreInfo(title: "Rudiments", artist: "Exercise", transcriber: nil, bpm: 90, beatsPerBar: 4, meters: meters, tempos: tempos)
    let xml = MusicXML.document(chart: chart, info: info, barCount: 3)
    let back = try ChartImport.musicXML(Data(xml.utf8), fallbackTitle: "x")
    #expect(back.bars == 3 && back.meters.map(\.text) == ["4/4", "7/8"] && back.meters.map(\.bar) == [0, 2])
    #expect(back.tempos.map(\.bpm) == [90, 132] && back.tempos.map(\.pos) == [0, 8])
    #expect(back.sections == [ChartSection(bar: 1, label: "Verse")])
    #expect(Set(back.directions.map { "\($0.pos):\($0.kind):\($0.text)" }) == Set(dirs.map { "\($0.pos):\($0.kind):\($0.text)" }))
    let byKey = Dictionary(back.notes.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    for n in notes {
        let b = try #require(byKey[n.key], "missing \(n.key)")
        #expect(b.sticking == n.sticking && b.grace == n.grace && b.tremolo == n.tremolo, "\(n.key)")
        #expect(Set(b.marks ?? []) == Set(n.marks ?? []), "\(n.key): \(b.marks ?? []) vs \(n.marks ?? [])")
        #expect(abs(b.velocity - n.velocity) <= 1, "\(n.key) velocity \(b.velocity)")
    }
}

/// a measure of four quarter snares, with the barline / ending / sound bits given
private func measure(_ n: Int, left: String = "", right: String = "", sound: String = "") -> String {
    var x = "<measure number=\"\(n)\">"
    if n == 1 { x += "<attributes><divisions>1</divisions><time><beats>4</beats><beat-type>4</beat-type></time><clef><sign>percussion</sign></clef></attributes>" }
    x += left + sound
    for _ in 0..<4 { x += "<note><unpitched><display-step>C</display-step><display-octave>5</display-octave></unpitched><duration>1</duration><type>quarter</type></note>" }
    return x + right + "</measure>"
}

@Test func repeatsEndingsAndJumpsArePlayedOut() throws {
    // |: 1 2 :| — 1st ending 3, 2nd ending 4 — then 5 with D.C. al Fine (Fine at the end of 2)
    let rf = "<barline location=\"left\"><repeat direction=\"forward\"/></barline>"
    let rb = "<barline location=\"right\"><repeat direction=\"backward\"/></barline>"
    let body = [
        measure(1, left: rf),
        measure(2, sound: "<sound fine=\"yes\"/>"),
        measure(3, left: "<barline location=\"left\"><ending number=\"1\" type=\"start\"/></barline>",
                right: "<barline location=\"right\"><ending number=\"1\" type=\"stop\"/><repeat direction=\"backward\"/></barline>"),
        measure(4, left: "<barline location=\"left\"><ending number=\"2\" type=\"start\"/></barline>",
                right: "<barline location=\"right\"><ending number=\"2\" type=\"discontinue\"/></barline>"),
        measure(5, sound: "<sound dacapo=\"yes\"/>"),
    ].joined()
    _ = rb
    let xml = "<score-partwise version=\"4.0\"><part-list><score-part id=\"P1\"><part-name>D</part-name></score-part></part-list><part id=\"P1\">\(body)</part></score-partwise>"
    let c = try ChartImport.musicXML(Data(xml.utf8), fallbackTitle: "x")
    // played: 1 2 3 | 1 2 4 5 | D.C. 1 2 (Fine)
    #expect(c.bars == 9, "bars \(c.bars)")
    #expect(c.notes.count == 9 * 4)
}

@Test func flamsDragsAndRollsSoundAsPlayed() {
    let grid = Grid(beats: (0...8).map { Double($0) * 0.5 }, subdivision: 4)!        // 120 BPM
    let s = Performance.strokes([ChartNote(pos: 0, piece: .snare, velocity: 100, grace: 1),
                                 ChartNote(pos: 1, piece: .snare, velocity: 100, grace: 2),
                                 ChartNote(pos: 2, piece: .snare, velocity: 100, tremolo: 2, length: 1),
                                 ChartNote(pos: 3, piece: .snare, velocity: 100, tremolo: 0, length: 1)], grid: grid)
    let times = s.map(\.0)
    #expect(s.filter { $0.0 < 0.01 }.count == 2 && s.first!.0 < 0 && s.first!.2 < 100)                // flam: grace, then the note
    #expect(s.filter { $0.0 > 0.4 && $0.0 <= 0.5 }.count == 3)                                       // drag: two graces + the note
    #expect(s.filter { $0.0 >= 1 - 1e-9 && $0.0 < 1.5 - 1e-9 }.count == 4)                            // a beat of sixteenths
    #expect(s.filter { $0.0 >= 1.5 - 1e-9 && $0.0 < 2 }.count >= 12)                                 // a buzz: dense
    #expect(times == times.sorted())
}

@Test func chartsWithTempoAndTimeChangesHaveTheirBeats() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-meter-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let f = try SongLibrary.newChart(title: "Odd", bpm: 120, bars: 4, meters: [MeterChange(bar: 0, beats: 4, beatType: 4), MeterChange(bar: 2, beats: 7, beatType: 8)],
                                     tempos: [TempoChange(pos: 0, bpm: 120), TempoChange(pos: 8, bpm: 60)], root: root)
    let s = try f.song()
    #expect(s.barCount == 4 && s.bars.start(3) == 11.5)
    // 8 quarters at 120 (4 s), then 7 at 60 (7 s)
    #expect(abs(s.beats[8] - 4) < 1e-6 && abs(s.beats.last! - 11) < 1e-6 && abs(s.duration - 11) < 1e-6)
}
