import Foundation
import Testing
@testable import LocaldrumKit

/// A take played along with a song: the song started 10 s before the take (offset +10), groove at 120 BPM.
func songTake(bars: Int = 8, offset: Double = 10, jitterMs: Double = 2, skipKickInBar: Int? = nil, seed: UInt64 = 3) -> Take {
    var (hits, _) = groove(bars: bars, period: { _ in 0.5 }, jitterMs: jitterMs, seed: seed)
    // groove() starts at take time 1.0; song beat 0 is at song time 0 → shift so beat 0 of the song = take 1.0 - 10 + 10…
    if let b = skipKickInBar {
        let lo = 1.0 + Double(b * 4) * 0.5, hi = lo + 2.0
        hits.removeAll { $0.piece == .kick && $0.t >= lo - 0.05 && $0.t < hi - 0.05 }
    }
    let dur = 1.0 + Double(bars) * 2 + 1
    let ref = SongRef(id: "spotify:track:TEST123456", title: "Test Song", artist: "Nobody", duration: 200,
                      segments: [.init(from: 0, to: dur, offset: offset)])
    return Take(mode: .free, duration: dur, hits: hits, song: ref)
}

@Test func segmentsFromSamples() {
    let samples = [(0.0, 5.0), (0.5, 5.51), (1.0, 6.0), (1.5, 6.49), (2.0, 30.0), (2.5, 30.5)]
    let segs = SongRef.segments(from: samples.map { (take: $0.0, song: $0.1) })
    #expect(segs.count == 2)
    #expect(abs(segs[0].offset - 5) < 0.02)
    #expect(abs(segs[1].offset - 28) < 0.02)
    let ref = SongRef(id: "x", title: "t", artist: "a", duration: 100, segments: segs)
    #expect(abs(ref.songTime(1.0)! - 6.0) < 0.02)
    #expect(ref.songTime(1.8) == nil)
}

@Test func quantizerPrefersStraight() {
    #expect(Quantizer.quantize(3.26) == 3.25)
    #expect(Quantizer.quantize(3.34) == 3.0 + 1.0 / 3)     // clearly a triplet
    #expect(Quantizer.quantize(3.30) == 3.25)               // ambiguous → straight
    #expect(Quantizer.quantize(3.97) == 4.0)
}

@Test func beatsAreStraightOrTripletNeverMixed() {
    // straight song: a late sixteenth next to one on time stays a sixteenth; a lone late note too
    let straight = Quantizer.quantize([0, 0.5, 1.25, 1.34, 2.0, 2.35, 3, 3.25, 3.5, 3.75, 4.25, 4.75, 5.25])
    #expect(straight[3] == 1.25 && straight[5] == 2.25)
    // a real triplet fill (both off-beats) in a straight song is written as one
    let fill = Quantizer.quantize([0.25, 0.75, 1.25, 1.75, 2, 2.33, 2.68])
    #expect(fill[5] == 2 + 1.0 / 3 && abs(fill[6] - (2 + 2.0 / 3)) < 1e-9)
    // shuffle feel: off-beats on triplets stay triplets even alone
    let shuffle = Quantizer.quantize([0, 0.66, 1, 1.67, 2, 2.68, 3, 3.3])
    #expect(abs(shuffle[1] - 2.0 / 3) < 1e-9 && abs(shuffle[7] - (3 + 1.0 / 3)) < 1e-9)
}

