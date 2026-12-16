import LocaldrumKit
import SwiftUI

@main
struct LocaldrumApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("localdrum") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands { PracticeCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

struct PracticeCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Space…") { model.showNewSpace = true }.keyboardShortcut("n", modifiers: [.command])
            Button("New Chart…") { model.showNewChart = true }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Import Chart…") { model.showImportChart = true }.keyboardShortcut("i", modifiers: [.command, .shift])
        }
        CommandMenu("Agent") {
            Button(model.showAgent ? "Hide Agent" : "Show Agent") { model.showAgent.toggle() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Button("New Conversation") {
                model.showAgent = true
                if let a = model.agents.current { model.agentSession.start(a, in: model.agentSession.dir, fresh: true) }
            }
        }
        CommandMenu("Practice") {
            Button(model.isClicking ? "Stop Metronome" : "Start Metronome") { model.toggleClick() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.settings.mode != .click)
            Button(model.recording == nil ? "Record" : "Stop Recording") { model.toggleRecording() }
                .keyboardShortcut("r", modifiers: .command)
            Divider()
            Button("Faster") { model.setTempo(model.settings.bpm + 1) }
                .keyboardShortcut(.upArrow, modifiers: .command)
            Button("Slower") { model.setTempo(model.settings.bpm - 1) }
                .keyboardShortcut(.downArrow, modifiers: .command)
            Divider()
            Picker("Mode", selection: Binding(get: { model.settings.mode }, set: { model.settings.mode = $0 })) {
                ForEach(PracticeMode.allCases) { Text($0.name).tag($0) }
            }
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("agentWidth") private var agentWidth = 380.0

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            // the agent beside you, on every page (the same conversation): a split inside the window, so showing it
            // makes the page narrower instead of the window wider than the screen
            HStack(spacing: 0) {
                page.frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                if model.showAgent {
                    PanelDivider(width: $agentWidth)
                    AgentPanel(session: model.agentSession, agents: model.agents)
                        .frame(width: agentWidth)
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.showAgent.toggle() } label: { Label("Agent", systemImage: "sparkles") }
                    .help(model.showAgent ? "Hide the agent" : "Show the agent")
            }
        }
        .onChange(of: model.selection, initial: true) { _, s in
            // song pages describe themselves (chart, version, bar); the others only say which page
            switch s {
            case .song, .space, .library, .takes: break
            case .take(let url): model.agentLink.publish(AppContext(page: "take", take: url.lastPathComponent))
            case .kit: model.agentLink.publish(AppContext(page: "kit"))
            default: model.agentLink.publish(AppContext(page: "practice"))
            }
        }
        .overlay(alignment: .top) {
            if let f = model.chartMaker.finished { ChartReadyToast(folder: f) }
        }
        .sheet(isPresented: $model.showNewChart) { NavigationStack { NewChartSheet() } }
        .sheet(isPresented: $model.showNewSpace) { NavigationStack { NewSpaceSheet() } }
        // a space's day being practised takes the whole window
        .overlay { if let run = model.session { SessionView(run: run).transition(.opacity) } }
        .fileImporter(isPresented: $model.showImportChart, allowedContentTypes: AppModel.importTypes) { r in
            if case let .success(url) = r { model.importChart(url) }
        }
        .alert(model.importNote ?? "", isPresented: Binding(get: { model.importNote != nil }, set: { if !$0 { model.importNote = nil } })) {
            Button("OK") { model.importNote = nil }
        }
        .animation(.smooth, value: model.chartMaker.finished)
        .onChange(of: model.chartMaker.revision) { model.refreshSongs() }
    }
}

/// The line between the page and the agent: drag to give either more room.
struct PanelDivider: View {
    @Binding var width: Double
    @State private var start: Double?
    var body: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if start == nil { start = width }
                    width = min(720, max(300, (start ?? width) - g.translation.width))
                }
                .onEnded { _ in start = nil })
    }
}

extension ContentView {
    @ViewBuilder var page: some View {
        switch model.selection {
        case .kit:
            KitView()
        case .take(let url):
            TakeView(folder: TakeFolder(url: url))
                .id(url)
        case .song(let url):
            SongView(folder: SongFolder(url: url))
                .id(url)
        case .space(let url):
            SpaceView(folder: SpaceFolder(url: url))
                .id(url)
        case .library:
            LibraryView()
        case .takes:
            TakesListView()
        default:
            PracticeView()
        }
    }
}

