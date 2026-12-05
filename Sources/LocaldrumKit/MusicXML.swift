import Foundation

/// A chart as MusicXML 4.0 (partwise), for notation programs (MuseScore, Dorico, Sibelius, Finale, Guitar Pro).
/// One percussion staff, two voices: hands with stems up, feet (kick, hi-hat pedal) with stems down, like the
/// screen. Notes sit on the same staff positions as on screen, each drum with its General MIDI sound
/// (`midi-unpitched`). Accents, ghost notes (parenthesised), open hi-hat (o), rehearsal marks, tempo, and runs of
/// empty bars as multi-bar rests.
public enum MusicXML {
    /// staff position (display step, octave), notehead, for each drum — matches notation.html's map
    static let staff: [DrumPiece: (step: String, octave: Int, head: String?)] = [
        .kick: ("F", 4, nil), .hihatPedal: ("D", 4, "x"), .snare: ("C", 5, nil), .snareRim: ("C", 5, "x"),
        .tom1: ("E", 5, nil), .tom2: ("D", 5, nil), .tom3: ("A", 4, nil), .tom4: ("G", 4, nil),
        .hihatClosed: ("G", 5, "x"), .hihatOpen: ("G", 5, "x"), .ride: ("F", 5, "x"), .rideBell: ("F", 5, "diamond"),
        .crash: ("A", 5, "x"), .crash2: ("B", 5, "x"), .splash: ("A", 5, "x"), .other: ("C", 5, nil),
    ]
    static let feet: Set<DrumPiece> = [.kick, .hihatPedal]
    static let divisions = 12                       // per quarter: sixteenths (3) and eighth triplets (4)

