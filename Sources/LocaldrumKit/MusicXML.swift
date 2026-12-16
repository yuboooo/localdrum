import Foundation

/// A chart as MusicXML 4.0 (partwise), for notation programs (MuseScore, Dorico, Sibelius, Finale, Guitar Pro).
/// One percussion staff, two voices: hands with stems up, feet (kick, hi-hat pedal) with stems down, like the
/// screen. Notes sit on the same staff positions as on screen, each drum with its General MIDI sound
/// (`midi-unpitched`) and its loudness (`dynamics` on the note: % of forte, as MusicXML defines it).
///
/// Everything a drum chart writes, in MusicXML's own terms: time signatures and their changes (`time`), tempo
/// and its changes (`metronome` + `sound tempo`), rehearsal marks, dynamics, words and hairpins (`direction`),
/// sticking (`words` under the note, as MuseScore writes and reads it), flams / drags / ruffs (`grace`), rolls
/// (`tremolo`, buzz rolls `unmeasured`), accents (`accent`, `strong-accent`), `staccato`, `tenuto`, `fermata`,
/// ghost notes (parenthesised `notehead`), hi-hat `open` / `half-muted` / `stopped`, choke (SMuFL
/// pictChokeCymbal), runs of empty bars as multi-bar rests.
public enum MusicXML {
    /// staff position (display step, octave), notehead, for each drum — matches notation.html's map
    static let staff: [DrumPiece: (step: String, octave: Int, head: String?)] = [
        .kick: ("F", 4, nil), .hihatPedal: ("D", 4, "x"), .snare: ("C", 5, nil), .snareRim: ("C", 5, "x"),
        .crossStick: ("C", 5, "circle-x"),
        .tom1: ("E", 5, nil), .tom2: ("D", 5, nil), .tom3: ("A", 4, nil), .tom4: ("G", 4, nil),
        .hihatClosed: ("G", 5, "x"), .hihatOpen: ("G", 5, "x"), .ride: ("F", 5, "x"), .rideBell: ("F", 5, "diamond"),
        .crash: ("A", 5, "x"), .crash2: ("B", 5, "x"), .splash: ("A", 5, "x"), .china: ("B", 5, "circle-x"),
        .cowbell: ("E", 5, "triangle"), .other: ("C", 5, nil),
    ]
    static let feet: Set<DrumPiece> = [.kick, .hihatPedal]
    static let divisions = 12                       // per quarter: sixteenths (3) and eighth triplets (4)

