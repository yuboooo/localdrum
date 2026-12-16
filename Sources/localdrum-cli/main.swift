// localdrum — command line for people, agents and localcut.
//
//   localdrum list                         takes, newest first, with a one-line summary
//   localdrum analyze <take> [--json] [--strict|--relaxed]
//                                          timing report (overall, per drum, per bar)
//   localdrum export <take> [--to <dir>]   localcut hand-off: <stem>_beats.json, <stem>_drums.json, <stem>.mid
//                                          (default: <take>/localcut/)
//   localdrum path                         where takes and settings live
//   localdrum status [--brief]             library, what's on screen in the app, the player's files (agents: start here)
//   localdrum songs [--json]               songs and charts
//   localdrum chart evidence|show|versions|propose|new|import|export …
//                                          read a chart, change it (a new version, not in use), write or import one
//   localdrum space list|show|new|add|remove|plan …   spaces: things that belong together; optionally a plan
//   localdrum takes [--song <song>] [--json]
//                                          takes with timing and how much of the chart they got right
//
// <take> is a take folder, its name (or a prefix of it), or "latest". <song> is a song folder (or a prefix), part of
// its title, or "current" (on screen in the app). `localdrum chart` alone lists its subcommands.
import Foundation
import LocaldrumKit

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("localdrum: \(msg)\n".utf8))
    exit(1)
}

func takeArg(_ args: [String]) -> (TakeFolder, Take) {
    guard let ref = args.first(where: { !$0.hasPrefix("--") }) else { fail("which take? (folder, name or 'latest')") }
    guard let folder = TakeStore.find(ref) else { fail("no take '\(ref)' in \(Paths.takesRoot.path)") }
    do { return (folder, try folder.load()) } catch { fail("can't read \(folder.takeFile.path): \(error)") }
}

func strictness(_ args: [String]) -> Strictness {
    args.contains("--strict") ? .strict : args.contains("--relaxed") ? .relaxed : Settings.load().strictness
}

func value(_ flag: String, _ args: [String]) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func fmt(_ s: TimingStats) -> String {
    String(format: "%4d hits  %3.0f%% in time  %+6.1f ms  ±%5.1f ms  vel %3.0f ±%2.0f",
           s.count, s.inTime * 100, s.meanMs, s.sdMs, s.meanVelocity, s.sdVelocity)
}

