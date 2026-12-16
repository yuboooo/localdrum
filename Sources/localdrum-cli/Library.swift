import Foundation
import LocaldrumKit

// Songs and charts, for the player and their agent: what's in the library, a chart to read or change, imports.

/// A song or chart: its folder name (or a prefix of it), part of its title, or "current" (the one on screen).
func songArg(_ ref: String?) -> SongFolder {
    let songs = SongLibrary.list()
    let r = ref ?? "current"
    if r == "current" {
        guard let name = AppContext.load()?.song, let f = songs.first(where: { $0.url.lastPathComponent == name }) else {
            fail("no song on screen in the app; name one (localdrum songs)")
        }
        return f
    }
    if let f = songs.first(where: { $0.url.lastPathComponent == r }) { return f }
    let byPrefix = songs.filter { $0.url.lastPathComponent.hasPrefix(r) }
    if byPrefix.count == 1 { return byPrefix[0] }
    let byTitle = songs.filter { ((try? $0.song().title) ?? "").localizedCaseInsensitiveContains(r) }
    if byTitle.count == 1 { return byTitle[0] }
    fail(byPrefix.count + byTitle.count > 1 ? "'\(r)' matches more than one song; use its folder name (localdrum songs)"
                                            : "no song '\(r)' (localdrum songs)")
}

/// "12-15" or "12" (1-based, as printed) → 0-based bars
func barsArg(_ s: String?) -> ClosedRange<Int>? {
    guard let s else { return nil }
    let p = s.split(separator: "-").compactMap { Int($0) }
    guard let a = p.first, a >= 1 else { fail("bars: '12' or '12-15' (as printed on the chart)") }
    let b = p.count > 1 ? p[1] : a
    guard b >= a else { fail("bars: '12' or '12-15'") }
    return (a - 1)...(b - 1)
}

let abbrev: [DrumPiece: String] = [.kick: "BD", .snare: "SD", .snareRim: "RS", .hihatClosed: "HH", .hihatOpen: "OH",
                                   .hihatPedal: "HF", .tom1: "T1", .tom2: "T2", .tom3: "FT", .tom4: "FT2", .crash: "CR",
                                   .crash2: "CR2", .ride: "RD", .rideBell: "RB", .splash: "SP", .crossStick: "XS", .china: "CH",
                                   .cowbell: "CB", .other: "?"]

/// Where in the bar, as drummers count: 1 e & a, triplets 1 trip let.
func count(_ inBar: Double) -> String {
    let beat = Int(floor(inBar + 1e-6)), f = inBar - Double(beat)
    let n = "\(beat + 1)"
    if abs(f * 4 - (f * 4).rounded()) < 0.02 { return [n, "e", "&", "a"][Int((f * 4).rounded()) % 4] }
    return [n, "trip", "let"][Int((f * 3).rounded()) % 3]
}

func chartOf(_ f: SongFolder, _ rest: [String]) -> (Chart, String) {
    if rest.contains("--take") {
        guard !rest.contains("--mine"), !rest.contains("--version"),
              let name = value("--take", rest), let song = try? f.song(),
              let (_, take) = SongLibrary.takes(forSongID: song.id).first(where: { $0.0.url.lastPathComponent == name }),
              let chart = try? f.takeChart(take, name: name) else {
            fail("Use --take <take folder> for a performance of this song with chartable hits")
        }
        return (chart, "take")
    }
    let mine = rest.contains("--mine")
    let v = value("--version", rest).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "v"))) }
    let chart = mine ? (v.flatMap(f.myChart) ?? f.currentMyChart()) : (v.flatMap(f.chart) ?? f.currentChart())
    guard let chart else { fail("\(f.url.lastPathComponent) has no \(mine ? "my chart" : "chart")\(v.map { " v\($0)" } ?? "") yet") }
    return (chart, mine ? "mine" : "song")
}

