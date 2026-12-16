import Foundation
import LocaldrumKit

// Spaces, for the player and their agent: things that belong together (charts, songs, takes, notes); optionally a
// plan of days and timed blocks, and the sessions played from it.

/// A space: folder name (or a prefix), part of its title, or "current" (on screen in the app).
func spaceArg(_ ref: String?) -> SpaceFolder {
    let all = SpaceLibrary.list()
    let r = ref ?? "current"
    if r == "current" {
        guard let name = AppContext.load()?.space, let f = all.first(where: { $0.name == name }) else { fail("no space on screen; name one (localdrum space list)") }
        return f
    }
    if let f = all.first(where: { $0.name == r }) { return f }
    let p = all.filter { $0.name.hasPrefix(r) }
    if p.count == 1 { return p[0] }
    let t = all.filter { ((try? $0.load().title) ?? "").localizedCaseInsensitiveContains(r) }
    if t.count == 1 { return t[0] }
    fail(p.count + t.count > 1 ? "'\(r)' matches more than one space" : "no space '\(r)' (localdrum space list)")
}

func spaceCommand(_ rest: [String]) {
    let sub = rest.first
    let args = Array(rest.dropFirst())
    let positional = args.filter { !$0.hasPrefix("-") }
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; enc.dateEncodingStrategy = .iso8601
    switch sub {
    case "list":
        for f in SpaceLibrary.list() {
            guard let s = try? f.load() else { continue }
            let done = s.days.filter { s.isDone($0.day) }.count
            print("\(f.name)  \(s.title) · \(s.summary)" + (s.days.isEmpty ? "" : " · day \(min(s.days.count, done + 1)) of \(s.days.count) · \(s.sessions.count) sessions"))
        }

    case "show":
        let f = spaceArg(positional.first)
        guard let s = try? f.load() else { fail("can't read \(f.file.path)") }
        if args.contains("--json") {
            FileHandle.standardOutput.write((try? enc.encode(s)) ?? Data()); print(); return
        }
        print("\(s.title)\(s.about.map { " — \($0)" } ?? "")")
        print("folder \(f.url.path) · notes \(f.journal.path)")
        print("charts: \(s.charts.isEmpty ? "—" : s.charts.joined(separator: ", "))")
        print("takes: \(s.allTakes.isEmpty ? "—" : s.allTakes.joined(separator: ", "))")
        if s.days.isEmpty { print("no plan") }
        for d in s.days {
            print("\nday \(d.day)\(d.title.map { ": \($0)" } ?? "") · \(Int(d.minutes)) min\(s.isDone(d.day) ? " · done" : s.today?.day == d.day ? " · today" : "")")
            for b in d.blocks {
                var line = "  [\(b.id)] \(Int(b.minutes))' \(b.title)"
                if let c = b.chart { line += " · \(c)\(b.bars.map { " bars \($0)" } ?? "")" }
                if let v = s.nextBpm(b) { line += " · \(Int(v))\(b.targetBpm.map { "→\(Int($0))" } ?? "") BPM" }
                if let fo = b.focus { line += " · \(fo)" }
                print(line)
            }
        }
        for ss in s.sessions {
            print("\nsession day \(ss.day) · \(ISO8601DateFormatter.string(from: ss.startedAt, timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime])) · \(Int(ss.minutes.rounded())) min")
            for r in ss.blocks {
                print("  [\(r.block)] \(Int(r.minutes.rounded()))' \(Int(r.startBpm))→\(Int(r.endBpm)) BPM · clean \(r.cleanLoops)/\(r.loops)"
                      + (r.bestCleanBpm.map { " · best clean \(Int($0))" } ?? "") + (r.notesRight.map { " · \(Int(($0 * 100).rounded()))% notes" } ?? "")
                      + (r.take.map { " · take \($0)" } ?? ""))
            }
            if let n = ss.note, !n.isEmpty { print("  note: \(n)") }
        }

    case "new":
        // localdrum space new --title T [--about "what it is"]
        guard let title = value("--title", args) else { fail("usage: space new --title T [--about \"what it is\"]") }
        do { print(try SpaceLibrary.create(title: title, about: value("--about", args)).name) } catch { fail("\(error)") }

    case "plan":
        // localdrum space plan <space> <plan.json>: the days (and optionally title, about, materials) — sessions stay
        guard positional.count >= 2 else { fail("usage: space plan <space> <plan.json>") }
        let f = spaceArg(positional[0])
        guard var s = try? f.load() else { fail("can't read \(f.file.path)") }
        let url = URL(filePath: (positional[1] as NSString).expandingTildeInPath)
        guard let d = try? Data(contentsOf: url) else { fail("can't read \(positional[1])") }
        struct Plan: Decodable { var title: String?; var about: String?; var days: [Space.Day]?; var materials: [String]? }
        let plan: Plan
        do { plan = try JSONDecoder().decode(Plan.self, from: d) } catch { fail("\(positional[1]): \(error)") }
        let songs = Set(SongLibrary.list().map { $0.url.lastPathComponent })
        for day in plan.days ?? [] {
            for b in day.blocks {
                if let c = b.chart, !songs.contains(c) { fail("day \(day.day) block \(b.id): no chart '\(c)' (localdrum songs)") }
                if b.bars != nil && b.barRange == nil { fail("day \(day.day) block \(b.id): bars as printed, \"1-8\" or \"5\"") }
                if b.minutes <= 0 { fail("day \(day.day) block \(b.id): minutes > 0") }
            }
            let ids = day.blocks.map(\.id)
            if Set(ids).count != ids.count { fail("day \(day.day): block ids must differ") }
        }
        if let t = plan.title { s.title = t }
        if let g = plan.about { s.about = g }
        if let days = plan.days { s.days = days.sorted { $0.day < $1.day } }
        if let m = plan.materials { s.materials = m }
        do { try f.save(s); print("plan saved: \(s.days.count) days") } catch { fail("\(error)") }

    case "add", "remove":
        // localdrum space add|remove <space> <song or take>…
        guard positional.count >= 2 else { fail("usage: space \(sub!) <space> <song or take>…") }
        let f = spaceArg(positional[0])
        guard var s = try? f.load() else { fail("can't read \(f.file.path)") }
        let takes = TakeStore.list().map { $0.url.lastPathComponent }
        for r in positional.dropFirst() {
            if let t = takes.first(where: { $0 == r }) ?? (r == "latest" ? takes.first : nil) {
                if sub == "add" { if !s.takes.contains(t) { s.takes.append(t) } } else { s.takes.removeAll { $0 == t } }
            } else {
                let song = songArg(r).url.lastPathComponent
                if sub == "add" { if !s.materials.contains(song) { s.materials.append(song) } } else { s.materials.removeAll { $0 == song } }
            }
        }
        do { try f.save(s); print(s.summary) } catch { fail("\(error)") }

    default:
        print("""
        localdrum space list
        localdrum space show <space> [--json]          what's in it; its plan and sessions, if any; its notes file
        localdrum space new --title T [--about "what it is"]
        localdrum space add|remove <space> <song or take>…   put charts, songs, takes in it (or take them out)
        localdrum space plan <space> <plan.json>        a plan of days (optional; replaces the days, sessions stay)
        <space>: folder name (or prefix), part of the title, or "current" (on screen).
        plan.json: {"days": [{"day": 1, "title": "…", "blocks": [{"id": "d1-1", "title": "Warm-up", "chart": "<song folder>",
                    "bars": "1-8", "minutes": 5, "bpm": 80, "targetBpm": 96, "step": 4, "cleanLoops": 3, "focus": "relaxed wrists"}]}],
                    "about": "…", "materials": ["<song folder>"]}
        """)
        if let s = sub, !["help", "--help", "-h"].contains(s) { exit(2) }
    }
}