@Test func firstTakeMakesGridAndProposals() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-songs-\(UUID().uuidString)")
    let take = songTake()
    let folder = try #require(try SongLibrary.ingest(take, name: "take-1", root: root))
    let song = try folder.song()
    #expect(song.title == "Test Song")
    #expect(abs((song.bpm ?? 0) - 120) < 1)
    #expect(song.beats.first! <= 0)
    // no chart yet: the take waits instead of proposing
    #expect(folder.proposals().pending.isEmpty)
    #expect(try folder.song().currentVersion == nil)

    // "use my playing as the chart" → v1
    let v1 = try #require(try SongLibrary.chartFromTake(take, name: "take-1", in: folder))
    #expect(v1.version == 1)
    #expect(v1.notes(inBar: 7, beatsPerBar: 4).count == 12)    // 8 hi-hats + 2 kicks + 2 snares
    #expect(try folder.song().currentVersion == 1)
    #expect(folder.proposals().pending.isEmpty)

    // takes go into *my chart*, never the song's: the first one became my chart v1
    #expect(try folder.song().myVersion == 1)
    // the same groove again: nothing to propose
    try SongLibrary.ingest(songTake(seed: 9), name: "take-2", root: root)
    #expect(folder.myProposals().pending.isEmpty)
    #expect(folder.proposals().pending.isEmpty)

    // a take that leaves out the kicks in bar 3 proposes only that bar (to my chart); reject it → never again
    try SongLibrary.ingest(songTake(skipKickInBar: 3, seed: 11), name: "take-3", root: root)
    let p = folder.myProposals().pending
    #expect(p.count == 1)
    #expect(folder.proposals().pending.isEmpty)
    let rejectedBar = try #require(p.first).bar
    try SongLibrary.reject(p.map(\.id), in: folder, line: .mine)
    try SongLibrary.ingest(songTake(skipKickInBar: 3, seed: 12), name: "take-4", root: root)
    #expect(folder.myProposals().pending.allSatisfy { $0.bar != rejectedBar })
    // accepting into my chart leaves the song's chart alone
    try SongLibrary.ingest(songTake(skipKickInBar: 5, seed: 13), name: "take-5", root: root)
    let songBefore = try #require(folder.currentChart()).notes
    try SongLibrary.accept(folder.myProposals().pending.map(\.id), in: folder, line: .mine)
    #expect(try folder.song().myVersion == 2)
    #expect(folder.currentChart()?.notes == songBefore)

    // choosing a version points at it; versions stay as they are
    _ = try SongLibrary.accept([], in: folder)
    let r = try #require(try SongLibrary.revert(to: 1, in: folder))
    #expect(r.version == 1)
    #expect(try folder.song().currentVersion == 1)
    #expect(folder.versions() == [1])
    try? FileManager.default.removeItem(at: root)
}

@Test func compareFindsMissedNotesAndTroubleSpots() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-songs-\(UUID().uuidString)")
    let folder = try #require(try SongLibrary.ingest(songTake(), name: "t1", root: root))
    try SongLibrary.chartFromTake(songTake(), name: "t1", in: folder)
    let song = try folder.song(), chart = try #require(folder.currentChart())

    let clean = try #require(ChartCompare.compare(take: songTake(seed: 5), chart: chart, song: song))
    #expect(clean.bars.allSatisfy { $0.errors == 0 })

    let sloppy = (0..<3).map { songTake(skipKickInBar: 4, seed: UInt64(20 + $0)) }
    let comps = sloppy.compactMap { ChartCompare.compare(take: $0, chart: chart, song: song) }
    let bar = try #require(comps[0].bars.first { $0.errors > 0 })
    #expect(bar.missed.allSatisfy { $0.piece == .kick } && bar.missed.count == 2)

    let spots = Coach.troubleSpots(comps, song: song, chart: chart)
    let spot = try #require(spots.first)
    #expect(spot.bars == 1 && spot.problem == "Kick missed")
    #expect(spot.exercises.first?.lanes == .feet)          // the trouble is in the feet: start there
    #expect(spot.exercises.first?.speed == 0.7)
    #expect(spot.exercises.first?.notes.allSatisfy { $0.pos >= 0 && $0.pos < 4 } == true)
    try? FileManager.default.removeItem(at: root)
}