func songsCommand(_ rest: [String]) {
    let songs = SongLibrary.list()
    if songs.isEmpty { print("no songs or charts yet (\(SongLibrary.root().path))"); return }
    var rows: [[String: Any]] = []
    for f in songs {
        guard let s = try? f.song() else { continue }
        let takes = SongLibrary.takes(forSongID: s.id).count
        rows.append(["folder": f.url.lastPathComponent, "title": s.title, "artist": s.artist, "bpm": s.bpm.map { Int($0.rounded()) } ?? 0,
                     "bars": s.barCount, "beatsPerBar": s.beatsPerBar, "versions": f.versions().count, "inUse": s.currentVersion ?? 0,
                     "myVersions": f.myVersions().count, "audio": f.hasAudio, "takes": takes])
    }
    if rest.contains("--json") { printJSON(rows); return }
    for r in rows {
        let v = (r["inUse"] as! Int) > 0 ? "v\(r["inUse"]!) of \(r["versions"]!)" : "no chart"
        print("\(r["folder"]!)  \(r["title"]!)\((r["artist"] as! String).isEmpty ? "" : " — \(r["artist"]!)")  · \(r["bpm"]!) BPM · \(r["bars"]!) bars · \(v)"
              + ((r["myVersions"] as! Int) > 0 ? " · my chart" : "") + ((r["audio"] as! Bool) ? " · recording" : " · no audio")
              + " · \(r["takes"]!) takes")
    }
}

func printJSON(_ o: Any) {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
    FileHandle.standardOutput.write(d); print()
}

