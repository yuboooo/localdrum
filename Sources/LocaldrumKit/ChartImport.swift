import Foundation

/// Charts from other programs, in the industry's interchange formats: MusicXML (partwise, any version — what
/// MuseScore, Dorico, Sibelius, Finale and Guitar Pro export) and Standard MIDI files (General MIDI drums,
/// channel 10). Other formats go through those first: Guitar Pro / MuseScore files via MuseScore (`mscore -o out.musicxml in.gp`), PDFs and images read by the agent (skill/SKILL.md).
///
/// Everything a drum part says comes across (see `MusicXML` for the list); repeats and jumps are played out into
/// the order the music is played. What can't be is reported in `skipped`.
public struct ImportedChart: Sendable {
    public var title: String
    public var artist: String
    public var bpm: Double
    public var beatsPerBar: Int
    public var bars: Int
    public var notes: [ChartNote]
    /// what couldn't be carried over, in words
    public var skipped: [String]
    public var meters: [MeterChange] = []
    public var tempos: [TempoChange] = []
    public var directions: [ChartDirection] = []
    public var sections: [ChartSection] = []
}

public enum ChartImport {
    public enum Failure: Error, CustomStringConvertible {
        case unreadable(String), noDrums, meter(String)
        public var description: String {
            switch self {
            case .unreadable(let s): "can't read it: \(s)"
            case .noDrums: "no drum part in it"
            case .meter(let s): "time signature \(s) isn't in whole quarter notes; charts here can't hold it yet"
            }
        }
    }

    public static func load(_ url: URL) throws -> ImportedChart {
        let ext = url.pathExtension.lowercased()
        if ["mid", "midi", "smf"].contains(ext) { return try midi(Data(contentsOf: url), title: url.deletingPathExtension().lastPathComponent) }
        if ext == "mxl" { throw Failure.unreadable("compressed MusicXML (.mxl): unzip it (it holds a .musicxml / .xml file)") }
        return try musicXML(Data(contentsOf: url), fallbackTitle: url.deletingPathExtension().lastPathComponent)
    }

    // MARK: MusicXML

    /// Staff positions as drum charts write them (the same map as the notation and MusicXML export), used when a
    /// note doesn't name its instrument's General MIDI sound.
    static func piece(step: String, octave: Int, head: String?) -> DrumPiece? {
        let cross = head.map { ["x", "cross", "circle-x", "diamond"].contains($0) } ?? false
        switch (step, octave, cross) {
        case ("F", 4, false), ("E", 4, false): return .kick
        case ("D", 4, _), ("D", 4, true): return .hihatPedal
        case ("C", 5, false): return .snare
        case ("C", 5, true): return .snareRim
        case ("E", 5, false): return .tom1
        case ("D", 5, false): return .tom2
        case ("A", 4, false): return .tom3
        case ("G", 4, false): return .tom4
        case ("G", 5, true): return .hihatClosed
        case ("F", 5, true): return head == "diamond" ? .rideBell : .ride
        case ("A", 5, true): return .crash
        case ("B", 5, true): return .crash2
        default: return nil
        }
    }

