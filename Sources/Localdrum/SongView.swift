import LocaldrumKit
import SwiftUI

/// A song: its chart (your version of the drum part), changes waiting for you to accept or reject, the places that
/// keep going wrong with exercises for them, the chart's history, and the takes played along with it.
struct SongView: View {
    @Environment(AppModel.self) private var model
    let folder: SongFolder
    @State private var data: SongData?
    @State private var barWidth = 56.0
    @State private var selectedBar: Int?

    @State private var pickFile = false
    @State private var noGaps = false
    /// chart · review · versions · takes
    @State private var tab = ProcessInfo.processInfo.environment["LOCALDRUM_TAB"] ?? "chart"       // (LOCALDRUM_TAB: checking the UI)
    @AppStorage("showTroubleHighlights") private var showTroubleHighlights = true
    @AppStorage("songChartStyle") private var style = "notation"

    /// which chart the page shows: the song's (made from its audio) or mine (made from my takes)
    private enum ChartSource: Hashable {
        case song, mine, take(String)
    }
    @State private var sourceSelection: ChartSource = .song
    private var line: SongLibrary.Line { sourceSelection == .song ? .song : .mine }

    private func selectChart(_ source: ChartSource) {
        preview = nil
        sourceSelection = source
        tab = "chart"
    }
    /// a version of the song's chart being looked at (and compared with the one in use) before using it
    @State private var preview: Int? = ProcessInfo.processInfo.environment["LOCALDRUM_COMPARE"].flatMap { Int($0) }   // (checking the UI)

    struct SongData {
        var song: Song
        /// the chart shown: the song's (or its draft) or mine
        var chart: Chart?
        /// the song's own chart, always (to compare against)
        var songChart: Chart?
        var myChart: Chart?
        /// the version in use of the chart shown (what a looked-at version is compared with)
        var inUse: Chart?
        var isDraft: Bool
        var audio: AudioChart?
        var versions: [Chart]
        var book: ProposalBook
        var takes: [(TakeFolder, Take, TakeVsChart?)]
        var spots: [TroubleSpot]
        var recordings: [SongRecording] = []
        var takeName: String? = nil
    }