func chartCommand(_ rest: [String]) {
    let sub = rest.first
    let args = Array(rest.dropFirst())
    let positional = args.filter { !$0.hasPrefix("-") }
    switch sub {
    case "evidence":
        do { try chartEvidence(songArg(positional.first), separate: args.contains("--separate")) }
        catch { fail("Cannot analyse recording. Check the recording, grid and chart maker setup. \(error)") }

    case "show":
        let f = songArg(positional.first)
        guard var s = try? f.song() else { fail("can't read \(f.songFile.path)") }
        let (chart, line) = chartOf(f, args)
        if !args.contains("--mine") && !args.contains("--take") { s = s.displaying(pickup: chart.pickup, replacing: f.currentChart()?.pickup) }
        let map = s.bars
        let range = barsArg(value("--bars", args)) ?? 0...max(0, s.barCount - 1)
        let notes = chart.notes.filter { range.contains(map.bar(at: $0.pos)) }
        if args.contains("--json") {
            printJSON(["song": f.url.lastPathComponent, "title": s.title, "line": line, "version": chart.version,
                       "beatsPerBar": s.beatsPerBar, "bpm": s.bpm ?? 0, "bars": s.barCount,
                       "meters": map.changes.map { ["bar": $0.bar + 1, "time": $0.text] },
                       "tempos": (s.tempos ?? s.bpm.map { [TempoChange(pos: 0, bpm: $0)] } ?? []).map { ["pos": $0.pos, "bpm": $0.bpm] },
                       "sections": ScoreMarks.labels(chart, bars: map, barCount: s.barCount).map { ["bar": $0.bar + 1, "label": $0.label] },
                       "directions": (chart.directions ?? []).filter { range.contains(map.bar(at: $0.pos)) }.map { d -> [String: Any] in
                           let b = map.bar(at: d.pos)
                           return ["pos": d.pos, "bar": b + 1, "beat": d.pos - map.start(b) + 1, "kind": d.kind, "text": d.text]
                       },
                       "notes": notes.map { n -> [String: Any] in
                           let b = map.bar(at: n.pos)
                           var o: [String: Any] = ["pos": n.pos, "bar": b + 1, "beat": n.pos - map.start(b) + 1, "piece": n.piece.rawValue, "velocity": n.velocity]
                           if let v = n.sticking { o["sticking"] = v }
                           if let v = n.grace { o["grace"] = v }
                           if let v = n.tremolo { o["tremolo"] = v }
                           if let v = n.length { o["length"] = v }
                           if let v = n.marks { o["marks"] = v }
                           return o
                       }])
            return
        }
        print("\(s.title) — \(line == "song" ? "song's chart" : (line == "take" ? "take chart" : "my chart")) v\(chart.version) (\(chart.message)) · \(map.changes[0].text) · "
              + "\(Int((s.tempos?.first?.bpm ?? s.bpm ?? 0).rounded())) BPM · \(s.barCount) bars")
        let labels = Dictionary(ScoreMarks.labels(chart, bars: map, barCount: s.barCount).map { ($0.bar, $0.label) }, uniquingKeysWith: { a, _ in a })
        let marks = ScoreMarks.marks(chart.notes)
        for b in range {
            var head = ""
            if let l = labels[b] { head += "[\(l)] " }
            if map.changes(at: b) { head += "\(map.meter(b).text) " }
            if let t = s.tempos?.first(where: { b > 0 && map.bar(at: $0.pos) == b }) { head += "♩=\(Int(t.bpm.rounded())) " }
            for d in (chart.directions ?? []) where map.bar(at: d.pos) == b { head += "\(d.kind == "words" ? "\"\(d.text)\"" : d.text)@\(count(d.pos - map.start(b))) " }
            let inBar = chart.notes(inBar: b, bars: map)
            if inBar.isEmpty { print(String(format: "%4d  ", b + 1) + head + "—"); continue }
            let bySlot = Dictionary(grouping: inBar, by: { (($0.pos - map.start(b)) * 12).rounded() })
            let cells = bySlot.keys.sorted().map { k -> String in
                let ns = bySlot[k]!.sorted { $0.piece.rawValue < $1.piece.rawValue }
                return count(k / 12) + " " + ns.map { n in
                    var t = (n.grace.map { ["", "f", "dr", "ru", "ru"][min(4, $0)] } ?? "") + (abbrev[n.piece] ?? "?")
                    if marks[n] == .accent { t += ">" } else if marks[n] == .ghost { t += "()" }
                    if let tr = n.tremolo { t += tr == 0 ? "~z" : "~" + String(repeating: "/", count: tr) }
                    for m in (n.marks ?? []) where !["accent", "ghost"].contains(m) { t += ":" + m }
                    if let st = n.sticking { t += "(" + st + ")" }
                    return t
                }.joined(separator: "+")
            }
            print(String(format: "%4d  ", b + 1) + head + cells.joined(separator: "  "))
        }

    case "propose":
        // localdrum chart propose <song> <notes.json> [--bars 12-15 | --pickup N] [--mine] -m "what changed"
        guard positional.count >= 2 else { fail("usage: chart propose <song> <notes.json> [--bars a-b] [--mine] -m \"what changed\"") }
        let f = songArg(positional[0])
        guard let s = try? f.song() else { fail("can't read \(f.songFile.path)") }
        let pickup = value("--pickup", args).flatMap(Int.init)
        if args.contains("--pickup") {
            guard let pickup, pickup > 0, pickup < s.beatsPerBar, f.hasAudio, f.currentChart() != nil,
                  s.meters == nil, !args.contains("--mine"), !args.contains("--bars") else {
                fail("--pickup needs a whole uniform song chart and a shorter opening bar in quarters")
            }
        }
        let file = readChartFile(positional[1], bars: s.displaying(pickup: pickup, replacing: nil).bars)
        let notes = file.notes
        let bars = barsArg(value("--bars", args))
        let msg = value("-m", args) ?? value("--message", args) ?? "Edited"
        if bars == nil, let last = notes.map(\.pos).max(), s.bars.bar(at: last) >= s.barCount, !f.hasAudio {
            try? SongLibrary.resize(f, bars: s.bars.bar(at: last) + 1)
        }
        do {
            let v = try SongLibrary.propose(notes, bars: bars, message: msg, in: f, line: args.contains("--mine") ? .mine : .song,
                                            directions: file.directions, sections: file.sections, pickup: pickup)
            print("v\(v) written (not in use): compare it with the one in use in the app, then use it or not")
        } catch { fail("couldn't write it: \(error)") }

    case "new":
        // localdrum chart new --title T --bpm 90 --bars 8 [--beats-per-bar 4] [--artist A] [--notes notes.json] [-m msg]
        guard let title = value("--title", args) else { fail("usage: chart new --title T --bpm N --bars N [--beats-per-bar 4] [--artist A] [--notes f.json]") }
        let time = value("--time", args).flatMap(meterArg) ?? MeterChange(bar: 0, beats: value("--beats-per-bar", args).flatMap(Int.init) ?? 4, beatType: 4)
        let meters = [time] + (value("--meters", args).map(metersArg) ?? []).filter { $0.bar > 0 }
        let map = BarMap(beatsPerBar: 4, changes: meters)
        let file = value("--notes", args).map { readChartFile($0, bars: map) }
        let notes = file?.notes ?? []
        let bars = max(value("--bars", args).flatMap(Int.init) ?? 4, notes.map { map.bar(at: $0.pos) + 1 }.max() ?? 1)
        let bpm = value("--bpm", args).flatMap(Double.init) ?? 100
        let tempos = value("--tempos", args).map { tempoArg($0, bars: map) } ?? [TempoChange(pos: 0, bpm: bpm)]
        do {
            let f = try SongLibrary.newChart(title: title, artist: value("--artist", args) ?? "", bpm: bpm,
                                             beatsPerBar: max(1, Int(time.quarters.rounded())), bars: bars, notes: notes,
                                             message: value("-m", args) ?? "Written", meters: meters, tempos: tempos,
                                             directions: file?.directions, sections: file?.sections)
            print(f.url.lastPathComponent)
        } catch { fail("couldn't make it: \(error)") }

    case "import":
        // localdrum chart import <file.musicxml|.xml|.mid> [--title T] [--artist A] [--source URL]
        guard let path = positional.first else { fail("usage: chart import <file.musicxml|.xml|.mid> [--title T] [--artist A] [--source URL]") }
        do {
            var c = try ChartImport.load(URL(filePath: (path as NSString).expandingTildeInPath))
            if let t = value("--title", args) { c.title = t }
            if let a = value("--artist", args) { c.artist = a }
            let src = value("--source", args)
            let f = try SongLibrary.newChart(title: c.title, artist: c.artist, bpm: c.bpm, beatsPerBar: c.beatsPerBar, bars: c.bars,
                                             notes: c.notes, message: "Imported from \(URL(filePath: path).lastPathComponent)" + (src.map { " (\($0))" } ?? ""),
                                             source: "import", meters: c.meters, tempos: c.tempos, directions: c.directions, sections: c.sections)
            print(f.url.lastPathComponent)
            print("\(c.notes.count) notes, \(c.bars) bars, \(c.beatsPerBar)/4, \(Int(c.bpm.rounded())) BPM")
            for s in c.skipped { print("note: \(s)") }
        } catch { fail("\(error)") }

    case "export":
        // localdrum chart export <song> --musicxml <out> [--mine] [--version N]
        let f = songArg(positional.first)
        guard var s = try? f.song(), let out = value("--musicxml", args) else { fail("usage: chart export <song> --musicxml <out.musicxml> [--mine] [--version N]") }
        let (chart, _) = chartOf(f, args)
        if !args.contains("--mine") && !args.contains("--take") { s = s.displaying(pickup: chart.pickup, replacing: f.currentChart()?.pickup) }
        let info = ScoreInfo(title: s.title, artist: s.artist, transcriber: f.hasAudio ? Settings.load().yourName : nil, bpm: s.tempos?.first?.bpm ?? s.bpm,
                             beatsPerBar: s.beatsPerBar, meters: s.meters, tempos: s.tempos)
        let xml = MusicXML.document(chart: chart, info: info, barCount: s.barCount,
                                    sections: ScoreMarks.sections(chart, bars: s.bars, barCount: s.barCount))
        do { try xml.write(toFile: (out as NSString).expandingTildeInPath, atomically: true, encoding: .utf8); print(out) }
        catch { fail("\(error)") }

    case "time":
        // localdrum chart time <song> "1:4/4, 9:7/8, 13:4/4"
        guard positional.count >= 2 else { fail("usage: chart time <song> \"1:4/4, 9:7/8\" (bar:time, bars as printed)") }
        let f = songArg(positional[0])
        do { try SongLibrary.setMeters(f, metersArg(positional[1])); print("time signatures set") } catch { fail("\(error)") }

    case "tempo":
        // localdrum chart tempo <song> "1:96, 17:120, 33.3:100"  (bar[.beat]:bpm; charts without a recording)
        guard positional.count >= 2 else { fail("usage: chart tempo <song> \"1:96, 17:120\" (bar or bar.beat : BPM)") }
        let f = songArg(positional[0])
        guard let s = try? f.song() else { fail("can't read \(f.songFile.path)") }
        guard !f.hasAudio else { fail("this chart follows its recording's tempo; tempo changes are for charts without one") }
        do { try SongLibrary.setTempos(f, tempoArg(positional[1], bars: s.bars)); print("tempo set") } catch { fail("\(error)") }

    case "versions":
        let f = songArg(positional.first)
        let s = try? f.song()
        let mine = args.contains("--mine")
        for v in mine ? f.myVersions() : f.versions() {
            guard let c = mine ? f.myChart(v) : f.chart(v) else { continue }
            let use = (mine ? s?.myVersion : s?.currentVersion) == v ? "  ← in use" : ""
            print("v\(v)  \(ISO8601DateFormatter.string(from: c.createdAt, timeZone: .current, formatOptions: [.withFullDate]))  \(c.notes.count) notes  \(c.message)\(use)")
        }

    default:
        print("""
        localdrum chart evidence <song> [--separate] --json
        localdrum chart show <song> [--bars 12-15] [--version N] [--mine | --take <folder>] [--json]
        localdrum chart versions <song> [--mine]
        localdrum chart propose <song> <notes.json> [--bars 12-15 | --pickup N] [--mine] -m "what changed"
        localdrum chart new --title T --bpm N --bars N [--time 7/8] [--meters "9:4/4"] [--tempos "1:96, 17:120"]
                            [--artist A] [--notes chart.json] [-m msg]
        localdrum chart time <song> "1:4/4, 9:7/8"      time signatures from those bars on
        localdrum chart tempo <song> "1:96, 17.3:120"   tempo changes (charts without a recording)
        localdrum chart import <file.musicxml|.xml|.mid> [--title T] [--artist A] [--source URL]
        localdrum chart export <song> --musicxml <out> [--version N] [--mine | --take <folder>]
        <song>: folder name (or prefix), part of the title, or "current" (on screen in the app).
        notes.json: [{"bar": 9, "beat": 2.5, "piece": "snare", "velocity": 90}, …] (as printed: bar 9, the "&" of 2;
                    or "pos": quarter notes from the start), optional per note: "sticking" R/L/B, "grace" 1 flam /
                    2 drag / 3 ruff, "tremolo" 1–3 slashes or 0 buzz with "length" in beats, "marks" [accent,
                    strong-accent, staccato, tenuto, fermata, ghost, open, half-muted, stopped, choke].
                    Or {"notes": […], "directions": [{"bar", "beat", "kind": dynamics|words|wedge, "text"}],
                    "sections": [{"bar": 9, "label": "B"}]}.
                    Drums: \(DrumPiece.allCases.map(\.rawValue).joined(separator: " "))
        """)
        if let s = sub, !["help", "--help", "-h"].contains(s) { exit(2) }
    }
}

