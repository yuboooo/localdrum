import Foundation
import Testing
@testable import LocaldrumKit

/// a rock beat: kick 1 and 3, snare 2 and 4 (one accent, one ghost), eighth hi-hats; `bars` bars from `from`
private func rock(bars: Range<Int>, crashFirst: Bool = false) -> [ChartNote] {
    var out: [ChartNote] = []
    for b in bars {
        let o = Double(b * 4)
        for e in 0..<8 { out.append(ChartNote(pos: o + Double(e) / 2, piece: .hihatClosed, velocity: 80)) }
        out.append(ChartNote(pos: o, piece: .kick, velocity: 100))
        out.append(ChartNote(pos: o + 2, piece: .kick, velocity: 100))
        out.append(ChartNote(pos: o + 1, piece: .snare, velocity: b % 4 == 3 ? 127 : 90))
        out.append(ChartNote(pos: o + 3, piece: .snare, velocity: 90))
        out.append(ChartNote(pos: o + 3.75, piece: .snare, velocity: b % 2 == 0 ? 30 : 90))
        if crashFirst && b == bars.lowerBound { out.append(ChartNote(pos: o, piece: .crash, velocity: 110)) }
    }
    return out
}

@Test func accentsAndGhostNotesComeFromRelativeVelocity() {
    let notes = rock(bars: 0..<8)
    let m = ScoreMarks.marks(notes)
    #expect(m[ChartNote(pos: 3 * 4 + 1, piece: .snare, velocity: 127)] == .accent)
    #expect(m[ChartNote(pos: 3.75, piece: .snare, velocity: 30)] == .ghost)
    #expect(m[ChartNote(pos: 3, piece: .snare, velocity: 90)] == nil)
    #expect(!m.keys.contains { $0.piece == .hihatClosed || $0.piece == .kick })     // even hats; feet never marked
}

@Test func sectionsStartAfterBreaksAndAtGrooveChanges() {
    // intro rest (bars 0–3), groove A (4–11), a different groove (12–19: ride + toms), then A again (20–27)
    var notes = rock(bars: 4..<12)
    for b in 12..<20 {
        let o = Double(b * 4)
        for q in 0..<4 { notes.append(ChartNote(pos: o + Double(q), piece: .ride, velocity: 90)) }
        notes.append(ChartNote(pos: o + 0.5, piece: .tom3, velocity: 100))
        notes.append(ChartNote(pos: o + 2.5, piece: .kick, velocity: 100))
    }
    notes += rock(bars: 20..<28, crashFirst: true)
    let s = ScoreMarks.sections(Chart(version: 1, parent: nil, message: "t", notes: notes), beatsPerBar: 4, barCount: 28)
    #expect(s == [4, 12, 20])
    #expect(ScoreMarks.letter(0) == "A" && ScoreMarks.letter(27) == "AB")
}

@Test func musicXMLIsCompleteAndEveryBarAddsUp() throws {
    var notes = rock(bars: 2..<6)                        // enough snares to judge accents and ghosts
    notes.append(ChartNote(pos: 2 * 4 + 1 + 1.0 / 3, piece: .tom1, velocity: 90))      // a triplet
    notes.append(ChartNote(pos: 3 * 4 + 0.5, piece: .hihatOpen, velocity: 90))
    let chart = Chart(version: 2, parent: 1, message: "t", notes: notes)
    let info = ScoreInfo(title: "Song & Co", artist: "Band", transcriber: "Someone", bpm: 120, beatsPerBar: 4)
    let xml = MusicXML.document(chart: chart, info: info, barCount: 8, sections: [2])
    // well-formed, and per measure each voice fills exactly 4 beats (48 divisions)
    final class Sum: NSObject, XMLParserDelegate {
        var measures: [[Int: Int]] = [], voice = 0, dur = 0, chord = false, inNote = false, text = ""
        var multiRest = 0, rehearsal = ""
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if e == "measure" { measures.append([:]) }
            if e == "note" { inNote = true; chord = false; dur = 0 }
            if e == "chord" { chord = true }
            text = ""
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "duration" { dur = Int(text) ?? 0 }
            if e == "voice" { voice = Int(text) ?? 0 }
            if e == "note", !chord { measures[measures.count - 1][voice, default: 0] += dur }
            if e == "multiple-rest" { multiRest = Int(text) ?? 0 }
            if e == "rehearsal" { rehearsal = text }
        }
    }
    let sum = Sum()
    let parser = XMLParser(data: Data(xml.utf8))
    parser.delegate = sum
    #expect(parser.parse())
    #expect(sum.measures.count == 8)
    for (i, m) in sum.measures.enumerated() {
        #expect(m[1] == 48, "measure \(i + 1) voice 1: \(m[1] ?? 0)")
        if (2..<6).contains(i) { #expect(m[2] == 48, "measure \(i + 1) voice 2") }
    }
    #expect(sum.multiRest == 2)                         // bars 1–2 empty, then 7–8
    #expect(sum.rehearsal == "A")
    #expect(!xml.contains("v2") && xml.contains("Song &amp; Co") && xml.contains("Transcribed by Someone") && xml.contains("<per-minute>120</per-minute>"))
    #expect(xml.contains("<accent/>") && xml.contains("parentheses=\"yes\"") && xml.contains("<open/>") && xml.contains("<tuplet type=\"start\"/>"))
}