    #if os(macOS)                                       // (XMLDocument: Foundation on the Mac)
    public static func musicXML(_ data: Data, fallbackTitle: String) throws -> ImportedChart {
        let doc: XMLDocument
        do { doc = try XMLDocument(data: data, options: []) } catch { throw Failure.unreadable(error.localizedDescription) }
        guard let root = doc.rootElement() else { throw Failure.unreadable("empty") }
        if root.name == "score-timewise" { throw Failure.unreadable("timewise MusicXML (export it partwise)") }
        func text(_ e: XMLNode?, _ path: String) -> String? { (try? e?.nodes(forXPath: path).first)?.flatMap { $0?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) } }
        let title = text(root, "work/work-title") ?? text(root, "movement-title")
        let composer = text(root, "identification/creator[@type='composer']") ?? text(root, "identification/creator")
        // instruments → General MIDI sound
        var midi: [String: Int] = [:]
        for e in (try? root.nodes(forXPath: "part-list/score-part/midi-instrument")) ?? [] {
            if let el = e as? XMLElement, let id = el.attribute(forName: "id")?.stringValue, let n = text(el, "midi-unpitched").flatMap(Int.init) { midi[id] = n }
        }
        let parts = ((try? root.nodes(forXPath: "part")) ?? []).compactMap { $0 as? XMLElement }
        // the drum part: the one with unpitched notes (else a percussion clef, else the first)
        guard let part = parts.first(where: { ((try? $0.nodes(forXPath: ".//unpitched")) ?? []).count > 0 })
                ?? parts.first(where: { ((try? $0.nodes(forXPath: ".//clef[sign='percussion']")) ?? []).count > 0 }) ?? parts.first
        else { throw Failure.noDrums }
        let gm = Dictionary(KitMap.generalMIDI.notes.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        var skipped = Set<String>()
        var measures: [MXMeasure] = []
        var divisions = 1.0
        var meter = MeterChange(bar: 0, beats: 4, beatType: 4)
        var level = 80                                       // mf until a dynamic says otherwise
        var ending: [Int] = []
        for m in part.elements(forName: "measure") {
            var mm = MXMeasure()
            mm.endings = ending
            var cursor = 0.0, longest = 0.0, lastOnset = 0.0
            var graces: [(piece: DrumPiece, slash: Bool)] = []
            for child in m.children ?? [] {
                guard let e = child as? XMLElement, let name = e.name else { continue }
                switch name {
                case "attributes":
                    if let d = text(e, "divisions").flatMap(Double.init), d > 0 { divisions = d }
                    if let beats = text(e, "time/beats"), let type = text(e, "time/beat-type").flatMap(Int.init) {
                        let n = beats.split(separator: "+").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.reduce(0, +)
                        meter = MeterChange(bar: 0, beats: max(1, n), beatType: type)
                    }
                case "direction":
                    let off = (text(e, "offset").flatMap(Double.init) ?? 0) / divisions
                    let at = cursor + off
                    if let r = text(e, "direction-type/rehearsal") { mm.rehearsal = r }
                    if let w = text(e, "direction-type/words"), !w.isEmpty {
                        if w.range(of: "^[lrbLRB]+$", options: .regularExpression) != nil { mm.sticking.append((at, w.uppercased())) }
                        else { mm.directions.append(ChartDirection(pos: at, kind: "words", text: w)) }
                    }
                    if let dyn = ((try? e.nodes(forXPath: "direction-type/dynamics/*")) ?? []).first?.name {
                        let t = dyn == "other-dynamics" ? (text(e, "direction-type/dynamics/other-dynamics") ?? "") : dyn
                        mm.directions.append(ChartDirection(pos: at, kind: "dynamics", text: t))
                        if let v = ChartDirection.velocity[t] { level = v }
                    }
                    if let w = ((try? e.nodes(forXPath: "direction-type/wedge")) ?? []).first as? XMLElement {
                        mm.directions.append(ChartDirection(pos: at, kind: "wedge", text: w.attribute(forName: "type")?.stringValue ?? "stop"))
                    }
                    if let bpm = text(e, "direction-type/metronome/per-minute").flatMap(Double.init) {
                        let unit = text(e, "direction-type/metronome/beat-unit") ?? "quarter"
                        let dotted = ((try? e.nodes(forXPath: "direction-type/metronome/beat-unit-dot")) ?? []).count > 0
                        let q = (["half": 2.0, "quarter": 1, "eighth": 0.5, "16th": 0.25, "whole": 4][unit] ?? 1) * (dotted ? 1.5 : 1)
                        mm.tempos.append(TempoChange(pos: at, bpm: bpm * q))
                    }
                    if let snd = (try? e.nodes(forXPath: "sound"))?.first as? XMLElement { mm.sound(snd, at: at, tempoIfNone: true) }
                    if ((try? e.nodes(forXPath: "direction-type/segno")) ?? []).count > 0 { mm.segno = true }
                    if ((try? e.nodes(forXPath: "direction-type/coda")) ?? []).count > 0 { mm.coda = true }
                case "sound":
                    mm.sound(e, at: cursor, tempoIfNone: true)
                case "barline":
                    if let r = e.elements(forName: "repeat").first {
                        if r.attribute(forName: "direction")?.stringValue == "forward" { mm.repeatForward = true }
                        else { mm.repeatBackward = Int(r.attribute(forName: "times")?.stringValue ?? "") ?? 2 }
                    }
                    if let en = e.elements(forName: "ending").first {
                        let nums = (en.attribute(forName: "number")?.stringValue ?? "1").split(whereSeparator: { ", ".contains($0) }).compactMap { Int($0) }
                        let type = en.attribute(forName: "type")?.stringValue ?? "start"
                        if type == "start" { ending = nums; mm.endings = nums } else { ending = [] }
                    }
                    if ((try? e.nodes(forXPath: "segno")) ?? []).count > 0 { mm.segno = true }
                    if ((try? e.nodes(forXPath: "coda")) ?? []).count > 0 { mm.coda = true }
                case "backup":
                    cursor -= (text(e, "duration").flatMap(Double.init) ?? 0) / divisions
                case "forward":
                    cursor += (text(e, "duration").flatMap(Double.init) ?? 0) / divisions
                    longest = max(longest, cursor)
                case "note":
                    let dur = (text(e, "duration").flatMap(Double.init) ?? 0) / divisions
                    let isChord = !e.elements(forName: "chord").isEmpty
                    let isRest = !e.elements(forName: "rest").isEmpty
                    let isGrace = !e.elements(forName: "grace").isEmpty
                    let onset = isChord ? lastOnset : cursor
                    if !isChord && !isGrace { lastOnset = cursor; cursor += dur; longest = max(longest, cursor) }
                    if isRest { break }
                    if ((try? e.nodes(forXPath: "tie[@type='stop']")) ?? []).count > 0 && ((try? e.nodes(forXPath: "tie[@type='start']")) ?? []).isEmpty { break }
                    let step = text(e, "unpitched/display-step") ?? text(e, "pitch/step") ?? ""
                    let octave = (text(e, "unpitched/display-octave") ?? text(e, "pitch/octave")).flatMap(Int.init) ?? 0
                    let head = text(e, "notehead")
                    let inst = e.elements(forName: "instrument").first?.attribute(forName: "id")?.stringValue
                    let fromInstrument = inst.flatMap { midi[$0] }.flatMap { gm[$0 - 1] }
                    guard var pc = fromInstrument ?? piece(step: step, octave: octave, head: head) else {
                        skipped.insert("notes at \(step)\(octave) (drum not known)"); break
                    }
                    if isGrace {
                        graces.append((pc, e.elements(forName: "grace").first?.attribute(forName: "slash")?.stringValue == "yes"))
                        break
                    }
                    var marks: [String] = []
                    func has(_ xp: String) -> Bool { ((try? e.nodes(forXPath: xp)) ?? []).count > 0 }
                    if has("notations/articulations/accent") { marks.append("accent") }
                    if has("notations/articulations/strong-accent") { marks.append("strong-accent") }
                    if has("notations/articulations/staccato") || has("notations/articulations/staccatissimo") { marks.append("staccato") }
                    if has("notations/articulations/tenuto") { marks.append("tenuto") }
                    if has("notations/fermata") { marks.append("fermata") }
                    if has("notations/technical/open") || has("notations/technical/open-string") { marks.append("open") }
                    if has("notations/technical/half-muted") { marks.append("half-muted") }
                    if has("notations/technical/stopped") { marks.append("stopped") }
                    if has("notations/articulations/other-articulation[contains(@smufl,'Choke')]") || has("notations/technical/other-technical[contains(@smufl,'Choke')]") { marks.append("choke") }
                    if has("notehead[@parentheses='yes']") { marks.append("ghost") }
                    if pc == .hihatClosed && marks.contains("open") { pc = .hihatOpen }
                    var tremolo: Int?
                    if let t = ((try? e.nodes(forXPath: "notations/ornaments/tremolo")) ?? []).first as? XMLElement {
                        let type = t.attribute(forName: "type")?.stringValue ?? "single"
                        if type == "unmeasured" { tremolo = 0 } else if type == "single" { tremolo = Int(t.stringValue ?? "3") ?? 3 }
                        else { skipped.insert("two-note tremolos (written as their first note)") }
                    }
                    var v = level
                    if let pct = e.attribute(forName: "dynamics")?.stringValue.flatMap(Double.init) { v = Int((pct * 90 / 100).rounded()) }
                    else if marks.contains("accent") || marks.contains("strong-accent") { v = min(127, Int(Double(v) * 1.3)) }
                    else if marks.contains("ghost") { v = max(1, Int(Double(v) * 0.5)) }
                    let mine = graces.filter { $0.piece == pc }
                    graces.removeAll()
                    mm.notes.append(ChartNote(pos: onset, piece: pc, velocity: max(1, min(127, v)),
                                              grace: mine.isEmpty ? nil : mine.count, tremolo: tremolo,
                                              length: tremolo != nil ? dur : nil, marks: marks.isEmpty ? nil : marks))
                default: break
                }
            }
            mm.meter = meter
            // a measure lasts what its time signature says (pickups and over-full measures: what's in them)
            let implicit = m.attribute(forName: "implicit")?.stringValue == "yes"
            mm.length = implicit && longest > 0 ? longest : max(meter.quarters, longest)
            if mm.endings.isEmpty == false, ending.isEmpty == false { mm.endings = ending }
            measures.append(mm)
        }
        guard measures.contains(where: { !$0.notes.isEmpty }) else { throw Failure.noDrums }
        // play out repeats, endings, D.C. / D.S. / coda / fine: the chart is the music in the order it's played
        let order = playOrder(measures)
        if order.count != measures.count || zip(order, 0...).contains(where: { $0 != $1 }) { skipped.insert("repeats and jumps (written out in playing order)") }
        var notes: [ChartNote] = [], directions: [ChartDirection] = [], tempos: [TempoChange] = [], meters: [MeterChange] = []
        var sections: [ChartSection] = [], seenLabels = Set<String>()
        var pos = 0.0
        var pickupNote = false
        for (bar, i) in order.enumerated() {
            let m = measures[i]
            if bar == 0 && m.length < m.meter.quarters - 1e-6 { pickupNote = true }
            // a time signature (bars of other lengths — pickups — are written in the meter they're in)
            var mt = m.meter; mt.bar = bar
            if abs(m.length - m.meter.quarters) > 1e-6 { mt = MeterChange(bar: bar, beats: max(1, Int((m.length * Double(m.meter.beatType) / 4).rounded())), beatType: m.meter.beatType) }
            if meters.last.map({ $0.beats != mt.beats || $0.beatType != mt.beatType }) ?? true { meters.append(mt) }
            for n in m.notes { var n = n; n.pos += pos; notes.append(n) }
            for (at, st) in m.sticking {
                if let k = notes.lastIndex(where: { abs($0.pos - (pos + at)) < 1e-3 && !MusicXML.feet.contains($0.piece) }) { notes[k].sticking = st }
            }
            for d in m.directions { var d = d; d.pos += pos; directions.append(d) }
            for t in m.tempos { tempos.append(TempoChange(pos: pos + t.pos, bpm: t.bpm)) }
            if let r = m.rehearsal, seenLabels.insert(r).inserted { sections.append(ChartSection(bar: bar, label: r)) }
            pos += m.length
        }
        if pickupNote { skipped.insert("a pickup bar (kept as a short first bar)") }
        // positions onto the grid the chart is written in, a beat at a time
        let snapped = Quantizer.quantize(notes.map(\.pos))
        for i in notes.indices { notes[i].pos = snapped[i] }
        var seen = Set<String>()
        notes = notes.filter { seen.insert($0.key).inserted }
        // tempo: one per place, first one wins; nothing said → 120
        var tmap: [TempoChange] = []
        for t in tempos.sorted(by: { $0.pos < $1.pos }) where tmap.last.map({ abs($0.bpm - t.bpm) > 0.01 }) ?? true { tmap.append(t) }
        if tmap.first.map({ $0.pos > 1e-6 }) ?? true { tmap.insert(TempoChange(pos: 0, bpm: tmap.first?.bpm ?? 120), at: 0) }
        let first = meters.first ?? MeterChange(bar: 0, beats: 4, beatType: 4)
        return ImportedChart(title: title ?? fallbackTitle, artist: composer ?? "", bpm: tmap[0].bpm,
                             beatsPerBar: max(1, Int(first.quarters.rounded())), bars: order.count, notes: notes,
                             skipped: skipped.sorted(), meters: meters, tempos: tmap, directions: directions, sections: sections)
    }