/// A chart file: a list of notes, or {"notes", "directions", "sections"}. Places as printed (`bar` + `beat`, both
/// 1-based) or `pos` (quarter notes from the start).
struct ChartFile { var notes: [ChartNote]; var directions: [ChartDirection]?; var sections: [ChartSection]? }

func readChartFile(_ path: String, bars map: BarMap) -> ChartFile {
    let url = URL(filePath: (path as NSString).expandingTildeInPath)
    guard let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) else { fail("can't read \(path) as JSON") }
    let obj = o as? [String: Any]
    guard let list = (o as? [[String: Any]]) ?? (obj?["notes"] as? [[String: Any]]) else {
        fail("\(path): expected a list of notes, or {\"notes\": [...]}")
    }
    func place(_ n: [String: Any], _ what: String) -> Double {
        if let p = (n["pos"] as? NSNumber)?.doubleValue { return p }
        if let b = (n["bar"] as? NSNumber)?.intValue { return map.start(b - 1) + ((n["beat"] as? NSNumber)?.doubleValue ?? 1) - 1 }
        fail("\(what): needs pos, or bar (and beat)")
    }
    let allowed: Set<String> = ["accent", "strong-accent", "staccato", "tenuto", "fermata", "ghost", "open", "half-muted", "stopped", "choke"]
    var out: [ChartNote] = []
    for (i, n) in list.enumerated() {
        guard let name = n["piece"] as? String, let piece = DrumPiece(rawValue: name) else { fail("note \(i + 1): unknown drum '\(n["piece"] ?? "")'") }
        var c = ChartNote(pos: place(n, "note \(i + 1)"), piece: piece, velocity: (n["velocity"] as? NSNumber)?.intValue ?? 96)
        if let st = n["sticking"] as? String {
            guard st.range(of: "^[RLB]$", options: [.regularExpression, .caseInsensitive]) != nil else { fail("note \(i + 1): sticking is R, L or B") }
            c.sticking = st.uppercased()
        }
        if let g = (n["grace"] as? NSNumber)?.intValue, g > 0 { c.grace = min(4, g) }
        if let t = (n["tremolo"] as? NSNumber)?.intValue { c.tremolo = max(0, min(4, t)); c.length = (n["length"] as? NSNumber)?.doubleValue ?? 1 }
        else if let l = (n["length"] as? NSNumber)?.doubleValue { c.length = l }
        if let m = n["marks"] as? [String] {
            let bad = m.filter { !allowed.contains($0) }
            guard bad.isEmpty else { fail("note \(i + 1): unknown marks \(bad) (known: \(allowed.sorted().joined(separator: ", ")))") }
            if !m.isEmpty { c.marks = m }
        }
        out.append(c)
    }
    // onto the grid the chart is written in, a beat at a time
    let snapped = Quantizer.quantize(out.map(\.pos))
    for i in out.indices { out[i].pos = snapped[i] }
    let dirs = (obj?["directions"] as? [[String: Any]]).map { $0.enumerated().map { i, d -> ChartDirection in
        let kind = d["kind"] as? String ?? "words"
        guard ["dynamics", "words", "wedge"].contains(kind) else { fail("direction \(i + 1): kind is dynamics, words or wedge") }
        return ChartDirection(pos: place(d, "direction \(i + 1)"), kind: kind, text: d["text"] as? String ?? "")
    } }
    let secs = (obj?["sections"] as? [[String: Any]]).map { $0.compactMap { d -> ChartSection? in
        guard let b = (d["bar"] as? NSNumber)?.intValue, let l = d["label"] as? String else { return nil }
        return ChartSection(bar: b - 1, label: l)
    } }
    return ChartFile(notes: out, directions: dirs, sections: secs)
}