/// Not a check: writes a demo library (one song, a chart, takes with mistakes, pending changes) into
/// LOCALDRUM_FIXTURE_DIR, for looking at the app: LOCALDRUM_TAKES=<dir> LOCALDRUM_SHOW=song .build/debug/LocaldrumApp
@Test func writeDemoLibraryIfAsked() throws {
    guard let dir = ProcessInfo.processInfo.environment["LOCALDRUM_FIXTURE_DIR"] else { return }
    let root = URL(filePath: dir)
    let songs = SongLibrary.root(root)
    func save(_ t: Take, _ i: Int) throws -> String {
        let f = TakeStore.newFolder(at: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 600), root: root)
        try f.save(t)
        return f.url.lastPathComponent
    }
    let first = songTake(bars: 12)
    let n1 = try save(first, 0)
    let folder = try #require(try SongLibrary.ingest(first, name: n1, root: songs))
    try SongLibrary.chartFromTake(first, name: n1, in: folder)
    for i in 1...3 {
        let t = songTake(bars: 12, skipKickInBar: 6, seed: UInt64(40 + i))
        try SongLibrary.ingest(t, name: try save(t, i), root: songs)
    }
}

@Test func audioChartGrowsAndBecomesV1() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-audio-\(UUID().uuidString)")
    let ref = SongRef(id: "spotify:track:AUDIO1", title: "Audio Song", artist: "X", duration: 40, segments: [])
    let folder = try SongLibrary.folder(for: ref, root: root)
    // a groove at 120 BPM as "heard" hits: 2 bars = 4 s
    let (hits, _) = groove(bars: 20, period: { _ in 0.5 }, jitterMs: 3)
    func notes(_ a: Double, _ b: Double) -> [AudioNote] {
        hits.filter { $0.t >= a && $0.t < b }.map { AudioNote(t: $0.t, piece: $0.piece, velocity: $0.velocity, confidence: 0.8) }
    }
    #expect(try SongLibrary.addAudio(from: 0, to: 20, notes: notes(0, 20), method: "test", in: folder) == false)
    #expect(abs((folder.audioChart()?.progress ?? 0) - 0.5) < 0.01)
    #expect(try folder.song().currentVersion == nil)
    let draft = try #require(SongLibrary.displayChart(folder))
    #expect(draft.isDraft && !draft.chart.notes.isEmpty)
    #expect(abs((try folder.song().bpm ?? 0) - 120) < 1)
    // the rest arrives on a later play → v1
    #expect(try SongLibrary.addAudio(from: 20, to: 40, notes: notes(20, 40), method: "test", in: folder) == true)
    #expect(try folder.song().currentVersion == 1)
    #expect(folder.audioChart()?.isComplete == true)
    #expect(SongLibrary.displayChart(folder)?.isDraft == false)
    try? FileManager.default.removeItem(at: root)
}

@Test func cleanupPreservesBreaksAndFills() throws {
    // 8 identical bars at 120 BPM; bar 5 is missing its 2nd kick and has a stray, unsure tom
    let grid = try #require(Grid(beats: (0..<40).map { Double($0) * 0.5 }, subdivision: 4))
    var raw: [AudioNote] = []
    for bar in 0..<8 {
        let t0 = Double(bar) * 2
        for e in 0..<8 { raw.append(AudioNote(t: t0 + Double(e) * 0.25 + 0.006, piece: .hihatClosed, velocity: 70, confidence: 0.7)) }
        raw.append(AudioNote(t: t0, piece: .kick, velocity: 100, confidence: 0.9))
        if bar != 5 { raw.append(AudioNote(t: t0 + 1, piece: .kick, velocity: 100, confidence: 0.9)) }
        raw.append(AudioNote(t: t0 + 0.5, piece: .snare, velocity: 100, confidence: 0.9))
        raw.append(AudioNote(t: t0 + 1.5, piece: .snare, velocity: 100, confidence: 0.9))
    }
    raw.append(AudioNote(t: 10.75, piece: .tom1, velocity: 60, confidence: 0.3))
    // also an impossible slot: hi-hat closed + open at once
    raw.append(AudioNote(t: 0.25, piece: .hihatOpen, velocity: 60, confidence: 0.4))
    let out = ChartCleanup.clean(raw, grid: grid, beatsPerBar: 4)
    let bar5 = out.filter { $0.pos >= 20 && $0.pos < 24 }
    #expect(bar5.filter { $0.piece == .kick }.count == 1)          // do not invent a kick
    #expect(out.contains { $0.piece == .tom1 })                     // preserve the variation
    #expect(!out.contains { $0.piece == .hihatOpen })               // one hi-hat state per slot
    #expect(out.filter { $0.pos < 4 }.count == 12)
}