    /// One measure as read, before repeats are played out.
    struct MXMeasure {
        var notes: [ChartNote] = []
        var sticking: [(Double, String)] = []
        var directions: [ChartDirection] = []
        var tempos: [TempoChange] = []
        var rehearsal: String?
        var meter = MeterChange(bar: 0, beats: 4, beatType: 4)
        var length = 4.0
        var repeatForward = false
        var repeatBackward: Int?                 // times played
        var endings: [Int] = []                  // volta numbers this measure belongs to
        var segno = false, coda = false, fine = false, toCoda = false, daCapo = false, dalSegno = false

        mutating func sound(_ e: XMLElement, at: Double, tempoIfNone: Bool) {
            if let t = e.attribute(forName: "tempo")?.stringValue.flatMap(Double.init), t > 0,
               !tempos.contains(where: { abs($0.pos - at) < 1e-6 }) { tempos.append(TempoChange(pos: at, bpm: t)) }
            if e.attribute(forName: "segno") != nil { segno = true }
            if e.attribute(forName: "coda") != nil { coda = true }
            if e.attribute(forName: "fine") != nil { fine = true }
            if e.attribute(forName: "tocoda") != nil { toCoda = true }
            if e.attribute(forName: "dacapo")?.stringValue == "yes" { daCapo = true }
            if e.attribute(forName: "dalsegno") != nil { dalSegno = true }
        }
    }