/// "7/8" → a time signature
func meterArg(_ s: String) -> MeterChange? {
    let p = s.trimmingCharacters(in: .whitespaces).split(separator: "/").compactMap { Int($0) }
    guard p.count == 2, p[0] > 0, [1, 2, 4, 8, 16, 32].contains(p[1]) else { return nil }
    return MeterChange(bar: 0, beats: p[0], beatType: p[1])
}

/// "1:4/4, 9:7/8" (bars as printed) → time signature changes
func metersArg(_ s: String) -> [MeterChange] {
    s.split(separator: ",").map { item in
        let kv = item.split(separator: ":")
        guard kv.count == 2, let b = Int(kv[0].trimmingCharacters(in: .whitespaces)), b >= 1, var m = meterArg(String(kv[1])) else {
            fail("time signatures: \"1:4/4, 9:7/8\" (bar:time)")
        }
        m.bar = b - 1
        return m
    }
}

/// "1:96, 17.3:120" (bar, or bar.beat, as printed : BPM) → tempo changes
func tempoArg(_ s: String, bars map: BarMap) -> [TempoChange] {
    s.split(separator: ",").map { item in
        let kv = item.split(separator: ":")
        guard kv.count == 2, let bpm = Double(kv[1].trimmingCharacters(in: .whitespaces)) else { fail("tempo: \"1:96, 17:120\" (bar or bar.beat : BPM)") }
        let at = kv[0].trimmingCharacters(in: .whitespaces).split(separator: ".")
        guard let b = Int(at[0]), b >= 1 else { fail("tempo: bars start at 1") }
        let beat = at.count > 1 ? (Double(at[1]) ?? 1) : 1
        return TempoChange(pos: map.start(b - 1) + beat - 1, bpm: bpm)
    }.sorted { $0.pos < $1.pos }
}