@Test func tomsSortedByPitchOverTheSong() {
    let ns = [90.0, 95, 150, 148, 240, 236].enumerated().map { AudioNote(t: Double($0.offset), piece: .tom2, velocity: 90, confidence: 0.7, pitch: $0.element) }
    let out = AudioNote.sortToms(ns)
    #expect(out.map(\.piece) == [.tom3, .tom3, .tom2, .tom2, .tom1, .tom1])
    let two = AudioNote.sortToms([AudioNote(t: 0, piece: .tom2, velocity: 90, confidence: 1, pitch: 100),
                                  AudioNote(t: 1, piece: .tom2, velocity: 90, confidence: 1, pitch: 200)])
    #expect(two.map(\.piece) == [.tom3, .tom1])
}

@Test func seamAlignerFindsTheTrueOffset() throws {
    // "music": a few tones plus noise bursts, 4 s at 44.1 kHz
    var rng = LCG(s: 7)
    let sr = 44_100
    let song: [Float] = (0..<(4 * sr)).map { i in
        let t = Double(i) / Double(sr)
        let burst = (i % 11_025) < 600 ? Float(rng.gauss() * 0.3) : 0
        return Float(sin(2 * .pi * 220 * t) * 0.3 + sin(2 * .pi * 331 * t) * 0.2) + burst
    }
    // the app believes the new stretch starts at 1.0 s, but it really starts 37 ms later
    let guessed = sr, trueStart = sr + Int(0.037 * Double(sr)), maxLag = Int(0.1 * Double(sr))
    let new = Array(song[trueStart..<(trueStart + 2 * sr)])
    let existing = Array(song[(guessed - maxLag)..<(guessed + 2 * sr + maxLag)])
    let m = try #require(SeamAligner.align(existing: existing, new: new, maxLag: maxLag))
    #expect(m.lag == trueStart - guessed)
    #expect(m.score > 0.99)
}

@Test func takeCorrectionRemovesLeanAndSnapsToChart() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-corr-\(UUID().uuidString)")
    let folder = try #require(try SongLibrary.ingest(songTake(), name: "t1", root: root))
    try SongLibrary.chartFromTake(songTake(), name: "t1", in: folder)
    let song = try folder.song(), chart = try #require(folder.currentChart())
    // the same groove, played 25 ms late with ±8 ms jitter and a few double triggers
    var late = songTake(jitterMs: 8, seed: 77)
    late.hits = late.hits.map { var h = $0; h.t += 0.025; return h }
    late.hits += late.hits.prefix(5).map { var h = $0; h.t += 0.012; h.velocity = 40; return h }
    let (notes, report) = try #require(TakeCorrection.notes(late, song: song, chart: chart))
    #expect(abs(report.shiftMs - 25) < 4)
    #expect(report.dropped >= 5)
    #expect(report.toChart > report.toGrid)
    // bar by bar the corrected take equals the chart
    for bar in 6...12 {
        let a = Set(chart.notes(inBar: bar, beatsPerBar: 4).map(\.key))
        let b = Set(notes.filter { Int(floor($0.pos / 4)) == bar }.map(\.key))
        #expect(a == b, "bar \(bar)")
    }
    // so it proposes nothing (to my chart, which the first take started)
    try SongLibrary.ingest(late, name: "late", root: root)
    #expect(folder.myProposals().pending.isEmpty)
    // tightened halfway: half the jitter (and the lean) is gone
    let half = TakeCorrection.tightened(late, song: song, chart: chart, amount: 0.5)
    let grid = try #require(song.grid)
    let dev = half.map { abs($0.t - grid.time(atPosition: Quantizer.quantize(grid.position(at: $0.t)))) * 1000 }.sorted()
    #expect(dev[dev.count / 2] < 12)
    try? FileManager.default.removeItem(at: root)
}