    public static func document(chart: Chart, info: ScoreInfo, barCount: Int, sections: [Int] = []) -> String {
        let map = info.bars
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

        // rehearsal marks: the chart's own labels, else the bars given (lettered), else guessed
        let labels: [Int: String] = chart.sections.map { Dictionary($0.map { ($0.bar, $0.label) }, uniquingKeysWith: { a, _ in a }) }
            ?? Dictionary(uniqueKeysWithValues: (sections.isEmpty ? ScoreMarks.sections(chart, bars: map, barCount: barCount) : sections)
                .enumerated().map { ($0.element, ScoreMarks.letter($0.offset)) })
        let tempos = (info.tempos ?? info.bpm.map { [TempoChange(pos: 0, bpm: $0)] } ?? []).sorted { $0.pos < $1.pos }
        let directions = chart.directions ?? []
        var b = 0
        while b < barCount {
            let notes = chart.notes(inBar: b, bars: map)
            let meter = map.meter(b)
            let barDivs = Int((meter.quarters * Double(divisions)).rounded())
            func hasExtras(_ bar: Int) -> Bool {
                let lo = map.start(bar), hi = map.end(bar)
                return labels[bar] != nil || map.changes(at: bar) || tempos.contains { $0.pos >= lo - 1e-6 && $0.pos < hi - 1e-6 && bar > 0 }
                    || directions.contains { $0.pos >= lo - 1e-6 && $0.pos < hi - 1e-6 }
            }
            // a run of empty bars → one multi-bar rest (each bar still written, as MusicXML wants)
            var run = 1
            if notes.isEmpty && !hasExtras(b) {
                while b + run < barCount && chart.notes(inBar: b + run, bars: map).isEmpty && !hasExtras(b + run) && map.meter(b + run) == meter { run += 1 }
            }
            for k in 0..<(notes.isEmpty ? run : 1) {
                let bar = b + k
                let bs = map.start(bar)
                x += "    <measure number=\"\(bar + 1)\">\n"
                let newMeter = bar == 0 || map.changes(at: bar)
                if bar == 0 || (k == 0 && run > 1) || newMeter {
                    x += "      <attributes>\n"
                    if bar == 0 { x += "        <divisions>\(divisions)</divisions><key><fifths>0</fifths></key>" }
                    if newMeter { x += "<time><beats>\(meter.beats)</beats><beat-type>\(meter.beatType)</beat-type></time>" }
                    if bar == 0 { x += "<clef><sign>percussion</sign></clef>" }
                    x += "\n"
                    if k == 0 && run > 1 { x += "        <measure-style><multiple-rest>\(run)</multiple-rest></measure-style>\n" }
                    x += "      </attributes>\n"
                }
                // directions at their place in the bar (offset in divisions from here)
                func offset(_ pos: Double) -> String {
                    let o = Int(((pos - bs) * Double(divisions)).rounded())
                    return o == 0 ? "" : "<offset>\(o)</offset>"
                }
                if let letter = labels[bar] {
                    x += "      <direction placement=\"above\"><direction-type><rehearsal enclosure=\"square\">\(esc(letter))</rehearsal></direction-type></direction>\n"
                }
                for t in tempos where t.pos >= bs - 1e-6 && t.pos < map.end(bar) - 1e-6 {
                    let v = Int(t.bpm.rounded())
                    x += "      <direction placement=\"above\"><direction-type><metronome><beat-unit>quarter</beat-unit><per-minute>\(v)</per-minute></metronome></direction-type>\(offset(t.pos))<sound tempo=\"\(v)\"/></direction>\n"
                }
                for d in directions where d.pos >= bs - 1e-6 && d.pos < map.end(bar) - 1e-6 {
                    switch d.kind {
                    case "dynamics":
                        let v = ChartDirection.velocity[d.text].map { " dynamics=\"\(Int((Double($0) / 90 * 100).rounded()))\"" } ?? ""
                        x += "      <direction placement=\"below\"><direction-type><dynamics>\(dynamic(d.text))</dynamics></direction-type>\(offset(d.pos))<sound\(v)/></direction>\n"
                    case "wedge":
                        let type = ["crescendo", "diminuendo"].contains(d.text) ? d.text : "stop"
                        x += "      <direction placement=\"below\"><direction-type><wedge type=\"\(type)\"/></direction-type>\(offset(d.pos))</direction>\n"
                    default:
                        x += "      <direction placement=\"above\"><direction-type><words>\(esc(d.text))</words></direction-type>\(offset(d.pos))</direction>\n"
                    }
                }
                if notes.isEmpty {
                    x += "      <note><rest measure=\"yes\"/><duration>\(barDivs)</duration><voice>1</voice></note>\n"
                } else {
                    let rel = notes.map { var n = $0; n.pos -= bs; return n }
                    let markOf = Dictionary(zip(rel, notes.map { marks[$0] }).map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
                    x += voice(rel.filter { !feet.contains($0.piece) }, number: 1, meter: meter, marks: markOf)
                    x += "      <backup><duration>\(barDivs)</duration></backup>\n"
                    x += voice(rel.filter { feet.contains($0.piece) }, number: 2, meter: meter, marks: markOf)
                }
                if bar == barCount - 1 { x += "      <barline location=\"right\"><bar-style>light-heavy</bar-style></barline>\n" }
                x += "    </measure>\n"
            }
            b += notes.isEmpty ? run : 1
        }
        x += "  </part>\n</score-partwise>\n"
        return x
    }

    /// note values (in sixteenths) a duration is written as, longest first: 6 = dotted quarter … 1 = sixteenth
    static let values: [(sixteenths: Int, type: String, dot: Bool)] = [
        (16, "whole", false), (12, "half", true), (8, "half", false), (6, "quarter", true), (4, "quarter", false),
        (3, "eighth", true), (2, "eighth", false), (1, "16th", false),
    ]
    static func split(_ n: Int) -> [(Int, String, Bool)] {
        var left = n, out: [(Int, String, Bool)] = []
        while left > 0, let v = values.first(where: { $0.sixteenths <= left }) { out.append((v.sixteenths, v.type, v.dot)); left -= v.sixteenths }
        return out
    }

    /// One voice of one bar, beat group by beat group (quarters in x/4; groups of eighths in x/8, e.g. 3+3 in 6/8,
    /// 2+2+3 in 7/8): sixteenths (a note lasts until the next, or the end of the group), or — in a quarter-note
    /// beat with a note off the sixteenth grid — three eighth-note triplets.
    static func voice(_ notes: [ChartNote], number: Int, meter: MeterChange, marks: [ChartNote: ScoreMarks.Mark?]) -> String {
        var x = ""
        let stem = number == 1 ? "up" : "down"
        // the feet's empty beats are hidden rests (drum charts don't print them under the hands)
        func rest(_ dur: Int, type: String, dot: Bool = false, triplet: String? = nil) {
            x += "      <note\(number == 2 ? " print-object=\"no\"" : "")><rest/><duration>\(dur)</duration><voice>\(number)</voice><type>\(type)</type>"
            if dot { x += "<dot/>" }
            if triplet != nil { x += "<time-modification><actual-notes>3</actual-notes><normal-notes>2</normal-notes></time-modification>" }
            if let t = triplet, !t.isEmpty { x += "<notations><tuplet type=\"\(t)\"/></notations>" }
            x += "</note>\n"
        }
        func chord(_ group: [ChartNote], dur: Int, type: String, dot: Bool = false, triplet: String? = nil) {
            let pieces = Dictionary(grouping: group, by: \.piece).map { $0.value.max { $0.velocity < $1.velocity }! }
                .sorted { $0.piece.rawValue < $1.piece.rawValue }
            // sticking under the hands (MuseScore's way: words below)
            if number == 1, let st = pieces.compactMap(\.sticking).first {
                x += "      <direction placement=\"below\"><direction-type><words>\(esc(st))</words></direction-type></direction>\n"
            }
            // grace notes (flam: one slashed; drag / ruff: two or three) before the main note
            for n in pieces where (n.grace ?? 0) > 0 {
                let s = staff[n.piece] ?? staff[.other]!
                let g = min(4, n.grace!)
                for i in 0..<g {
                    x += "      <note><grace\(g == 1 ? " slash=\"yes\"" : "")/>"
                    x += "<unpitched><display-step>\(s.step)</display-step><display-octave>\(s.octave)</display-octave></unpitched>"
                    x += "<instrument id=\"\(iid(n.piece))\"/><voice>\(number)</voice><type>\(g == 1 ? "eighth" : "16th")</type><stem>up</stem>"
                    if let h = s.head { x += "<notehead>\(h)</notehead>" }
                    if g > 1 { x += "<beam number=\"1\">\(i == 0 ? "begin" : i == g - 1 ? "end" : "continue")</beam>" }
                    x += "</note>\n"
                }
            }
            for (i, n) in pieces.enumerated() {
                let s = staff[n.piece] ?? staff[.other]!
                x += "      <note dynamics=\"\(Int((Double(n.velocity) / 90 * 100).rounded()))\">"
                if i > 0 { x += "<chord/>" }
                x += "<unpitched><display-step>\(s.step)</display-step><display-octave>\(s.octave)</display-octave></unpitched>"
                x += "<duration>\(dur)</duration><instrument id=\"\(iid(n.piece))\"/><voice>\(number)</voice><type>\(type)</type>"
                if dot { x += "<dot/>" }
                if triplet != nil { x += "<time-modification><actual-notes>3</actual-notes><normal-notes>2</normal-notes></time-modification>" }
                x += "<stem>\(stem)</stem>"
                let ghost = marks[n] == .some(.ghost) || n.has("ghost")
                if let h = s.head { x += "<notehead\(ghost ? " parentheses=\"yes\"" : "")>\(h)</notehead>" }
                else if ghost { x += "<notehead parentheses=\"yes\">normal</notehead>" }
                var notations = ""
                if i == 0, let t = triplet, !t.isEmpty { notations += "<tuplet type=\"\(t)\"/>" }
                var arts = ""
                if n.has("strong-accent") { arts += "<strong-accent type=\"up\"/>" }
                else if marks[n] == .some(.accent) || n.has("accent") { arts += "<accent/>" }
                if n.has("staccato") { arts += "<staccato/>" }
                if n.has("tenuto") { arts += "<tenuto/>" }
                if n.has("choke") { arts += "<other-articulation smufl=\"pictChokeCymbal\">choke</other-articulation>" }
                if !arts.isEmpty { notations += "<articulations>\(arts)</articulations>" }
                if let tr = n.tremolo { notations += tr == 0 ? "<ornaments><tremolo type=\"unmeasured\">0</tremolo></ornaments>"
                                                             : "<ornaments><tremolo type=\"single\">\(min(4, tr))</tremolo></ornaments>" }
                var tech = ""
                if n.piece == .hihatOpen || n.has("open") { tech += "<open/>" }
                if n.has("half-muted") { tech += "<half-muted/>" }
                if n.has("stopped") { tech += "<stopped/>" }
                if !tech.isEmpty { notations += "<technical>\(tech)</technical>" }
                if n.has("fermata") { notations += "<fermata type=\"upright\"/>" }
                if !notations.isEmpty { x += "<notations>\(notations)</notations>" }
                x += "</note>\n"
            }
        }
        // beat groups, in quarter notes
        let unit = 4 / Double(max(1, meter.beatType))
        var groups: [(start: Double, len: Double)] = []
        var at = 0.0
        for g in meter.groups { groups.append((at, Double(g) * unit)); at += Double(g) * unit }
        for (g0, glen) in groups {
            let inGroup = notes.filter { $0.pos >= g0 - 1e-6 && $0.pos < g0 + glen - 1e-6 }
            let slots = Int((glen * 4).rounded())                         // sixteenths in the group
            if inGroup.isEmpty {
                for (n, type, dot) in split(slots) { rest(n * 3, type: type, dot: dot) }
                continue
            }
            let frac = { (n: ChartNote) in n.pos - g0 }
            let triplet = abs(glen - 1) < 1e-6 && inGroup.contains { abs(frac($0) * 4 - (frac($0) * 4).rounded()) > 0.05 }
            if triplet {
                for s in 0..<3 {
                    let at = inGroup.filter { min(2, Int((frac($0) * 3).rounded())) == s }
                    let mark = s == 0 ? "start" : s == 2 ? "stop" : ""
                    if at.isEmpty { rest(4, type: "eighth", triplet: mark) } else { chord(at, dur: 4, type: "eighth", triplet: mark) }
                }
                continue
            }
            var bySlot: [Int: [ChartNote]] = [:]
            for n in inGroup { bySlot[min(slots - 1, Int((frac(n) * 4).rounded())), default: []].append(n) }
            let occ = bySlot.keys.sorted()
            for (n, type, dot) in split(occ[0]) { rest(n * 3, type: type, dot: dot) }          // leading rest
            for (i, s) in occ.enumerated() {
                let len = (i + 1 < occ.count ? occ[i + 1] : slots) - s
                let parts = split(len)
                chord(bySlot[s]!, dur: parts[0].0 * 3, type: parts[0].1, dot: parts[0].2)
                for (n, type, dot) in parts.dropFirst() { rest(n * 3, type: type, dot: dot) }
            }
        }
        return x
    }

    static func iid(_ p: DrumPiece) -> String { "P1-I\((PluginKeys.generalMIDI[p] ?? 38) + 1)-\(p.rawValue)" }

    /// a dynamics element MusicXML has, else other-dynamics
    static func dynamic(_ d: String) -> String {
        let known: Set<String> = ["p", "pp", "ppp", "pppp", "ppppp", "pppppp", "f", "ff", "fff", "ffff", "fffff", "ffffff", "mp", "mf",
                                  "sf", "sfp", "sfpp", "fp", "rf", "rfz", "sfz", "sffz", "fz", "n", "pf", "sfzp"]
        return known.contains(d) ? "<\(d)/>" : "<other-dynamics>\(esc(d))</other-dynamics>"
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