func takesCommand(_ rest: [String]) {
    let only = value("--song", rest).map { songArg($0) }
    let onlyID = only.flatMap { try? $0.song().id }
    var rows: [[String: Any]] = []
    for f in TakeStore.list() {
        guard let t = try? f.load() else { continue }
        if let id = onlyID, t.song?.id != id { continue }
        var r: [String: Any] = ["take": f.url.lastPathComponent, "mode": t.mode.rawValue, "seconds": Int(t.duration.rounded()),
                                "hits": t.hits.count, "video": t.video != nil]
        if let a = Analyzer.analyze(t) {
            r["inTime"] = Int((a.overall.inTime * 100).rounded()); r["meanMs"] = (a.overall.meanMs * 10).rounded() / 10
            r["spreadMs"] = (a.overall.sdMs * 10).rounded() / 10; r["bpm"] = (a.bpm * 10).rounded() / 10
        }
        if let ref = t.song, let sf = SongLibrary.folder(forSongID: ref.id), let s = try? sf.song() {
            r["song"] = sf.url.lastPathComponent
            if let c = sf.currentChart(), let cmp = ChartCompare.compare(take: t, chart: c, song: s) {
                let exp = cmp.bars.reduce(0) { $0 + $1.expected }, ok = cmp.bars.reduce(0) { $0 + $1.matched }
                r["bars"] = cmp.bars.count; r["notesRight"] = exp > 0 ? Int((Double(ok) / Double(exp) * 100).rounded()) : 0
                r["worstBars"] = cmp.bars.filter { $0.errorRate > 0.25 }.sorted { $0.errorRate > $1.errorRate }.prefix(6).map { $0.bar + 1 }
            }
        }
        rows.append(r)
    }
    if rest.contains("--json") { printJSON(rows); return }
    for r in rows {
        var line = "\(r["take"]!)  \(r["seconds"]!)s  \(r["mode"]!)"
        if let s = r["song"] { line += "  \(s)" }
        if let i = r["inTime"] { line += "  \(i)% in time, \(r["meanMs"]!) ms ±\(r["spreadMs"]!)" }
        if let n = r["notesRight"] { line += "  · \(n)% of the chart's notes over \(r["bars"]!) bars" }
        if let w = r["worstBars"] as? [Int], !w.isEmpty { line += "  · hardest bars \(w.map(String.init).joined(separator: ", "))" }
        print(line)
    }
}