/// Two groups: your spaces (what you're working on), and the library (every chart, song and take). Then the
/// metronome and the kit.
struct Sidebar: View {
    @Environment(AppModel.self) private var model

    /// a song or take opened from the library (or a space) keeps the library row lit
    private var lit: Binding<SidebarItem?> {
        Binding(get: {
            switch model.selection {
            case .song: .library
            case .take: .takes
            default: model.selection
            }
        }, set: { model.selection = $0 })
    }

    var body: some View {
        List(selection: lit) {
            Section {
                if model.spaces.isEmpty {
                    Text("Gather what belongs together — charts, songs, takes, notes — in a space.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(model.spaces) { f in
                    SpaceRow(folder: f).tag(SidebarItem.space(f.url))
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                        }
                }
            } header: {
                HStack {
                    Text("Spaces")
                    Spacer()
                    Button { model.showNewSpace = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless).help("New space")
                }
            }
            Section("Library") {
                Label("Charts and Songs", systemImage: "music.note.list").badge(model.songs.count).tag(SidebarItem.library)
                Label("Takes", systemImage: "waveform").badge(model.takes.count).tag(SidebarItem.takes)
            }
            Section {
                Label("Metronome", systemImage: "metronome").tag(SidebarItem.practice)
                Label("Kit", systemImage: "slider.horizontal.3").tag(SidebarItem.kit)
            }
        }
        .safeAreaInset(edge: .bottom) { KitStatus().padding(12) }
    }
}

struct SpaceRow: View {
    @Environment(AppModel.self) private var model
    let folder: SpaceFolder
    var body: some View {
        let _ = model.spacesRevision
        let s = try? folder.load()
        VStack(alignment: .leading, spacing: 2) {
            Text(s?.title ?? folder.name).lineLimit(1)
            if let s, !s.days.isEmpty {
                let done = s.days.filter { s.isDone($0.day) }.count
                Text(done >= s.days.count ? "Plan done · \(s.days.count) days" : "Day \(min(s.days.count, done + 1)) of \(s.days.count) · \(s.summary)")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let s {
                Text(s.summary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct SongRow: View {
    @Environment(AppModel.self) private var model
    let folder: SongFolder

    var body: some View {
        let _ = model.songsRevision
        let song = try? folder.song()
        let pending = folder.proposals().pending.count
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(song?.title ?? folder.url.lastPathComponent).lineLimit(1)
                Text(song?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if pending > 0 {
                Text("\(pending)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.2), in: Capsule())
                    .help("\(pending) bars to review")
            }
            if model.chartMaker.songID == song?.id && model.chartMaker.isListening {
                ProgressView(value: model.chartMaker.progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .help("Making the chart: \(Format.percent(model.chartMaker.progress))")
            } else if model.nowPlaying?.id == song?.id {
                Image(systemName: "music.note").foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 2)
    }
}

struct TakeRow: View {
    @Environment(AppModel.self) private var model
    let folder: TakeFolder

    var body: some View {
        let loaded = model.load(folder)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(loaded?.0.title ?? loaded.map { Format.date($0.0.createdAt) } ?? folder.url.lastPathComponent)
                    .lineLimit(1)
                if loaded?.0.video != nil {
                    Image(systemName: "video.fill").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let a = loaded?.1 {
                Text("\(Format.percent(a.overall.inTime)) in time · \(Format.duration(loaded!.0.duration))")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let t = loaded?.0 {
                Text("\(t.hits.count) hits · \(Format.duration(t.duration))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// "<kit name> ●" / "No drum kit".
struct KitStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.kitConnected ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.deviceName ?? "No drum kit")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(model.kitConnected ? model.settings.kit.name : "Connect your kit over USB")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

enum Format {
    static func date(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .shortened) }
    static func percent(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 60 ? "\(t / 60):\(String(format: "%02d", t % 60))" : "\(t) s"
    }
    /// "6 ms late" / "4 ms early" / "centred"
    static func tendency(_ ms: Double) -> String {
        abs(ms) < 1 ? "Centred" : "\(Int(abs(ms).rounded())) ms \(ms > 0 ? "late" : "early")"
    }
    static func spread(_ ms: Double) -> String { "±\(Int(ms.rounded())) ms" }
    static func signedMs(_ ms: Double) -> String { "\(ms >= 0 ? "+" : "−")\(Int(abs(ms).rounded())) ms" }
}

extension TimingGrade {
    var color: Color {
        switch self {
        case .inTime: .green
        case .close: .orange
        case .off: .red
        }
    }
}