    var body: some View {
        Group {
            if let d = data {
                // one scrolling area at a time: the chart under the player, or one list (review, versions, takes)
                VStack(alignment: .leading, spacing: 14) {
                    header(d)
                    if let f = model.lastSongTake, let row = d.takes.first(where: { $0.0 == f }) { lastTakeBanner(d, row.0, row.1) }
                    tabs(d)
                    switch tab {
                    case "review" where d.book.pending.count + d.spots.count > 0: list { if !d.book.pending.isEmpty { proposals(d) }; if !d.spots.isEmpty { trouble(d) }
 }
                    case "recordings": list { recordingsList(d) }
                    case "takes": list { takesList(d) }
                    default: chartTimeline(d)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .navigationTitle(d.song.title)
                .toolbar {
                    ToolbarItem { chartMenu(d) }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: "\(model.songsRevision)-\(model.chartMaker.revision)-\(sourceSelection)-\(preview ?? 0)") { data = load() }
        // what's on screen, for the agent: this song, the chart and version shown, the selected bar, the playhead
        .task(id: "\(data?.chart?.version ?? -1)-\(data?.inUse?.version ?? -1)-\(line == .mine)-\(data?.takeName ?? "")-\(selectedBar ?? -1)") {
            publishStage()
            while !Task.isCancelled {
                publishContext()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: sourceSelection) {
            preview = nil
            tab = "chart"
        }
        .fileImporter(isPresented: $pickFile, allowedContentTypes: [.audio]) { r in
            if case let .success(url) = r {
                let ok = url.startAccessingSecurityScopedResource()
                model.chartMaker.analyseFile(url, for: folder)
                if ok { DispatchQueue.main.asyncAfter(deadline: .now() + 600) { url.stopAccessingSecurityScopedResource() } }
            }
        }
    }

    /// "transcribed by …" only for charts taken down from a recording (not written, imported or exercises)
    private var credit: String? { folder.hasAudio ? model.settings.yourName : nil }

    /// The iPad on the stand shows this chart, its cursor and the player's state.
    private func publishStage() {
        guard let d = data, let chart = d.chart, let player = model.chartPlayer else { return }
        let song = d.song
        let json = NotationView.payloadJSON(bars: NotationView.bars(chart: chart, song: song, pending: [], trouble: []),
                                            beatsPerBar: song.beatsPerBar, selected: selectedBar, beats: song.beats,
                                            info: NotationView.info(song: song, transcriber: credit),
                                            sections: ScoreMarks.sections(chart, bars: song.bars, barCount: song.barCount))
        let title = song.title, artist = song.artist, folderURL = folder.url
        model.stage.source = { [weak player] in
            let p = player
            let screen = Stage.Screen(title: title, subtitle: artist.isEmpty ? nil : artist, notation: json, playing: p?.isPlaying ?? false)
            let clock = Stage.Clock(pos: p?.position ?? 0, playing: p?.isPlaying ?? false, speed: p?.followsMusicApp == true ? 1 : (p?.speed ?? 1),
                                    loop: p?.loop.map { [$0.lowerBound, $0.upperBound] },
                                    visible: (p?.isPlaying ?? false) || (p?.position ?? 0) > 0.01)
            _ = folderURL
            return (screen, clock)
        }
    }

    private func publishContext() {
        guard let d = data else { return }
        let player = model.chartPlayer!
        let at = player.position
        let bar = d.song.grid.map { d.song.bars.bar(at: $0.position(at: at)) + 1 }
        let shown = d.chart?.version, inUse = d.inUse?.version
        model.agentLink.publish(AppContext(page: "song", song: folder.url.lastPathComponent, title: d.song.title, artist: d.song.artist,
                                           line: d.takeName != nil ? "take" : (line == .mine ? "mine" : "song"), version: inUse ?? shown,
                                           comparing: shown != inUse ? shown : nil, selectedBar: selectedBar.map { $0 + 1 },
                                           playheadBar: player.isPlaying || at > 0.01 ? bar : nil,
                                           playheadSeconds: player.isPlaying || at > 0.01 ? (at * 10).rounded() / 10 : nil, take: d.takeName))
    }

    private func load() -> SongData? {
        guard let song = try? folder.song() else { return nil }
        let shown = SongLibrary.displayChart(folder)
        let chart = shown?.chart
        let takes = SongLibrary.takes(forSongID: song.id).map { f, t in
            (f, t, chart.flatMap { ChartCompare.compare(take: t, chart: $0, song: song) })
        }
        let spots = (shown?.isDraft == false ? chart : nil).map { Coach.troubleSpots(takes.compactMap(\.2), song: song, chart: $0) } ?? []
        let mine = folder.currentMyChart()
        let recs = folder.recordings()
        if case let .take(name) = sourceSelection {
            let row = takes.first { $0.0.url.lastPathComponent == name }
            let score = row.flatMap { try? folder.takeChart($0.1, name: name) }
            return SongData(song: song, chart: score, songChart: chart, myChart: mine, inUse: score,
                            isDraft: false, audio: folder.audioChart(), versions: [], book: ProposalBook(),
                            takes: takes, spots: [], recordings: recs, takeName: name)
        }
        if line == .mine, let mine {
            let shownMine = preview.flatMap(folder.myChart) ?? mine
            return SongData(song: song, chart: shownMine, songChart: chart, myChart: mine, inUse: mine, isDraft: false, audio: folder.audioChart(),
                            versions: folder.myVersions().compactMap(folder.myChart).reversed(), book: folder.myProposals(),
                            takes: takes, spots: [], recordings: recs)
        }
        let shownSong = (shown?.isDraft == false ? preview.flatMap(folder.chart) : nil) ?? chart
        let displayed = song.displaying(pickup: shownSong?.pickup, replacing: chart?.pickup)
        return SongData(song: displayed, chart: shownSong, songChart: chart, myChart: mine, inUse: chart, isDraft: shown?.isDraft ?? false,
                        audio: folder.audioChart(), versions: folder.versions().compactMap(folder.chart).reversed(),
                        book: preview == nil ? folder.proposals() : ProposalBook(), takes: takes, spots: preview == nil ? spots : [],
                        recordings: recs)
    }

    /// Where a version came from, in a few words: "Recording 2", "your take of Dec 3", "an audio file"…
    private func source(_ c: Chart, _ d: SongData) -> String {
        if let r = c.recording { return "Recording \(r)" }
        if c.message.hasPrefix("Made from the song's audio") { return "Recording 1" }       // charts from before numbering
        if c.message.hasPrefix("Made again") { return d.recordings.first(where: \.inUse).map { "Recording \($0.number)" } ?? "the recording" }
        if c.message.hasPrefix("From your take"), let name = c.message.split(separator: " ").last,
           let t = d.takes.first(where: { $0.0.url.lastPathComponent == String(name) }) { return "your take of \(Format.date(t.1.createdAt))" }
        return c.message
    }

    // MARK: tabs

    private func tabs(_ d: SongData) -> some View {
        let review = d.book.pending.count + d.spots.count
        return Picker("", selection: $tab) {
            Text("Chart").tag("chart")
            if review > 0 { Text("Review · \(review)").tag("review") }
            if folder.hasAudio { Text("Recordings").tag("recordings") }
            Text(d.takes.isEmpty ? "Takes" : "Takes · \(d.takes.count)").tag("takes")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private func list<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content() }
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        }
    }

    private func emptyNote(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    // MARK: header

    private func header(_ d: SongData) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(d.song.title).font(.largeTitle.weight(.semibold))
            HStack(spacing: 14) {
                Label(d.song.artist, systemImage: "person")
                if let bpm = ChartPlayer.baseTempo(for: d.song) {
                    let speed = model.chartPlayer?.playbackSpeed(for: d.song) ?? 1
                    let tempo = (bpm * speed).formatted(.number.precision(.fractionLength(0...2)))
                    Label("\(tempo) BPM", systemImage: "metronome")
                }
                Label("\(d.song.barCount) bars", systemImage: "square.grid.4x3.fill")
                if model.nowPlaying?.id == d.song.id {
                    Label("Playing now", systemImage: "music.note").foregroundStyle(.tint)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            chartStatus(d).padding(.top, 6)
        }
    }

    /// Where the chart stands, and what you can do about it.
    @ViewBuilder
    private func chartStatus(_ d: SongData) -> some View {
        let cm = model.chartMaker
        let charting = cm.songID == d.song.id && (cm.isListening || cm.phase == .making)
        let pct = charting ? cm.progress : (model.recordedShare(folder) ?? 0)
        if line == .song && (d.isDraft || d.chart == nil) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cm.phase == .making && charting ? "Making the chart"
                         : charting ? "Recording the song — \(Format.percent(pct))"
                         : (pct > 0 ? "Recorded \(Format.percent(pct)) of the song" : "No chart yet"))
                        .font(.headline)
                    if cm.phase == .making && charting { ProgressView().progressViewStyle(.linear).frame(width: 260) }
                    else { ProgressView(value: pct).frame(width: 260) }
                    Text(cm.phase == .making && charting ? ((cm.working ?? "Working") + "… about a minute")
                         : "Play the song in Spotify once, start to end (skipping around is fine). When the whole song is recorded, its chart is made from the recording.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if charting {
                    Button("Stop") { cm.stop() }
                } else if model.nowPlaying?.id == d.song.id {
                    Button(pct > 0 ? "Continue" : "Make a Chart") { model.makeChart() }.buttonStyle(.borderedProminent)
                }
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        } else if line == .song {
            chartedStatus(d)
        }
    }

    /// A song with a chart: chart it again from its recording (a new version to compare), or record what the
    /// recording is missing first.
    @ViewBuilder
    private func chartedStatus(_ d: SongData) -> some View {
        let cm = model.chartMaker
        let mine = cm.songID == d.song.id
        let missing = cm.missing(folder)
        if let p = preview, let cur = d.inUse?.version, p != cur {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Comparing v\(p) with v\(cur), the one in use").font(.headline)
                    HStack(spacing: 16) {
                        Label { Text("only in v\(p)") } icon: { Circle().fill(Color(red: 0.12, green: 0.62, blue: 0.34)).frame(width: 9, height: 9) }
                        Label { Text("only in v\(cur)") } icon: { Circle().stroke(Color.red.opacity(0.8), lineWidth: 1.5).frame(width: 9, height: 9) }
                    }
                    .font(.callout)
                }
                Spacer()
                Button("Done") { preview = nil }
                Button("Use v\(p)") { model.revert(folder, to: p, line: line); preview = nil }.buttonStyle(.borderedProminent)
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        } else if mine && cm.phase == .making {
            statusBox(title: "Making a new chart", detail: (cm.working ?? "Working") + "… about a minute. It becomes a new version; the one in use stays until you switch.") {
                ProgressView().controlSize(.small)
            }
        } else if let missing, !missing.isEmpty {
            let pct = model.recordedShare(folder) ?? 0
            statusBox(title: "Recording \((d.recordings.map(\.number).max() ?? 0) + 1) — \(Format.percent(pct))",
                      detail: "Still missing \(missing.prefix(3).map { "\(PositionLabel.clock($0.lowerBound))–\(PositionLabel.clock($0.upperBound))" }.joined(separator: ", "))\(missing.count > 3 ? "…" : ""). Play that in Spotify, to the end of the song; then a new chart is made from it.") {
                if mine && cm.isListening { Button("Stop") { cm.stop() } }
                else if model.nowPlaying?.id == d.song.id { Button("Continue") { model.makeChart() }.buttonStyle(.borderedProminent) }
            }
        } else if line == .song, let new = d.versions.first, new.version != d.song.currentVersion, new.parent == d.song.currentVersion {
            statusBox(title: "New chart ready: v\(new.version), from \(source(new, d))",
                      detail: "Compare it with v\(d.song.currentVersion ?? 0), the one in use. Every version is kept.") {
                Button("Compare") { preview = new.version; tab = "chart" }
                Button("Use It") { model.revert(folder, to: new.version, line: .song) }.buttonStyle(.borderedProminent)
            }
        }
    }

    /// Export, and other ways to get a chart (recording again lives under Recordings).
    private func chartMenu(_ d: SongData) -> some View {
        Menu {
            Section("Export this chart") {
                Button("PDF…") {
                    if let c = d.chart { ScoreExport.export(.pdf, song: d.song, chart: c, mine: line == .mine, transcriber: credit) }
                }
                Button("MusicXML… (MuseScore, Dorico, Sibelius)") {
                    if let c = d.chart {
                        ScoreExport.export(ScoreExport.musicXMLType, song: d.song, chart: c, mine: line == .mine, transcriber: credit)
                    }
                }
            }
            .disabled(d.chart == nil || d.isDraft)
            AddToSpaceMenu(item: folder.url.lastPathComponent, take: false)
            if folder.hasAudio && line == .song && !d.isDraft && d.chart != nil {
                Button("Transcribe with Agent") {
                    model.transcribeWithAgent(folder)
                }
                .help("Check the recording and drum stem section by section and propose a version to compare")
            }
            Section("Other ways to get a chart") {
                Button("From an Audio File of This Song…") { pickFile = true }
                if !d.takes.isEmpty {
                    Menu("From My Playing") {
                        ForEach(d.takes, id: \.0) { f, t, _ in
                            Button(t.title ?? Format.date(t.createdAt)) { model.chartFromTake(f, in: folder) }
                        }
                    }
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .help("Export the chart, or get one another way")
    }

    private func statusBox<A: View>(title: String, detail: String, @ViewBuilder action: () -> A) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: chart

    private func chartPicker(_ d: SongData) -> some View {
        Picker("Chart", selection: $sourceSelection) {
            Text("Song's chart").tag(ChartSource.song)
            Text("My chart").tag(ChartSource.mine).disabled(d.myChart == nil)
            if !d.takes.isEmpty {
                Divider()
                ForEach(d.takes, id: \.0) { f, t, _ in
                    Text("My take · \(Format.takeLabel(t))")
                        .tag(ChartSource.take(f.url.lastPathComponent))
                }
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .help("Choose the song, your edited chart, or one performance. Audio tracks are selected separately.")
    }

    private func chartTimeline(_ d: SongData) -> some View {
        let song = d.song
        let grid = song.grid
        let bpb = song.beatsPerBar
        let notes: [(Double, Lane, Int, TimingGrade?)] = grid.map { g in
            (d.chart?.notes ?? []).map { (g.time(atPosition: $0.pos), $0.piece.lane, $0.velocity, nil) }
        } ?? []
        let map = song.bars
        let lines: [LaneCanvas.GridLine] = song.beats.enumerated().map { i, t in
            .init(t: t, kind: abs(Double(i) - map.start(map.bar(at: Double(i)))) < 1e-6 ? .bar : .beat)
        }
        let pendingBars = Set(d.book.pending.map(\.bar))
        let troubleBars = Set(d.spots.flatMap { $0.firstBar..<($0.firstBar + $0.bars) })
        let duration = max(1, song.duration)
        // start a little before the first charted bar (songs often have an intro you don't play)
        let firstBar = (d.chart?.notes.first?.pos).map { max(0, map.bar(at: $0) - 2) } ?? 0
        let from = grid.map { max(0, $0.time(atPosition: map.start(firstBar))) } ?? 0
        let barSeconds = song.bpm.map { 60 / $0 * Double(bpb) } ?? 2
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                chartPicker(d)
                if let c = d.chart, !d.isDraft, d.takeName == nil { versionMenu(c, d) }
                Picker("", selection: $style) {
                    Text("Notation").tag("notation")
                    Text("Lanes").tag("lanes")
                }
                .pickerStyle(.segmented)
                .fixedSize()
                if d.isDraft { Text("still being written").foregroundStyle(.secondary) }
                Spacer()
                // what the tints mean — only the ones on this chart, and only if there's room
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        if !d.book.pending.isEmpty { swatch(Color.accentColor.opacity(0.15), "Changes to review") }
                        if line == .mine { swatch(Color.purple.opacity(0.18), "Differs from the song's chart") }
                    }
                    Color.clear.frame(width: 0, height: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !d.spots.isEmpty {
                    Toggle(isOn: $showTroubleHighlights) {
                        Label("Trouble spots", systemImage: "highlighter")
                    }
                    .toggleStyle(.button)
                    .tint(.orange)
                    .fixedSize()
                    .help("Show or hide orange highlights. Practice suggestions stay in Review.")
                }
                if style == "lanes" {
                    Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                    Slider(value: $barWidth, in: 16...160).frame(width: 140)
                    Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
                }
            }
            if d.takeName != nil {
                Text(d.chart == nil ? "No chart available for this take. Check the beat grid and recorded hits." :
                     "This take only · \(d.chart?.notes.count ?? 0) notes aligned to the song. Purple marks bars that differ from the song.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if line == .mine {
                Text("Your chart — built from your takes. Bars that differ from the song's chart are purple; your newer takes propose changes under Review. The song's chart is never changed.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let chart = d.chart { Transport(song: song, chart: chart, folder: folder, line: line, isTakeChart: d.takeName != nil) }
            if style == "notation", let chart = d.chart {
                let player = model.chartPlayer!
                let speed = player.playbackSpeed(for: song)
                NotationView(bars: NotationView.bars(chart: chart, song: song, pending: pendingBars, trouble: troubleBars,
                                                     differs: line == .mine && preview == nil ? Self.differingBars(chart, d.songChart, bars: map) : [],
                                                     against: preview != nil && d.chart?.version != d.inUse?.version ? d.inUse : nil,
                                                     speed: speed),
                             beatsPerBar: bpb,
                             info: NotationView.info(song: song, transcriber: credit, speed: speed),
                             sections: ScoreMarks.sections(chart, bars: map, barCount: song.barCount),
                             selected: selectedBar,
                             showTroubleHighlights: showTroubleHighlights,
                             beats: song.beats,
                             clock: { .init(pos: player.position, playing: player.isPlaying && !player.followsMusicApp || player.isPlaying,
                                            speed: player.followsMusicApp ? 1 : player.speed, loop: player.loop,
                                            visible: player.isPlaying || player.position > 0.01) },
                             onSelect: { b in
                                 selectedBar = b
                                 if let g = grid { player.seek(to: max(0, g.time(atPosition: map.start(b)))) }
                             },
                             onSpace: { player.toggle() })
                    .frame(minHeight: 280, maxHeight: .infinity)                  // the rest of the window; it scrolls itself
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
            } else {
            GeometryReader { geo in
                ScrollView(.horizontal) {
                    let width = max(geo.size.width, 90 + CGFloat((duration - from) / barSeconds) * barWidth)
                    Canvas { ctx, size in
                        let x0: CGFloat = 78, w = size.width - x0 - 12
                        func x(_ t: Double) -> CGFloat { x0 + CGFloat((t - from) / (duration - from)) * w }
                        if let g = grid {
                            for bar in firstBar..<max(firstBar, song.barCount) {
                                let a = x(g.time(atPosition: map.start(bar))), b = x(g.time(atPosition: map.end(bar)))
                                let r = CGRect(x: a, y: 0, width: b - a, height: size.height)
                                if showTroubleHighlights && troubleBars.contains(bar) { ctx.fill(Path(r), with: .color(.orange.opacity(0.18))) }
                                if let audio = d.audio, d.isDraft || d.chart == nil, !audio.isCovered((g.time(atPosition: map.start(bar)) + g.time(atPosition: map.end(bar))) / 2) {
                                    ctx.fill(Path(r), with: .color(.secondary.opacity(0.10)))        // not heard yet
                                }
                                if pendingBars.contains(bar) { ctx.fill(Path(r), with: .color(.accentColor.opacity(0.15))) }
                                if bar == selectedBar { ctx.stroke(Path(r.insetBy(dx: 1, dy: 1)), with: .color(.accentColor), lineWidth: 2) }
                                if (b - a) > 18 || bar % 4 == 0 {
                                    ctx.draw(Text("\(bar + 1)").font(.caption2).foregroundStyle(.secondary),
                                             at: CGPoint(x: a + 3, y: 2), anchor: .topLeading)
                                }
                            }
                        }
                        LaneCanvas.draw(ctx: ctx, size: size, from: from, to: duration, now: nil, hits: notes, grid: lines, labelWidth: x0)
                    }
                    .frame(width: width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { p in
                        guard let g = grid else { return }
                        let t = from + (Double(p.x) - 78) / Double(width - 90) * (duration - from)
                        let bar = map.bar(at: g.position(at: t))
                        selectedBar = bar >= 0 ? bar : nil
                    }
                }
            }
            .frame(height: 260)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
            }
            if let bar = selectedBar, let chart = d.chart, !d.isDraft {
                HStack {
                    Text("Bar \(bar + 1)").font(.headline)
                    Text("\(chart.notes(inBar: bar, bars: map).count) notes").foregroundStyle(.secondary)
                    Spacer()
                    Button { model.askAgent("Bar \(bar + 1) of this chart: ") } label: { Label("Ask the agent", systemImage: "sparkles") }
                        .help("Ask your agent about this bar (it sees the chart, the version and this bar)")
                    Button("Practise this bar") {
                        model.startExercise(Exercise(song: song, chart: chart, firstBar: bar, bars: 1, speed: 0.7, lanes: .all))
                    }
                    Button("Practise 2 bars") {
                        model.startExercise(Exercise(song: song, chart: chart, firstBar: bar, bars: 2, speed: 0.7, lanes: .all))
                    }
                }
            }
        }
    }

    /// Bars where my chart and the song's chart differ.
    static func differingBars(_ a: Chart, _ b: Chart?, bars map: BarMap) -> Set<Int> {
        guard let b else { return [] }
        let bars = Set(a.notes.map { map.bar(at: $0.pos) }).union(b.notes.map { map.bar(at: $0.pos) })
        return Set(bars.filter { BarProposal.hash(a.notes(inBar: $0, bars: map)) != BarProposal.hash(b.notes(inBar: $0, bars: map)) })
    }

    private func swatch(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 12, height: 10); Text(t) }
    }

    // MARK: proposals

    private func proposals(_ d: SongData) -> some View {
        let byBar = Dictionary(grouping: d.book.pending, by: \.bar)
        let trouble = Set(d.spots.flatMap { $0.firstBar..<($0.firstBar + $0.bars) })
        let safe = byBar.filter { !trouble.contains($0.key) }.values.compactMap { $0.max { $0.takes.count < $1.takes.count } }
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Changes to review", line == .mine ? "Bars your newer takes played differently. Accept what you mean; reject slips so they never come back."
                         : "Bars the song's audio added later.")
            HStack(spacing: 8) {
                if !safe.isEmpty {
                    Button(safe.count == byBar.count ? "Accept All" : "Accept \(safe.count) Safe") {
                        // per bar, the version most takes agree on — but not bars that also keep going wrong
                        model.acceptProposals(safe.map(\.id), in: folder, line: line)
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Accepts every bar except those that also show up under “Keeps going wrong” — decide those one by one.")
                }
                Button("Reject All", role: .destructive) { model.rejectProposals(d.book.pending.map(\.id), in: folder, line: line) }
            }
            .controlSize(.small)
            ForEach(byBar.keys.sorted(), id: \.self) { bar in
                ForEach(byBar[bar] ?? []) { p in
                    ProposalRow(proposal: p, current: d.chart?.notes(inBar: bar, beatsPerBar: d.song.beatsPerBar) ?? [],
                                beatsPerBar: d.song.beatsPerBar, suspicious: trouble.contains(bar),
                                accept: { model.acceptProposals([p.id], in: folder, line: line) },
                                reject: { model.rejectProposals([p.id], in: folder, line: line) })
                }
            }
        }
    }

    // MARK: trouble spots

    private func trouble(_ d: SongData) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Keeps going wrong", "From your recent takes. Each exercise loops just those bars against the click.")
            ForEach(d.spots) { s in
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.bars == 1 ? "Bar \(s.firstBar + 1)" : "Bars \(s.firstBar + 1)–\(s.firstBar + s.bars)").font(.callout.weight(.semibold))
                    Text("\(s.problem) · \(s.badTakes) of \(s.takes) takes").font(.caption).foregroundStyle(.secondary)
                    FlowButtons(items: s.exercises.map { ex in ("\(Int((ex.speed * 100).rounded()))% · \(ex.lanes.name)", ex.notes.isEmpty, { model.startExercise(ex) }) })
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    // MARK: versions and recordings

    /// The version shown, and every version to look at (and compare with the one in use): "v2 · Recording 2".
    private func versionMenu(_ c: Chart, _ d: SongData) -> some View {
        let inUse = d.inUse?.version
        return Menu {
            ForEach(d.versions, id: \.version) { v in
                Button { preview = v.version == inUse ? nil : v.version } label: {
                    Text("v\(v.version) · \(source(v, d)) · \(Format.date(v.createdAt))\(v.version == inUse ? "  (in use)" : "")")
                }
            }
        } label: {
            // a long description (an agent's message) is cut short here; the menu and the tooltip have it whole
            let src = source(c, d)
            Text("v\(c.version) · \(src.count > 34 ? src.prefix(33) + "…" : src)\(c.version == inUse ? "" : " — comparing")")
        }
        .menuStyle(.button)
        .fixedSize()
        .help("v\(c.version): \(source(c, d)). Versions of this chart: pick one to compare it with the one in use, note by note.")
    }

    private func recordingsList(_ d: SongData) -> some View {
        let cm = model.chartMaker
        let charted = d.songChart != nil && !d.isDraft
        let inUse = d.recordings.first(where: \.inUse)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle("Recordings of the song", "Charts are made from the recording in use. Every recording is kept.")
                Spacer()
                Menu("Record Again") {
                    Button("Record the Whole Song") { cm.reopenRecording(folder, fromScratch: true); tab = "chart" }
                    Button("Record Only What's Missing") { if cm.reopenRecording(folder).isEmpty { noGaps = true } else { tab = "chart" } }
                        .disabled(inUse == nil)
                }
                .fixedSize()
                .disabled(cm.missing(folder) != nil)
            }
            if d.recordings.isEmpty { Text("No recording yet — play the song in Spotify.").font(.callout).foregroundStyle(.secondary) }
            VStack(spacing: 0) {
                ForEach(d.recordings.reversed()) { r in
                    let charts = d.versions.filter { source($0, d) == "Recording \(r.number)" }.map { "v\($0.version)" }
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text("Recording \(r.number)").font(.body.weight(.semibold))
                                if r.inUse { Text("In use").font(.caption.weight(.semibold)).foregroundStyle(.green) }
                            }
                            Text(Format.date(r.date) + (charts.isEmpty ? "" : " · charts \(charts.joined(separator: ", "))"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if r.inUse {
                            Button("Make a New Chart") { selectChart(.song); cm.remake(folder) }
                                .disabled(!charted || cm.phase == .making)
                                .help("Chart the song again from this recording — a new version; the one in use stays until you switch")
                        } else {
                            Button("Use This Recording") { try? folder.useRecording(r); model.refreshSongs(); data = load() }
                                .help("Make this the recording in use (its music and the song's drums are split again)")
                        }
                    }
                    .controlSize(.small)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    Divider()
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        }
        .alert("Nothing seems missing", isPresented: $noGaps) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This recording has no silent gaps. If part of the song still sounds missing, record the whole song again.")
        }
    }

    /// A section of the details panel: a title and one line of what it's for.
    private func sectionTitle(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: takes

    private func lastTakeBanner(_ d: SongData, _ f: TakeFolder, _ t: Take) -> some View {
        let report = TakeCorrection.notes(t, song: d.song, chart: d.isDraft ? nil : d.songChart,
                                          reference: TakeCorrection.reference(audio: d.audio?.notes, chart: d.songChart, grid: d.song.grid))?.report
        let name = f.url.lastPathComponent
        let pending = folder.myProposals().pending.filter { $0.takes.contains(name) }.count
        let started = folder.myChart(1)?.message.contains(name) == true && (d.myChart?.version ?? 0) <= 1
        return HStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your take is saved — \(t.hits.count) hits").font(.headline)
                Text((report.map { "Corrected: \($0.summary)." } ?? "")
                     + (started ? " It became your chart (My chart v1)."
                        : pending > 0 ? " \(pending) bar\(pending == 1 ? "" : "s") differ from your chart — see Review under My chart." : " It matches your chart."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Listen to My Version") { model.chartPlayer.listen(to: f, take: t, tightened: false) }
                .buttonStyle(.borderedProminent)
            Button("See Take Chart") { selectChart(.take(name)) }
            Button { model.lastSongTake = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(14)
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func takesList(_ d: SongData) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Your takes", "Record one with ● in the player, along with the song.")
            if d.takes.isEmpty { Text("No takes yet.").font(.callout).foregroundStyle(.secondary) }
            ForEach(d.takes, id: \.0) { f, t, cmp in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(Format.date(t.createdAt)).font(.callout.weight(.medium))
                        Spacer()
                        Button { model.selection = .take(f.url) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.borderless)
                            .help("Timing details")
                    }
                    if let cmp {
                        let exp = cmp.bars.map(\.expected).reduce(0, +), ok = cmp.bars.map(\.matched).reduce(0, +)
                        if exp > 0 {
                            Text("\(Format.percent(Double(ok) / Double(exp))) of the chart's notes · \(cmp.bars.count) bars · \(Format.duration(t.duration))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        Button("Show Chart") { selectChart(.take(f.url.lastPathComponent)) }
                        Button { model.chartPlayer.listen(to: f, take: t, tightened: false); tab = "chart" } label: { Label("Listen", systemImage: "play.fill") }
                            .help("Your drums with the song's music — kept in step with the song (your drift taken out), your feel kept")
                        Menu {
                            Button("As I Played It (in step with the song)") { model.exportVersion(f, tightened: false) }
                            Button("A Little Tighter (nudged halfway to the beat)") { model.exportVersion(f, tightened: true) }
                        } label: { Label("Export", systemImage: "square.and.arrow.up") }
                            .fixedSize()
                            .help("Save your version (the song's music + your drums) as an audio file")
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 6)
                Divider()
            }
        }
    }
}

/// One proposed bar: what the chart has now (grey) vs as you played it — added notes green, dropped notes red.
struct ProposalRow: View {
    let proposal: BarProposal
    let current: [ChartNote]
    let beatsPerBar: Int
    /// the bar also keeps going wrong: this may be a habit, not the song
    let suspicious: Bool
    let accept: () -> Void
    let reject: () -> Void

    var body: some View {
        let now = Set(current.map(\.key)), mine = Set(proposal.notes.map(\.key))
        let added = proposal.notes.filter { !now.contains($0.key) }
        let removed = current.filter { !mine.contains($0.key) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Bar \(proposal.bar + 1)").font(.callout.weight(.semibold))
                Text(current.isEmpty ? "new · \(proposal.notes.count) notes" : "+\(added.count) −\(removed.count)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Text("\(proposal.takes.count) take\(proposal.takes.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
            Canvas { ctx, size in
                let lanes = LaneCanvas.lanes
                let rowH = size.height / CGFloat(lanes.count)
                let start = Double(proposal.bar * beatsPerBar)
                func pt(_ n: ChartNote) -> CGPoint {
                    let i = lanes.firstIndex(of: n.piece.lane == .other ? .snare : n.piece.lane) ?? 0
                    return CGPoint(x: 6 + CGFloat((n.pos - start) / Double(beatsPerBar)) * (size.width - 12),
                                   y: rowH * (CGFloat(i) + 0.5))
                }
                for b in 0...beatsPerBar {
                    let x = 6 + CGFloat(b) / CGFloat(beatsPerBar) * (size.width - 12)
                    var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                    ctx.stroke(p, with: .color(.primary.opacity(b == 0 || b == beatsPerBar ? 0.3 : 0.12)), lineWidth: 1)
                }
                func dot(_ c: CGPoint, _ color: Color, filled: Bool) {
                    let r = CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)
                    if filled { ctx.fill(Path(ellipseIn: r), with: .color(color)) }
                    else { ctx.stroke(Path(ellipseIn: r), with: .color(color), lineWidth: 1.5) }
                }
                for n in current where mine.contains(n.key) { dot(pt(n), .secondary, filled: true) }
                for n in removed { dot(pt(n), .red, filled: false) }
                for n in added { dot(pt(n), .green, filled: true) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            if suspicious {
                Label("Also a bar that keeps going wrong. If your chart is right, reject this and practise the bar.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Reject", action: reject)
                Button("Accept", action: accept).buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(suspicious ? AnyShapeStyle(Color.orange.opacity(0.08)) : AnyShapeStyle(.background.secondary),
                    in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Small buttons that wrap onto more lines in a narrow column.
struct FlowButtons: View {
    let items: [(String, Bool, () -> Void)]
    var body: some View {
        let rows = stride(from: 0, to: items.count, by: 2).map { Array(items[$0..<min($0 + 2, items.count)]) }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 6) {
                    ForEach(rows[r].indices, id: \.self) { i in
                        let it = rows[r][i]
                        Button(it.0, action: it.2).disabled(it.1)
                    }
                }
            }
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
    }
}

extension Format {
    static func takeLabel(_ take: Take) -> String {
        "\(take.createdAt.formatted(date: .abbreviated, time: .standard)) · \(duration(take.duration))"
    }
}
