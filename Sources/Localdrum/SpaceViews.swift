import LocaldrumKit
import SwiftUI

/// A space: what's in it — charts and songs, takes, notes — and, if it has one, its plan with **Start today**.
struct SpaceView: View {
    @Environment(AppModel.self) private var model
    let folder: SpaceFolder
    @State private var space: Space?
    @State private var journal = ""
    @State private var editingNotes = false
    @State private var shownDay: Int?

    var body: some View {
        Group {
            if let s = space {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        header(s)
                        if !s.days.isEmpty {
                            dayCard(s, s.days.first { $0.day == (shownDay ?? s.today?.day) } ?? s.days[0])
                            week(s)
                        }
                        charts(s)
                        takes(s)
                        notes(s)
                        if s.days.isEmpty { planOffer(s) }
                    }
                    .frame(maxWidth: 820, alignment: .leading)
                    .padding(.horizontal, 24).padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .navigationTitle(s.title)
            } else {
                ProgressView()
            }
        }
        .task(id: model.spacesRevision) { load() }
        .task(id: "\(folder.name)-\(shownDay ?? -1)") {
            // this space's own conversation; what's on screen, for it
            if let a = model.agents.current, model.showAgent { model.agentSession.start(a, in: folder.url) }
            model.agentLink.publish(AppContext(page: "space", space: folder.name, day: space?.days.isEmpty == false ? (shownDay ?? space?.today?.day) : nil))
        }
    }

    private func load() {
        space = try? folder.load()
        if !editingNotes { journal = (try? String(contentsOf: folder.journal, encoding: .utf8)) ?? "" }
    }

    private func header(_ s: Space) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(s.title).font(.largeTitle.weight(.semibold))
            if let g = s.about { Text(g).font(.title3).foregroundStyle(.secondary) }
            Text(s.summary).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func sectionTitle(_ t: String, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack { Text(t).font(.title3.weight(.semibold)); Spacer(); trailing() }
    }

    private func charts(_ s: Space) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Charts and songs") {
                Menu {
                    let inside = Set(s.charts)
                    ForEach(model.songs.filter { !inside.contains($0.url.lastPathComponent) }) { f in
                        Button((try? f.song().title) ?? f.url.lastPathComponent) { model.toggle(f.url.lastPathComponent, take: false, in: folder) }
                    }
                    Divider()
                    Button("New Chart…") { model.showNewChart = true }
                    Button("Import Chart…") { model.showImportChart = true }
                } label: { Label("Add", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            if s.charts.isEmpty {
                Text("Add charts and songs from the library (+, or right-click one there › Add to Space).").font(.callout).foregroundStyle(.secondary)
            }
            FlowRow(items: s.charts) { name in
                let f = model.songs.first { $0.url.lastPathComponent == name }
                Button { if let f { model.selection = .song(f.url) } } label: {
                    Label(f.flatMap { try? $0.song().title } ?? name, systemImage: f?.hasAudio == true ? "music.note" : "music.note.list")
                }
                .buttonStyle(.bordered)
                .disabled(f == nil)
                .contextMenu {
                    if s.materials.contains(name) { Button("Remove from Space") { model.toggle(name, take: false, in: folder) } }
                }
            }
        }
    }

    private func takes(_ s: Space) -> some View {
        Group {
            let list = s.allTakes.compactMap { n in model.takes.first { $0.url.lastPathComponent == n } }
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    sectionTitle("Takes")
                    ForEach(list) { f in
                        Button { model.selection = .take(f.url) } label: { TakeRow(folder: f).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if s.takes.contains(f.url.lastPathComponent) {
                                    Button("Remove from Space") { model.toggle(f.url.lastPathComponent, take: true, in: folder) }
                                }
                            }
                    }
                }
            }
        }
    }

    private func notes(_ s: Space) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Notes") {
                Button(editingNotes ? "Done" : "Edit") {
                    if editingNotes { try? journal.write(to: folder.journal, atomically: true, encoding: .utf8) }
                    editingNotes.toggle()
                }
            }
            ForEach(s.sessions.reversed()) { ss in
                VStack(alignment: .leading, spacing: 4) {
                    Text("Day \(ss.day) · \(Format.date(ss.startedAt)) · \(Int(ss.minutes.rounded())) min").font(.headline)
                    ForEach(ss.blocks, id: \.block) { r in
                        let title = s.days.flatMap(\.blocks).first { $0.id == r.block }?.title ?? r.block
                        Text("\(title): ♩ \(Int(r.startBpm))→\(Int(r.endBpm)) · \(r.cleanLoops) of \(r.loops) loops clean"
                             + (r.notesRight.map { " · \(Int(($0 * 100).rounded()))% of the notes" } ?? ""))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let n = ss.note { Text("“\(n)”").font(.callout).italic() }
                }
            }
            if editingNotes {
                TextEditor(text: $journal).font(.body).frame(minHeight: 220)
                    .padding(8).background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            } else {
                let text = journal.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    // Markdown: headings as headings, the rest with its inline styles (bold, italics, links, code)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                            let l = String(line)
                            if l.hasPrefix("#") {
                                Text(LocalizedStringKey(l.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                                    .font(l.hasPrefix("##") ? .headline : .title3.weight(.semibold)).padding(.top, 4)
                            } else if !l.trimmingCharacters(in: .whitespaces).isEmpty {
                                Text(LocalizedStringKey(l.hasPrefix("- ") || l.hasPrefix("* ") ? "•  " + l.dropFirst(2) : l))
                            }
                        }
                    }
                    .font(.body).textSelection(.enabled)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    Text("Your notes, and the agent's reviews and analyses, appear here.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func planOffer(_ s: Space) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Practice plan").font(.headline)
                Text("Optional: days of timed blocks from what's in here, played with Start Today.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.askAgent("Make a practice plan for this space. Ask me how long and how much a day if you need to.", in: folder.url) } label: {
                Label("Plan with the Agent", systemImage: "sparkles")
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private func dayCard(_ s: Space, _ d: Space.Day) -> some View {
        let isToday = d.day == s.today?.day
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(isToday ? "Today · day \(d.day)" : "Day \(d.day)").font(.title2.weight(.semibold))
                if let t = d.title { Text(t).foregroundStyle(.secondary) }
                Spacer()
                Text("\(Int(d.minutes.rounded())) min").foregroundStyle(.secondary).monospacedDigit()
            }
            ForEach(Array(d.blocks.enumerated()), id: \.element.id) { i, b in blockRow(s, i, b) }
            HStack {
                Spacer()
                Button {
                    model.session = SessionRunner(folder: folder, space: s, day: d, model: model)
                } label: { Label(s.isDone(d.day) ? "Play Day \(d.day) Again" : (isToday ? "Start Today" : "Start Day \(d.day)"), systemImage: "play.fill") }
                    .buttonStyle(.glassProminent).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }

    private func blockRow(_ s: Space, _ i: Int, _ b: Space.Block) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(i + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(b.title).font(.headline)
                HStack(spacing: 8) {
                    if let c = b.chart {
                        let title = model.songs.first { $0.url.lastPathComponent == c }.flatMap { try? $0.song().title } ?? c
                        Button(title + (b.bars.map { " · bars \($0)" } ?? "")) {
                            if let f = model.songs.first(where: { $0.url.lastPathComponent == c }) { model.selection = .song(f.url) }
                        }
                        .buttonStyle(.link)
                    }
                    if let v = s.nextBpm(b) {
                        Text("♩ \(Int(v))" + (b.targetBpm.map { " → \(Int($0))" } ?? "")).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                if let f = b.focus { Text(f).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            Text("\(Int(b.minutes.rounded()))′").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func week(_ s: Space) -> some View {
        HStack(spacing: 8) {
            ForEach(s.days) { d in
                let done = s.isDone(d.day), today = d.day == s.today?.day, shown = d.day == (shownDay ?? s.today?.day)
                Button { shownDay = d.day } label: {
                    VStack(spacing: 4) {
                        Text("Day \(d.day)").font(.caption)
                        Image(systemName: done ? "checkmark.circle.fill" : today ? "circle.inset.filled" : "circle")
                            .foregroundStyle(done ? Color.green : today ? Color.accentColor : Color.secondary)
                    }
                    .frame(width: 58, height: 46)
                    .background(shown ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
    }

}

/// "Add to Space ›": every space, checked where the item is already in it (picking one puts it in or takes it out),
/// and a new space with it.
struct AddToSpaceMenu: View {
    @Environment(AppModel.self) private var model
    let item: String
    let take: Bool
    var body: some View {
        Menu("Add to Space") {
            ForEach(model.spaces) { f in
                let s = try? f.load()
                let inside = take ? (s?.takes.contains(item) ?? false) : (s?.materials.contains(item) ?? false)
                Button { model.toggle(item, take: take, in: f) } label: {
                    if inside { Label(s?.title ?? f.name, systemImage: "checkmark") } else { Text(s?.title ?? f.name) }
                }
            }
            if !model.spaces.isEmpty { Divider() }
            Button("New Space…") { model.pendingSpaceItem = (item, take); model.showNewSpace = true }
        }
    }
}

/// A wrapping row of items.
struct FlowRow<T: Hashable, V: View>: View {
    let items: [T]
    @ViewBuilder let content: (T) -> V
    var body: some View {
        FlowLayout(spacing: 8) { ForEach(items, id: \.self) { content($0) } }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > w, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing; row = max(row, s.height)
        }
        return CGSize(width: w, height: y + row)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > b.maxX, x > b.minX { x = b.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}

/// The guided session: the whole window for the block under way — its chart, tempo, time left, how the last loop
/// went — then the review of the day.
struct SessionView: View {
    @Environment(AppModel.self) private var model
    @Bindable var run: SessionRunner

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(run.space.title) · day \(run.day.day)").font(.headline)
                Spacer()
                if run.phase == .playing {
                    Text("\(run.index + 1) / \(run.day.blocks.count)").monospacedDigit().foregroundStyle(.secondary)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Label(Self.clock(run.remaining), systemImage: "timer").monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 16)
            Divider()
            switch run.phase {
            case .ready: ready
            case .playing: playing
            case .review: review
            }
        }
        .background(.background)
        .onAppear { publishStage() }
        .onChange(of: "\(run.index)-\(run.bpm)-\(run.phase)") { publishStage() }
    }

    /// The iPad on the stand: the block's bars with the cursor, its tempo, time left, how the loops go.
    private func publishStage() {
        var json: String?
        if let song = run.song, let chart = run.chart, let b = run.block {
            let range = b.barRange ?? 0...max(0, song.barCount - 1)
            let bars = NotationView.bars(chart: chart, song: song, pending: [], trouble: []).filter { range.contains($0.index) }
            json = NotationView.payloadJSON(bars: bars, beatsPerBar: song.beatsPerBar, selected: nil, beats: run.cursorBeats, info: nil, sections: [])
        }
        let title = "\(run.space.title) · day \(run.day.day)"
        model.stage.source = { [weak run] in
            guard let run else { return (Stage.Screen(title: title), Stage.Clock(pos: 0, playing: false, speed: 1, loop: nil, visible: false)) }
            let c = run.cursorClock()
            return (Stage.Screen(title: title, subtitle: run.phase == .review ? "Done" : nil, notation: json, block: run.stageBlock,
                                 playing: run.phase == .playing, mode: "session"),
                    Stage.Clock(pos: c.pos, playing: c.playing, speed: c.speed, loop: c.loop.map { [$0.lowerBound, $0.upperBound] }, visible: c.visible))
        }
    }

    static func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    private var ready: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("Day \(run.day.day)" + (run.day.title.map { " · \($0)" } ?? "")).font(.largeTitle.weight(.semibold))
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(run.day.blocks.enumerated()), id: \.element.id) { i, b in
                    HStack {
                        Text("\(i + 1)  \(b.title)")
                        Spacer()
                        Text("\(Int(b.minutes.rounded()))′").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 420)
            Text(model.deviceName == nil ? "Connect your kit first." : "Each block is recorded as a take. The tempo goes up as you play it clean.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Cancel") { model.session = nil }.controlSize(.large)
                Button { run.start() } label: { Label("Start", systemImage: "play.fill") }
                    .buttonStyle(.glassProminent).controlSize(.large).keyboardShortcut(.return, modifiers: [])
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var playing: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let b = run.block {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(b.title).font(.largeTitle.weight(.semibold))
                    Text("♩ = \(Int(run.bpm))").font(.title.monospacedDigit())
                    if let t = b.targetBpm { Text("target \(Int(t))").foregroundStyle(.secondary) }
                    Spacer()
                }
                if let f = b.focus { Text(f).font(.title3).foregroundStyle(.secondary) }
                if let song = run.song, let chart = run.chart {
                    let range = b.barRange ?? 0...max(0, song.barCount - 1)
                    let bars = NotationView.bars(chart: chart, song: song, pending: [], trouble: []).filter { range.contains($0.index) }
                    NotationView(bars: bars, beatsPerBar: song.beatsPerBar, info: nil, sections: [], selected: nil, beats: run.cursorBeats,
                                 clock: { run.cursorClock() }, onSelect: { _ in })
                        .frame(maxHeight: .infinity)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    Text("Play with the click.").font(.title3).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack(spacing: 18) {
                    Label("\(run.cleanLoops) of \(run.loops) loops clean", systemImage: "checkmark.seal")
                    if let l = run.lastLoop { Text("last: \(l)").foregroundStyle(l == "clean" ? .green : .secondary) }
                    if let t = b.targetBpm, run.bpm < t {
                        Text("\(run.cleanInARow) / \(b.cleanLoops ?? 3) clean in a row → +\(Int(b.step ?? 4))").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if run.chart != nil {
                        Toggle(isOn: $run.hearChart) { Label("Hear the part", systemImage: "speaker.wave.2") }
                            .toggleStyle(.button)
                            .help("Play the chart's drums with the click (your kit still scores what you play)")
                    }
                    Button { run.end() } label: { Label("End", systemImage: "xmark") }
                    Button { run.next() } label: { Label(run.index + 1 < run.day.blocks.count ? "Next Block" : "Finish", systemImage: "forward.end.fill") }
                        .buttonStyle(.glassProminent)
                }
                .font(.title3)
            }
        }
        .padding(28)
    }

    private var review: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Day \(run.day.day) done").font(.largeTitle.weight(.semibold))
                ForEach(run.results, id: \.block) { r in
                    let title = run.day.blocks.first { $0.id == r.block }?.title ?? r.block
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        Text("\(Int(r.minutes.rounded())) min · ♩ \(Int(r.startBpm)) → \(Int(r.endBpm))"
                             + (r.bestCleanBpm.map { " · clean up to \(Int($0))" } ?? " · no clean loop yet")
                             + " · \(r.cleanLoops) of \(r.loops) loops clean"
                             + (r.notesRight.map { " · \(Int(($0 * 100).rounded()))% of the notes" } ?? ""))
                            .foregroundStyle(.secondary)
                    }
                }
                if run.results.isEmpty { Text("Nothing was played.").foregroundStyle(.secondary) }
                Text("How did it feel?").font(.headline).padding(.top, 8)
                TextField("A few words for your review (optional)", text: $run.note, axis: .vertical)
                    .lineLimit(3...6).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button { run.close() } label: { Label(run.results.isEmpty ? "Close" : "Done — Review with the Agent", systemImage: "sparkles") }
                        .buttonStyle(.glassProminent).controlSize(.large)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }
}

struct NewSpaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var about = ""

    var body: some View {
        Form {
            TextField("Name", text: $title, prompt: Text("Rudiments, a song, a gig, grooves I like…"))
            TextField("About", text: $about, prompt: Text("Optional"), axis: .vertical)
                .lineLimit(2...5)
            Text("Put in it whatever belongs together — charts, songs, takes, notes. A practice plan is optional.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { model.newSpace(title: title.isEmpty ? "New space" : title, about: about); dismiss() }
            }
        }
    }
}

/// Every song and chart.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let _ = model.songsRevision
        List {
            if model.songs.isEmpty {
                Text("Songs you play along with, and charts you write or import, appear here.").foregroundStyle(.secondary)
            }
            ForEach(model.songs) { f in
                Button { model.selection = .song(f.url) } label: { SongRow(folder: f).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        AddToSpaceMenu(item: f.url.lastPathComponent, take: false)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                        Divider()
                        Button("Move to Trash", role: .destructive) { model.trash(f) }
                    }
            }
        }
        .navigationTitle("Charts and Songs")
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("New Chart…") { model.showNewChart = true }
                    Button("Import Chart…") { model.showImportChart = true }
                } label: { Label("Add", systemImage: "plus") }
            }
        }
        .task { model.agentLink.publish(AppContext(page: "library")) }
    }
}

/// Every take.
struct TakesListView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        List {
            if model.takes.isEmpty { Text("Recorded takes appear here.").foregroundStyle(.secondary) }
            ForEach(model.takes) { f in
                Button { model.selection = .take(f.url) } label: { TakeRow(folder: f).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        AddToSpaceMenu(item: f.url.lastPathComponent, take: true)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                        Button("Export for localcut") { model.exportForLocalcut(f) }
                        Divider()
                        Button("Move to Trash", role: .destructive) { model.trash(f) }
                    }
            }
        }
        .navigationTitle("Takes")
        .task { model.agentLink.publish(AppContext(page: "takes")) }
    }
}