    /// The order measures are played in: repeats (with `times`), first / second … endings, D.C., D.S., To Coda,
    /// Fine. After a D.C. or D.S. repeats are not taken again (the usual convention).
    static func playOrder(_ ms: [MXMeasure]) -> [Int] {
        var out: [Int] = []
        var i = 0, repeatStart = 0, pass = 1, jumped = false
        var guardCount = 0
        while i < ms.count && guardCount < 100_000 {
            guardCount += 1
            let m = ms[i]
            if m.repeatForward && repeatStart != i && !(jumped) { repeatStart = i; pass = 1 }
            // in an ending this pass doesn't take: skip it
            if !m.endings.isEmpty && !m.endings.contains(jumped ? (ms[i].endings.max() ?? pass) : pass) { i += 1; continue }
            out.append(i)
            if m.fine && jumped { break }
            if m.toCoda && jumped, let c = ms.indices.first(where: { $0 > i && ms[$0].coda }) { i = c; continue }
            if let times = m.repeatBackward, !jumped {
                if pass < times { pass += 1; i = repeatStart; continue }
                pass = 1; repeatStart = i + 1
            }
            if m.daCapo && !jumped { jumped = true; i = 0; continue }
            if m.dalSegno && !jumped { jumped = true; i = ms.firstIndex(where: { $0.segno }) ?? 0; continue }
            i += 1
        }
        return out
    }