@Test func slowedDownTakesMapToSongTime() {
    let seg = SongRef.Segment(from: 0, to: 20, offset: 30, rate: 0.7)
    let ref = SongRef(id: "x", title: "t", artist: "a", duration: 100, segments: [seg])
    #expect(abs(ref.songTime(10)! - 37) < 1e-9)          // 10 s into a take at 70% = 7 s into the song
    #expect(ref.songRanges.first == 30...44)
}

@Test func alignedVersionRemovesDrift() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-drift-\(UUID().uuidString)")
    let folder = try #require(try SongLibrary.ingest(songTake(bars: 16), name: "t1", root: root))
    try SongLibrary.chartFromTake(songTake(bars: 16), name: "t1", in: folder)
    let song = try folder.song(), chart = try #require(folder.currentChart()), grid = try #require(song.grid)
    // played 60 ms late at first, drifting to 60 ms early by the end
    var t = songTake(bars: 16, jitterMs: 5, seed: 91)
    let span = t.hits.map(\.t).max()! - t.hits.map(\.t).min()!
    let t0 = t.hits.map(\.t).min()!
    t.hits = t.hits.map { var h = $0; h.t += 0.06 - 0.12 * (h.t - t0) / span; return h }
    func median(_ hs: [TakeCorrection.SongHit]) -> Double {
        let d = hs.map { abs($0.t - grid.time(atPosition: Quantizer.quantize(grid.position(at: $0.t)))) * 1000 }.sorted()
        return d[d.count / 2]
    }
    let raw = TakeCorrection.songHits(t), aligned = TakeCorrection.tightened(t, song: song, chart: chart, amount: 0)
    #expect(median(raw) > 25)
    #expect(median(aligned) < 8)
    try? FileManager.default.removeItem(at: root)
}

@Test func globalLagFindsAQuarterSecondDelay() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-lag-\(UUID().uuidString)")
    let folder = try #require(try SongLibrary.ingest(songTake(bars: 16), name: "t1", root: root))
    try SongLibrary.chartFromTake(songTake(bars: 16), name: "t1", in: folder)
    let song = try folder.song(), chart = try #require(folder.currentChart())
    // the whole take 250 ms late — more than two sixteenths at this tempo, so a grid alone can't see it
    var t = songTake(bars: 16, jitterMs: 6, seed: 5)
    t.hits = t.hits.map { var h = $0; h.t += 0.25; return h }
    let ref = TakeCorrection.reference(audio: nil, chart: chart, grid: song.grid)
    let lag = TakeCorrection.globalLag(TakeCorrection.songHits(t), reference: ref)
    #expect(abs(lag - 0.25) < 0.01)
    let (notes, report) = try #require(TakeCorrection.notes(t, song: song, chart: chart, reference: ref))
    #expect(abs(report.shiftMs - 250) < 10)
    #expect(Set(notes.map(\.key)) == Set(chart.notes.filter { $0.pos >= notes.first!.pos - 1e-6 && $0.pos <= notes.last!.pos + 1e-6 }.map(\.key)))
    try? FileManager.default.removeItem(at: root)
}