func statusCommand(_ rest: [String]) {
    // --quiet-outside: for a hook that runs in every Codex session — print nothing outside the library
    if rest.contains("--quiet-outside") {
        let here = URL(filePath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
        let lib = Paths.takesRoot.resolvingSymlinksInPath().path
        guard here == lib || here.hasPrefix(lib + "/") else { return }
    }
    PlayerFiles.ensure()
    let songs = SongLibrary.list()
    let takes = TakeStore.list()
    print("localdrum: \(songs.count) songs and charts, \(takes.count) takes · library \(Paths.takesRoot.path)")
    print("player files: \(PlayerFiles.profile.path) (profile) · \(PlayerFiles.journal.path) (journal)")
    if let c = AppContext.load() {
        var s = "on screen: \(c.page)"
        if let name = c.song {
            s += " — \(c.title ?? name) [\(name)]"
            if let l = c.line { s += ", \(l == "mine" ? "my chart" : (l == "take" ? "take chart" : "song's chart"))" }
            if let v = c.version { s += " v\(v)" }
            if let v = c.comparing { s += ", comparing with v\(v)" }
            if let b = c.selectedBar { s += ", bar \(b) selected" }
            if let b = c.playheadBar { s += ", playhead bar \(b)" }
        }
        if let t = c.take { s += " — take \(t)" }
        if let sp = c.space {
            s += " — space \(sp)"
            if let d = c.day { s += ", day \(d)" }
            if let b = c.block { s += ", practising block \(b)" }
        }
        print(s)
    }
    if rest.contains("--brief") { return }
    for f in songs.prefix(30) {
        guard let s = try? f.song() else { continue }
        print("  \(f.url.lastPathComponent)  \(s.title) · v\(s.currentVersion ?? 0) of \(f.versions().count)\(f.hasAudio ? "" : " · no audio")")
    }
}
