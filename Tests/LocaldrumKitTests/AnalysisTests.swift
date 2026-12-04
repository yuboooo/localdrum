import Foundation
import Testing
@testable import LocaldrumKit

/// Deterministic pseudo-random jitter (no Foundation randomness → reproducible tests).
struct LCG {
    var s: UInt64
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double(s >> 11) / Double(1 << 53)
    }
    /// roughly normal, mean 0, sd 1
    mutating func gauss() -> Double { (0..<6).map { _ in next() }.reduce(0, +) - 3 }
}

/// A rock groove: kick on 1 and 3, snare on 2 and 4, hi-hat eighths. `period(beat)` lets the tempo drift.
func groove(bars: Int, period: (Int) -> Double, jitterMs: Double, lateMs: Double = 0, seed: UInt64 = 1) -> (hits: [Hit], beats: [Double]) {
    var rng = LCG(s: seed)
    var beats: [Double] = []
    var t = 1.0
    for b in 0..<(bars * 4) { beats.append(t); t += period(b) }
    var hits: [Hit] = []
    func add(_ time: Double, _ note: Int, _ piece: DrumPiece, _ vel: Int) {
        hits.append(Hit(t: time + (lateMs + jitterMs * rng.gauss()) / 1000, note: note, velocity: vel, piece: piece))
    }
    for (i, b) in beats.enumerated() {
        let p = i + 1 < beats.count ? beats[i + 1] - b : period(i)
        add(b, 42, .hihatClosed, 70)
        add(b + p / 2, 42, .hihatClosed, 55)
        if i % 4 == 0 || i % 4 == 2 { add(b, 36, .kick, 100) }
        if i % 4 == 1 || i % 4 == 3 { add(b, 38, .snare, 105) }
    }
    return (hits, beats)
}

@Test func gridNearestSlot() throws {
    let g = try #require(Grid(beats: [1, 2, 3, 4], subdivision: 4))
    #expect(g.nearest(1.26).sub == 1)
    #expect(abs(g.nearest(1.26).time - 1.25) < 1e-9)
    let late = g.nearest(1.9)
    #expect(late.beat == 1 && late.sub == 0 && late.time == 2)
    // extrapolated before the first and after the last beat
    #expect(abs(g.nearest(0.49).time - 0.5) < 1e-9)
    #expect(g.nearest(5.01).beat == 4)
    #expect(g.time(ofBeat: 6) == 7)
}

@Test func clickModeMeasuresLateness() throws {
    let (hits, beats) = groove(bars: 8, period: { _ in 0.5 }, jitterMs: 3, lateMs: 12)
    let take = Take(mode: .click, bpm: 120, duration: 18,
                    clicks: beats.enumerated().map { ClickEvent(t: $0.element, beat: $0.offset, bpm: 120) }, hits: hits)
    let a = try #require(Analyzer.analyze(take))
    #expect(abs(a.bpm - 120) < 0.01)
    #expect(abs(a.overall.meanMs - 12) < 2)
    #expect(a.overall.sdMs < 6)
    #expect(a.lanes.map(\.lane) == [.hihat, .snare, .kick])
    #expect(a.bars.count == 8)
    #expect(a.summary.contains("late"))
}

@Test func strictnessGrades() {
    #expect(Strictness.normal.grade(10) == .inTime)
    #expect(Strictness.normal.grade(-30) == .close)
    #expect(Strictness.normal.grade(50) == .off)
    #expect(Strictness.strict.grade(10) == .close)
}

@Test func freePlayFindsTempo() throws {
    let (hits, truth) = groove(bars: 16, period: { _ in 0.6 }, jitterMs: 4)     // 100 BPM
    let r = try #require(BeatTracker.track(hits))
    #expect(abs(r.bpm - 100) < 1.5)
    // the tracked beats sit on the true beats (allow a phase of a whole number of beats)
    let errs = truth.dropFirst(4).dropLast(4).map { b in r.beats.map { abs($0 - b) }.min()! }
    #expect(errs.max()! < 0.03)
}

@Test func freePlayFollowsDrift() throws {
    // 96 → ~110 BPM over 16 bars
    let (hits, _) = groove(bars: 16, period: { 60 / (96 + Double($0) * 0.22) }, jitterMs: 4)
    let take = Take(mode: .free, duration: 40, hits: hits)
    let a = try #require(Analyzer.analyze(take))
    #expect(a.bpmEnd > a.bpmStart + 8)
    #expect(a.overall.sdMs < 12)          // judged against your own (drifting) tempo, not a fixed one
    #expect(a.overall.inTime > 0.7)
}

@Test func freePlayNeedsEnoughHits() {
    let hits = (0..<5).map { Hit(t: Double($0) * 0.5, note: 38, velocity: 90, piece: .snare) }
    #expect(BeatTracker.track(hits) == nil)
}

@Test func kitMaps() throws {
    #expect(KitMap.generalMIDI.piece(for: 48) == .tom1)
    #expect(KitMap.generalMIDI.piece(for: 40) == .snare)
    #expect(KitMap.generalMIDI.piece(for: 99) == .other)
    // your own presets, matched by device name
    let home = FileManager.default.temporaryDirectory.appending(path: "ld-kits-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home.appending(path: "kits"), withIntermediateDirectories: true)
    let mine = KitMap(name: "My Module", notes: [36: .kick, 40: .snareRim, 23: .hihatOpen], devices: ["Example Drums"])
    try JSONEncoder().encode(mine).write(to: home.appending(path: "kits/my-module.json"))
    #expect(KitMap.preset(forDevice: "Example Drums Pro", home: home) == mine)
    #expect(KitMap.preset(forDevice: "Other Kit", home: home).name == "General MIDI")
    #expect(KitMap.allPresets(home: home).map(\.name) == ["General MIDI", "My Module"])
    try? FileManager.default.removeItem(at: home)
}

@Test func settingsTolerateMissingKeys() throws {
    let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"bpm": 133, "unknown": 1}"#.utf8))
    #expect(s.bpm == 133)
    #expect(s.beatsPerBar == 4)
    let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
    #expect(back == s)
}

@Test func takeRoundTrip() throws {
    let take = Take(mode: .free, duration: 3, kit: KitMap(name: "Custom", notes: [38: .snare, 40: .snareRim]),
                    hits: [Hit(t: 0.5, note: 38, velocity: 90, piece: .snare)], video: VideoRef(file: "video.mov", start: 0.25))
    let back = try Take.decode(take.encoded())
    #expect(back.hits == take.hits)
    #expect(back.kit == take.kit)
    #expect(back.video == take.video)
    #expect(back.schema == "localdrum.take/1")
}