    #else
    public static func musicXML(_ data: Data, fallbackTitle: String) throws -> ImportedChart {
        throw Failure.unreadable("MusicXML import is on the Mac")
    }
    #endif

    // MARK: MIDI

    /// A Standard MIDI file: note-ons on channel 10 (General MIDI drums), its first tempo and time signature.
    public static func midi(_ d: Data, title: String) throws -> ImportedChart {
        let b = [UInt8](d)
        func u32(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        guard b.count > 14, String(bytes: b[0..<4], encoding: .ascii) == "MThd" else { throw Failure.unreadable("not a MIDI file") }
        let division = u16(12)
        guard division & 0x8000 == 0 else { throw Failure.unreadable("SMPTE time (not bars and beats)") }
        var tempos: [(tick: Int, bpm: Double)] = [], meterTicks: [(tick: Int, beats: Int, type: Int)] = [], hits: [(tick: Int, note: Int, vel: Int)] = []
        var i = 8 + u32(4)
        while i + 8 <= b.count {
            let len = u32(i + 4), end = min(b.count, i + 8 + len)
            guard String(bytes: b[i..<i + 4], encoding: .ascii) == "MTrk" else { i = end; continue }
            var j = i + 8, tick = 0, status: UInt8 = 0
            func vlq() -> Int { var v = 0; while j < end { let c = b[j]; j += 1; v = v << 7 | Int(c & 0x7f); if c & 0x80 == 0 { break } }; return v }
            while j < end {
                tick += vlq()
                guard j < end else { break }
                var s = b[j]
                if s & 0x80 != 0 { j += 1; if s < 0xf0 { status = s } } else { s = status }
                if s == 0xff {
                    guard j < end else { break }
                    let type = b[j]; j += 1
                    let n = vlq()
                    if type == 0x51, n == 3, j + 3 <= end { tempos.append((tick, 60_000_000 / Double(Int(b[j]) << 16 | Int(b[j + 1]) << 8 | Int(b[j + 2])))) }
                    if type == 0x58, n >= 2, j + 2 <= end { meterTicks.append((tick, Int(b[j]), 1 << Int(b[j + 1]))) }
                    j += n
                } else if s == 0xf0 || s == 0xf7 {
                    j += vlq()
                } else {
                    let hi = s & 0xf0, ch = s & 0x0f
                    let n = (hi == 0xc0 || hi == 0xd0) ? 1 : 2
                    guard j + n <= end else { break }
                    if hi == 0x90, ch == 9, b[j + 1] > 0 { hits.append((tick, Int(b[j]), Int(b[j + 1]))) }
                    j += n
                }
            }
            i = end
        }
        guard !hits.isEmpty else { throw Failure.noDrums }
        func q(_ tick: Int) -> Double { Double(tick) / Double(division) }
        // time signatures: a meta event sits at the start of a bar; walk bar by bar to number them
        let sigs = meterTicks.sorted { $0.tick < $1.tick }
        var changes: [MeterChange] = []
        var barStart = 0.0, bar = 0, cur = (beats: 4, type: 4)
        if let s0 = sigs.first, s0.tick == 0 { cur = (s0.beats, s0.type) }
        changes.append(MeterChange(bar: 0, beats: cur.beats, beatType: cur.type))
        for s in sigs where s.tick > 0 {
            let len = Double(cur.beats) * 4 / Double(cur.type)
            let at = q(s.tick)
            let n = Int(((at - barStart) / len).rounded())
            bar += n; barStart += Double(n) * len
            cur = (s.beats, s.type)
            changes.append(MeterChange(bar: bar, beats: cur.beats, beatType: cur.type))
        }
        let map = BarMap(beatsPerBar: 4, changes: changes)
        let pos = hits.map { q($0.tick) }
        var seen = Set<String>()
        let notes = zip(hits, Quantizer.quantize(pos)).map { h, p in ChartNote(pos: p, piece: KitMap.generalMIDI.piece(for: h.note), velocity: h.vel) }
            .filter { seen.insert($0.key).inserted }
        var tmap: [TempoChange] = []
        for t in tempos.sorted(by: { $0.tick < $1.tick }) where tmap.last.map({ abs($0.bpm - t.bpm) > 0.01 }) ?? true { tmap.append(TempoChange(pos: q(t.tick), bpm: t.bpm)) }
        if tmap.first.map({ $0.pos > 1e-6 }) ?? true { tmap.insert(TempoChange(pos: 0, bpm: tmap.first?.bpm ?? 120), at: 0) }
        let bars = map.bar(at: pos.max() ?? 0) + 1
        return ImportedChart(title: title, artist: "", bpm: tmap[0].bpm, beatsPerBar: max(1, Int(changes[0].quarters.rounded())),
                             bars: max(1, bars), notes: notes, skipped: [], meters: map.changes, tempos: tmap)
    }
}