@Test func aRecordingIsCompleteOnlyWithoutAnyGap() {
    var a = AudioChart(duration: 60)
    a.add(from: 0, to: 30, notes: [], method: nil, seam: 0.02)
    a.add(from: 30.01, to: 56.4, notes: [], method: nil, seam: 0.02)          // a 10 ms seam: continuous
    #expect(a.covered.count == 1)
    #expect(!a.coversWithoutGaps(to: 60))                                      // the last 3.6 s are missing
    #expect(a.gaps().count == 1 && abs(a.gaps()[0].lowerBound - 56.4) < 1e-9)
    #expect(a.coversWithoutGaps(to: 56.4))                                     // …unless the song really ended there
    a.add(from: 40, to: 40.5, notes: [], method: nil, seam: 0.02)
    var b = AudioChart(duration: 60)
    b.add(from: 0, to: 20, notes: [], method: nil, seam: 0.02)
    b.add(from: 20.2, to: 60, notes: [], method: nil, seam: 0.02)              // a 0.2 s hole: not complete
    #expect(!b.coversWithoutGaps(to: 60) && b.gaps().count == 1)
}

@Test func chartingAgainMakesAVersionToPick() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-remake-\(UUID().uuidString)")
    let ref = SongRef(id: "spotify:track:REMAKE1", title: "Remake Song", artist: "X", duration: 40, segments: [])
    let folder = try SongLibrary.folder(for: ref, root: root)
    let (hits, _) = groove(bars: 20, period: { _ in 0.5 }, jitterMs: 3)
    let notes = hits.map { AudioNote(t: $0.t, piece: $0.piece, velocity: $0.velocity, confidence: 0.8) }
    try SongLibrary.addAudio(from: 0, to: 40, notes: notes, method: "test", in: folder)
    #expect(try folder.song().currentVersion == 1)
    // charted again (with the last bars dropped): v2 exists, v1 stays in use, the old analysis is kept
    let v = try SongLibrary.remakeChart(notes: notes.filter { $0.t < 30 }, method: "test", in: folder).version
    #expect(v == 2 && folder.versions() == [1, 2])
    #expect(try folder.song().currentVersion == 1)
    #expect(folder.chart(2)?.parent == 1 && folder.chart(2)!.notes.count < folder.chart(1)!.notes.count)
    let legacy = (try? FileManager.default.contentsOfDirectory(atPath: folder.url.appending(path: "_legacy").path)) ?? []
    #expect(legacy.contains { $0.hasPrefix("audio-") })
    // picking a version only points at it: back and forth, nothing copied, nothing lost
    _ = try SongLibrary.revert(to: 2, in: folder)
    #expect(try folder.song().currentVersion == 2 && folder.versions() == [1, 2])
    _ = try SongLibrary.revert(to: 1, in: folder)
    #expect(try folder.song().currentVersion == 1 && folder.versions() == [1, 2])
    try? FileManager.default.removeItem(at: root)
}

@Test func aLateRecordingIsLinedUpBeforeChartingAgain() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "ld-lag-\(UUID().uuidString)")
    let ref = SongRef(id: "spotify:track:LAG1", title: "Lag Song", artist: "X", duration: 40, segments: [])
    let folder = try SongLibrary.folder(for: ref, root: root)
    let (hits, _) = groove(bars: 20, period: { _ in 0.5 }, jitterMs: 3)
    let notes = hits.map { AudioNote(t: $0.t, piece: $0.piece, velocity: $0.velocity, confidence: 0.8) }
    try SongLibrary.addAudio(from: 0, to: 40, notes: notes, method: "test", in: folder)
    // recorded again, 120 ms late on the song's timeline (a third of a beat at 160 BPM: triplets everywhere)
    let late = notes.map { n -> AudioNote in var n = n; n.t += 0.12; return n }
    let r = try SongLibrary.remakeChart(notes: late, method: "test", in: folder)
    #expect(abs(r.lag - 0.12) < 0.006)
    let same = Set(folder.chart(1)!.notes.map(\.key)).intersection(folder.chart(r.version)!.notes.map(\.key)).count
    #expect(Double(same) / Double(folder.chart(1)!.notes.count) > 0.95)      // the same chart, not shifted
    try? FileManager.default.removeItem(at: root)
}