    public static func document(chart: Chart, info: ScoreInfo, barCount: Int, sections: [Int] = []) -> String {
        let bpb = info.beatsPerBar
        let marks = ScoreMarks.marks(chart.notes)
        let used = Set(chart.notes.map(\.piece)).sorted { $0.rawValue < $1.rawValue }
        var x = """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 4.0 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">
        <score-partwise version="4.0">
          <work><work-title>\(esc(info.title))</work-title></work>
          <identification>
            <creator type="composer">\(esc(info.artist))</creator>

        """
        if let t = info.transcriber, !t.isEmpty { x += "    <creator type=\"arranger\">\(esc(t))</creator>\n" }
        x += """
            <encoding><software>localdrum</software><encoding-date>\(ISO8601DateFormatter.string(from: Date(), timeZone: .gmt, formatOptions: [.withFullDate]))</encoding-date></encoding>
              </identification>
          <credit page="1"><credit-type>title</credit-type><credit-words justify="center" valign="top" font-size="22">\(esc(info.title))</credit-words></credit>
          <credit page="1"><credit-type>composer</credit-type><credit-words justify="right" valign="top">\(esc(info.artist))</credit-words></credit>

        """
        if let t = info.transcriber, !t.isEmpty {
            x += "  <credit page=\"1\"><credit-type>arranger</credit-type><credit-words justify=\"right\" valign=\"top\">Transcribed by \(esc(t))</credit-words></credit>\n"
        }
        x += "  <part-list>\n    <score-part id=\"P1\">\n      <part-name>Drums</part-name>\n"
        for p in used { x += "      <score-instrument id=\"\(iid(p))\"><instrument-name>\(esc(p.name))</instrument-name></score-instrument>\n" }
        for p in used {
            x += "      <midi-instrument id=\"\(iid(p))\"><midi-channel>10</midi-channel><midi-unpitched>\((PluginKeys.generalMIDI[p] ?? 38) + 1)</midi-unpitched></midi-instrument>\n"
        }
        x += "    </score-part>\n  </part-list>\n  <part id=\"P1\">\n"

        let sectionAt = Dictionary(uniqueKeysWithValues: sections.enumerated().map { ($0.element, ScoreMarks.letter($0.offset)) })
        var b = 0
        while b < barCount {
            let notes = chart.notes(inBar: b, beatsPerBar: bpb)
            // a run of empty bars → one multi-bar rest (each bar still written, as MusicXML wants)
            var run = 1
            if notes.isEmpty { while b + run < barCount && chart.notes(inBar: b + run, beatsPerBar: bpb).isEmpty && sectionAt[b + run] == nil { run += 1 } }
            for k in 0..<(notes.isEmpty ? run : 1) {
                let bar = b + k
                x += "    <measure number=\"\(bar + 1)\">\n"
                if bar == 0 || (k == 0 && run > 1) {
                    x += "      <attributes>\n"
                    if bar == 0 {
                        x += "        <divisions>\(divisions)</divisions><key><fifths>0</fifths></key>"
                        x += "<time><beats>\(bpb)</beats><beat-type>4</beat-type></time><clef><sign>percussion</sign></clef>\n"
                    }
                    if k == 0 && run > 1 { x += "        <measure-style><multiple-rest>\(run)</multiple-rest></measure-style>\n" }
                    x += "      </attributes>\n"
                }
                if bar == 0, let bpm = info.bpm {
                    x += "      <direction placement=\"above\"><direction-type><metronome><beat-unit>quarter</beat-unit><per-minute>\(Int(bpm.rounded()))</per-minute></metronome></direction-type><sound tempo=\"\(Int(bpm.rounded()))\"/></direction>\n"
                }
                if let letter = sectionAt[bar] {
                    x += "      <direction placement=\"above\"><direction-type><rehearsal enclosure=\"square\">\(letter)</rehearsal></direction-type></direction>\n"
                }
                if notes.isEmpty {
                    x += "      <note><rest measure=\"yes\"/><duration>\(bpb * divisions)</duration><voice>1</voice></note>\n"
                } else {
                    let rel = notes.map { ChartNote(pos: $0.pos - Double(bar * bpb), piece: $0.piece, velocity: $0.velocity) }
                    let markOf = Dictionary(zip(rel, notes.map { marks[$0] }).map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
                    x += voice(rel.filter { !feet.contains($0.piece) }, number: 1, bpb: bpb, marks: markOf)
                    x += "      <backup><duration>\(bpb * divisions)</duration></backup>\n"
                    x += voice(rel.filter { feet.contains($0.piece) }, number: 2, bpb: bpb, marks: markOf)
                }
                if bar == barCount - 1 { x += "      <barline location=\"right\"><bar-style>light-heavy</bar-style></barline>\n" }
                x += "    </measure>\n"
            }
            b += notes.isEmpty ? run : 1
        }
        x += "  </part>\n</score-partwise>\n"
        return x
    }

    /// One voice of one bar, beat by beat: sixteenths (a note lasts until the next, or the end of the beat) or, when
    /// a note is off the sixteenth grid, three eighth-note triplets.
    static func voice(_ notes: [ChartNote], number: Int, bpb: Int, marks: [ChartNote: ScoreMarks.Mark?]) -> String {
        var x = ""
        let stem = number == 1 ? "up" : "down"
        // the feet's empty beats are hidden rests (drum charts don't print them under the hands)
        func rest(_ dur: Int, type: String, dot: Bool = false, triplet: String? = nil) {
            x += "      <note\(number == 2 ? " print-object=\"no\"" : "")><rest/><duration>\(dur)</duration><voice>\(number)</voice><type>\(type)</type>"
            if dot { x += "<dot/>" }
            if triplet != nil { x += "<time-modification><actual-notes>3</actual-notes><normal-notes>2</normal-notes></time-modification>" }
            if let t = triplet { x += "<notations><tuplet type=\"\(t)\"/></notations>" }
            x += "</note>\n"
        }
        func chord(_ group: [ChartNote], dur: Int, type: String, dot: Bool = false, triplet: String? = nil) {
            let pieces = Dictionary(grouping: group, by: \.piece).map { $0.value.max { $0.velocity < $1.velocity }! }
                .sorted { $0.piece.rawValue < $1.piece.rawValue }
            for (i, n) in pieces.enumerated() {
                let s = staff[n.piece] ?? staff[.other]!
                x += "      <note>"
                if i > 0 { x += "<chord/>" }
                x += "<unpitched><display-step>\(s.step)</display-step><display-octave>\(s.octave)</display-octave></unpitched>"
                x += "<duration>\(dur)</duration><instrument id=\"\(iid(n.piece))\"/><voice>\(number)</voice><type>\(type)</type>"
                if dot { x += "<dot/>" }
                if triplet != nil { x += "<time-modification><actual-notes>3</actual-notes><normal-notes>2</normal-notes></time-modification>" }
                x += "<stem>\(stem)</stem>"
                let ghost = marks[n] == .some(.ghost)
                if let h = s.head { x += "<notehead\(ghost ? " parentheses=\"yes\"" : "")>\(h)</notehead>" }
                else if ghost { x += "<notehead parentheses=\"yes\">normal</notehead>" }
                var notations = ""
                if i == 0, let t = triplet { notations += "<tuplet type=\"\(t)\"/>" }
                if marks[n] == .some(.accent) { notations += "<articulations><accent/></articulations>" }
                if n.piece == .hihatOpen { notations += "<technical><open/></technical>" }
                if !notations.isEmpty { x += "<notations>\(notations)</notations>" }
                x += "</note>\n"
            }
        }
        for beat in 0..<bpb {
            let inBeat = notes.filter { $0.pos >= Double(beat) - 1e-6 && $0.pos < Double(beat + 1) - 1e-6 }
            if inBeat.isEmpty { rest(divisions, type: "quarter"); continue }
            let frac = { (n: ChartNote) in n.pos - Double(beat) }
            let triplet = inBeat.contains { abs(frac($0) * 4 - (frac($0) * 4).rounded()) > 0.05 }
            if triplet {
                for s in 0..<3 {
                    let at = inBeat.filter { min(2, Int((frac($0) * 3).rounded())) == s }
                    let mark = s == 0 ? "start" : s == 2 ? "stop" : nil
                    if at.isEmpty { rest(4, type: "eighth", triplet: mark ?? "") } else { chord(at, dur: 4, type: "eighth", triplet: mark) }
                }
                continue
            }
            var bySlot: [Int: [ChartNote]] = [:]
            for n in inBeat { bySlot[min(3, Int((frac(n) * 4).rounded())), default: []].append(n) }
            let occ = bySlot.keys.sorted()
            switch occ[0] {                                       // leading rest
            case 1: rest(3, type: "16th")
            case 2: rest(6, type: "eighth")
            case 3: rest(6, type: "eighth"); rest(3, type: "16th")
            default: break
            }
            for (i, s) in occ.enumerated() {
                let len = (i + 1 < occ.count ? occ[i + 1] : 4) - s
                let (type, dot) = [1: ("16th", false), 2: ("eighth", false), 3: ("eighth", true), 4: ("quarter", false)][len]!
                chord(bySlot[s]!, dur: len * 3, type: type, dot: dot)
            }
        }
        return x.replacingOccurrences(of: "<notations><tuplet type=\"\"/></notations>", with: "")
    }

    static func iid(_ p: DrumPiece) -> String { "P1-I\((PluginKeys.generalMIDI[p] ?? 38) + 1)-\(p.rawValue)" }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
