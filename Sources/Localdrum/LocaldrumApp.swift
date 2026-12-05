import LocaldrumKit
import SwiftUI

@main
struct LocaldrumApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("localdrum") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 640)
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

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            switch model.selection {
            case .kit:
                KitView()
            case .take(let url):
                TakeView(folder: TakeFolder(url: url))
                    .id(url)
            case .song(let url):
                SongView(folder: SongFolder(url: url))
                    .id(url)
            default:
                PracticeView()
            }
        }
        .overlay(alignment: .top) {
            if let f = model.chartMaker.finished { ChartReadyToast(folder: f) }
        }
        .animation(.smooth, value: model.chartMaker.finished)
        .onChange(of: model.chartMaker.revision) { model.refreshSongs() }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section {
                Label("Practice", systemImage: "metronome").tag(SidebarItem.practice)
                Label("Kit", systemImage: "slider.horizontal.3").tag(SidebarItem.kit)
            }
            Section("Songs") {
                if model.songs.isEmpty {
                    Text("Songs you play along with appear here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.songs) { f in
                    SongRow(folder: f).tag(SidebarItem.song(f.url))
                }
            }
            Section("Takes") {
                if model.takes.isEmpty {
                    Text("Recorded takes appear here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.takes) { f in
                    TakeRow(folder: f).tag(SidebarItem.take(f.url))
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
                            Button("Export for localcut") { model.exportForLocalcut(f) }
                            Divider()
                            Button("Move to Trash", role: .destructive) { model.trash(f) }
                        }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { KitStatus().padding(12) }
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