let argv = Array(CommandLine.arguments.dropFirst())
let rest = Array(argv.dropFirst())
switch argv.first {
case "list":
    let takes = TakeStore.list()
    if takes.isEmpty { print("no takes yet in \(Paths.takesRoot.path)") }
    for f in takes {
        guard let t = try? f.load() else { continue }
        let a = Analyzer.analyze(t)
        print(String(format: "%@  %5.0fs  %-10@ %@%@", f.url.lastPathComponent, t.duration, t.mode.name,
                     a?.summary ?? "\(t.hits.count) hits", t.video == nil ? "" : "  [video]"))
    }

case "analyze":
    let (folder, take) = takeArg(rest)
    guard let a = Analyzer.analyze(take, strictness: strictness(rest)) else {
        fail("not enough to judge in \(folder.url.lastPathComponent) (\(take.hits.count) hits, \(take.clicks.count) clicks)")
    }
    if rest.contains("--json") {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        FileHandle.standardOutput.write((try? e.encode(a)) ?? Data())
        print()
    } else {
        print("\(folder.url.lastPathComponent) — \(take.mode.name), \(String(format: "%.0f", take.duration)) s")
        print(a.summary)
        print(String(format: "tempo %.1f BPM (start %.1f → end %.1f), grid 1/%d per beat, %@", a.bpm, a.bpmStart, a.bpmEnd,
                     a.subdivision, a.strictness.name))
        print("\nall        " + fmt(a.overall))
        for l in a.lanes { print(l.lane.name.padding(toLength: 11, withPad: " ", startingAt: 0) + fmt(l.stats)) }
        print("\nbar   start    bpm   in time   mean     spread")
        for b in a.bars {
            print(String(format: "%3d  %6.2f  %5.1f   %4.0f%%   %+6.1f   ±%5.1f", b.bar + 1, b.start, b.bpm,
                         b.stats.inTime * 100, b.stats.meanMs, b.stats.sdMs))
        }
    }

case "export":
    let (folder, take) = takeArg(rest)
    guard let a = Analyzer.analyze(take, strictness: strictness(rest)) else { fail("not enough to analyse") }
    let dir = value("--to", rest).map { URL(filePath: ($0 as NSString).expandingTildeInPath) } ?? folder.localcutDir
    do {
        for f in try LocalcutExport.write(take: take, analysis: a, to: dir) { print(f.path) }
        if let v = folder.videoURL(take) { print("video: \(v.path)") }
    } catch { fail("export failed: \(error)") }

case "clean-transcription":
    // dev: chart-maker output → beat grid + cleaned chart, written back as timed notes (to score with
    // transcriber/evaluate.py):  localdrum clean-transcription <in.json> <out.json> [beats-per-bar]
    guard rest.count >= 2, let data = try? Data(contentsOf: URL(filePath: rest[0])),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let raw = obj["notes"] as? [[String: Any]] else { fail("usage: clean-transcription <in.json> <out.json> [beats-per-bar]") }
    let bpb = rest.count > 2 ? Int(rest[2]) ?? 4 : 4
    let notes = raw.compactMap { n -> AudioNote? in
        guard let t = n["t"] as? Double, let p = (n["piece"] as? String).flatMap(DrumPiece.init(rawValue:)) else { return nil }
        return AudioNote(t: t, piece: p, velocity: n["velocity"] as? Int ?? 90, confidence: n["confidence"] as? Double ?? 0.5)
    }
    let duration = (notes.last?.t ?? 0) + 2
    guard let beats = ChartCleanup.beats(from: notes, duration: duration, beatsPerBar: bpb), let grid = Grid(beats: beats, subdivision: 4)
    else { fail("couldn't find a beat") }
    let chart = ChartCleanup.clean(notes, grid: grid, beatsPerBar: bpb)
    let out: [String: Any] = ["tempo_bpm": 60 * Double(beats.count - 1) / (beats.last! - beats.first!), "first_downbeat": beats.first { $0 >= 0 } ?? 0,
                              "notes": chart.map { ["t": grid.time(atPosition: $0.pos), "piece": $0.piece.rawValue] }]
    try? JSONSerialization.data(withJSONObject: out, options: .prettyPrinted).write(to: URL(filePath: rest[1]))
    print(String(format: "%d → %d notes, %.1f BPM", notes.count, chart.count, out["tempo_bpm"] as! Double))

case "path":
    print("takes:    \(Paths.takesRoot.path)")
    print("songs:    \(SongLibrary.root().path)")
    print("settings: \(Paths.settingsFile.path)")
    print("profile:  \(PlayerFiles.profile.path)")
    print("journal:  \(PlayerFiles.journal.path)")

case "status": statusCommand(rest)
case "songs": songsCommand(rest)
case "chart": chartCommand(rest)
case "takes": takesCommand(rest)
case "space": spaceCommand(rest)

default:
    print("""
    localdrum — practise on an e-drum kit, record, review, hand takes to localcut.
      localdrum list
      localdrum analyze <take> [--json] [--strict|--relaxed]
      localdrum export <take> [--to <dir>]
      localdrum path
      localdrum status [--brief]
      localdrum songs [--json]
      localdrum chart evidence|show|versions|propose|new|import|export …   (localdrum chart: details)
      localdrum takes [--song <song>] [--json]
      localdrum space list|show|new|add|remove|plan …   (localdrum space: details)
    <take>: a take folder, its name (or a prefix), or "latest".
    <song>: a song folder (or a prefix), part of its title, or "current".
    """)
    if let a = argv.first, !["help", "--help", "-h"].contains(a) { exit(2) }
}