@Test func pickupPreviewAndRevertKeepAudioPositions() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let f = SongFolder(url: root)
    try f.save(Song(id: "test", title: "Test", artist: "", duration: 8, beats: (0...16).map { Double($0)/2 }))
    let notes = [ChartNote(pos: 3, piece: .crash, velocity: 99)]
    try SongLibrary.propose(notes, message: "Base", in: f)
    try SongLibrary.propose(notes, message: "Pickup", in: f, pickup: 3)
    #expect(try f.song().bars.start(1) == 4)
    try SongLibrary.revert(to: 2, in: f)
    #expect(try f.song().bars.start(1) == 3)
    #expect(try f.song().grid?.time(atPosition: 3) == 1.5)
    try SongLibrary.propose(notes, message: "Child", in: f)
    #expect(f.chart(3)?.pickup == 3)
    var legacy = try f.song()
    legacy.meters = nil
    try f.save(legacy)
    try SongLibrary.revert(to: 3, in: f)
    #expect(try f.song().bars.start(1) == 3)
    try Data().write(to: f.recordingFile)
    let restored = try #require(f.song().meters)
    try SongLibrary.setMeters(f, restored)
    #expect(try f.song().beatsPerBar == 4)
    try SongLibrary.revert(to: 1, in: f)
    #expect(try f.song().bars.start(1) == 4)
    #expect(f.currentChart()?.notes.first?.pos == 3)
}

@Test func cleanupCountsPedalAsAFoot() throws {
    let grid = try #require(Grid(beats: [0, 0.5, 1], subdivision: 4))
    let drums: [DrumPiece] = [.kick, .hihatPedal, .snare, .tom3]
    let raw = drums.map { AudioNote(t: 0.5, piece: $0, velocity: 90, confidence: 0.7) }
    #expect(ChartCleanup.clean(raw, grid: grid, beatsPerBar: 4).count == 4)
}

@Test func audioFillChangesSubdivisionLocally() {
    let raw = [0.01, 0.25, 0.5, 0.75, 0.96, 1.29, 1.29, 1.62, 2.01, 2.25]
    let expected: [Double] = [0, 0.25, 0.5, 0.75, 1, 4.0/3, 4.0/3, 5.0/3, 2, 2.25]
    #expect(ChartCleanup.audioPositions(raw) == expected)
}

@Test func repeatedKickPairsAndCrashesAgreeOnPickup() {
    var notes: [ChartNote] = []
    for beat in stride(from: 3, through: 47, by: 4) {
        for pos in [beat, beat+1] {
            notes.append(ChartNote(pos: Double(pos), piece: .kick, velocity: 90))
        }
    }
    #expect(ChartCleanup.openingBar(notes) == nil)
    for beat in [3, 11, 19, 27] {
        notes.append(ChartNote(pos: Double(beat), piece: .crash, velocity: 100))
    }
    #expect(ChartCleanup.openingBar(notes) == 3)
}

@Test func independentTakeCharts() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = songTake(), second = songTake(skipKickInBar: 3, seed: 11)
    let f = try #require(try SongLibrary.ingest(first, name: "one", root: root))
    let mine = try #require(f.currentMyChart())
    try SongLibrary.ingest(second, name: "two", root: root)
    let files = try FileManager.default.contentsOfDirectory(atPath: f.url.appending(path: "charts-takes").path)
    #expect(files.sorted() == ["one.json", "two.json"])
    let a = try #require(try f.takeChart(first, name: "one"))
    let b = try #require(try f.takeChart(second, name: "two"))
    #expect(a.notes == mine.notes)
    #expect(a.notes != b.notes)
    let before = f.myProposals().pending.count
    let restored = try #require(try f.takeChart(second, name: "older"))
    #expect(restored.notes == b.notes)
    #expect(try f.takeChart(first, name: "one")?.notes == a.notes)
    #expect(f.currentMyChart()?.notes == mine.notes)
    #expect(f.currentChart() == nil)
    #expect(f.myProposals().pending.count == before)
    #expect(try f.takeChart(first, name: "../bad") == nil)
}
