import AVKit
import Charts
import LocaldrumKit
import SwiftUI

/// Review one take: video and hits on one timeline (click a hit → the video jumps there), then the numbers.
struct TakeView: View {
    @Environment(AppModel.self) private var model
    let folder: TakeFolder
    @State private var player: AVPlayer?
    @State private var time: Double = 0          // take time of the playhead
    @State private var zoom: Double = 1
    @State private var title = ""
    @State private var confirmTrash = false
    @State private var observer: Any?

    var body: some View {
        if let (take, analysis) = model.load(folder) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header(take, analysis)
                    if let player {
                        PlayerView(player: player)
                            .frame(height: 360)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    timeline(take, analysis)
                    if let a = analysis {
                        summary(a)
                        laneTable(a)
                        charts(a)
                    } else {
                        ContentUnavailableView("Not enough to judge", systemImage: "waveform.path",
                                               description: Text("Play at least a few bars to get a timing report."))
                    }
                }
                .padding(24)
            }
            .navigationTitle(take.title ?? Format.date(take.createdAt))
            .toolbar {
                ToolbarItemGroup {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder.takeFile])
                    }
                    Button("Export for localcut", systemImage: "square.and.arrow.up") { model.exportForLocalcut(folder) }
                        .help("Write beats, hits and MIDI on the video's clock into the take's localcut folder")
                        .disabled(analysis == nil)
                    Button("Move to Trash", systemImage: "trash", role: .destructive) { confirmTrash = true }
                }
            }
            .confirmationDialog("Move this take to the Trash?", isPresented: $confirmTrash) {
                Button("Move to Trash", role: .destructive) { model.trash(folder) }
            } message: {
                Text("The take folder, including its video, goes to the Trash. You can put it back from there.")
            }
            .onAppear { setUp(take) }
            .onDisappear { tearDown() }
        } else {
            ContentUnavailableView("Can't open this take", systemImage: "exclamationmark.triangle",
                                   description: Text(folder.url.path))
        }
    }

    // MARK: parts

    private func header(_ take: Take, _ a: TakeAnalysis?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Untitled take", text: $title)
                .textFieldStyle(.plain)
                .font(.largeTitle.weight(.semibold))
                .onSubmit { model.rename(folder, to: title) }
            HStack(spacing: 14) {
                Label(Format.date(take.createdAt), systemImage: "calendar")
                Label(Format.duration(take.duration), systemImage: "clock")
                Label(take.mode.name, systemImage: take.mode == .click ? "metronome" : "figure.dance")
                if let a { Label("\(Int(a.bpm.rounded())) BPM", systemImage: "speedometer") }
                Label("\(take.hits.count) hits", systemImage: "circle.grid.2x2")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func timeline(_ take: Take, _ a: TakeAnalysis?) -> some View {
        let graded: [(Double, Lane, Int, TimingGrade?)] = a.map { $0.hits.map { ($0.hit.t, $0.hit.piece.lane, $0.hit.velocity, $0.grade) } }
            ?? take.hits.map { ($0.t, $0.piece.lane, $0.velocity, nil) }
        let grid: [LaneCanvas.GridLine] = a.map { a in
            a.beats.enumerated().map { i, t in .init(t: t, kind: i % a.beatsPerBar == 0 ? .bar : .beat) }
        } ?? []
        let duration = max(1, take.duration)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Timeline").font(.title3.weight(.semibold))
                Spacer()
                if take.video != nil {
                    Text("Click anywhere to jump the video there.").font(.callout).foregroundStyle(.secondary)
                }
                Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                Slider(value: $zoom, in: 1...12).frame(width: 140)
                Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ScrollView(.horizontal) {
                    let width = max(geo.size.width, geo.size.width * zoom)
                    Canvas { ctx, size in
                        LaneCanvas.draw(ctx: ctx, size: size, from: 0, to: duration, now: nil, hits: graded, grid: grid,
                                        labelWidth: 78, playhead: player == nil ? nil : time)
                    }
                    .frame(width: width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { p in
                        let t = (Double(p.x) - 78) / Double(width - 78 - 12) * duration
                        seek(take, to: max(0, min(duration, t)))
                    }
                }
            }
            .frame(height: 260)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
            Legend()
        }
    }

    private func summary(_ a: TakeAnalysis) -> some View {
        HStack(spacing: 0) {
            BigNumber(value: Format.percent(a.overall.inTime), caption: "In time")
            BigNumber(value: Format.tendency(a.overall.meanMs), caption: "Tendency")
            BigNumber(value: Format.spread(a.overall.sdMs), caption: "Steadiness")
            BigNumber(value: a.mode == .free || abs(a.bpmEnd - a.bpmStart) >= 1
                      ? "\(Int(a.bpmStart.rounded())) → \(Int(a.bpmEnd.rounded()))" : "\(Int(a.bpm.rounded()))",
                      caption: "Tempo (BPM)")
            Spacer()
        }
    }

    private func laneTable(_ a: TakeAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("By drum").font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 8) {
                GridRow {
                    Text("Drum"); Text("Hits"); Text("In time"); Text("Tendency"); Text("Steadiness"); Text("Velocity")
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                Divider()
                ForEach(a.lanes) { l in
                    GridRow {
                        Text(l.lane.name)
                        Text("\(l.stats.count)").monospacedDigit()
                        Text(Format.percent(l.stats.inTime)).monospacedDigit()
                        Text(Format.tendency(l.stats.meanMs)).monospacedDigit()
                        Text(Format.spread(l.stats.sdMs)).monospacedDigit()
                        Text("\(Int(l.stats.meanVelocity.rounded())) ±\(Int(l.stats.sdVelocity.rounded()))").monospacedDigit()
                    }
                }
            }
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func charts(_ a: TakeAnalysis) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Early or late, bar by bar").font(.title3.weight(.semibold))
                Chart(a.bars) { b in
                    BarMark(x: .value("Bar", b.bar + 1), y: .value("ms", b.stats.meanMs))
                        .foregroundStyle(b.stats.meanMs >= 0 ? Color.orange.gradient : Color.blue.gradient)
                }
                .chartYAxisLabel("ms  (+ late, − early)")
                .chartXAxisLabel("Bar")
                .frame(height: 180)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Tempo").font(.title3.weight(.semibold))
                Chart(a.bars) { b in
                    LineMark(x: .value("Bar", b.bar + 1), y: .value("BPM", b.bpm))
                        .interpolationMethod(.monotone)
                    PointMark(x: .value("Bar", b.bar + 1), y: .value("BPM", b.bpm)).symbolSize(16)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxisLabel("Bar")
                .frame(height: 180)
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: player

    private func setUp(_ take: Take) {
        title = take.title ?? ""
        guard let url = folder.videoURL(take), FileManager.default.fileExists(atPath: url.path) else { return }
        let p = AVPlayer(url: url)
        let start = take.video?.start ?? 0
        observer = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { t in
            MainActor.assumeIsolated { time = t.seconds + start }
        }
        player = p
    }

    private func tearDown() {
        if let observer { player?.removeTimeObserver(observer) }
        player?.pause()
    }

    private func seek(_ take: Take, to t: Double) {
        time = t
        guard let player, let v = take.video else { return }
        player.seek(to: CMTime(seconds: max(0, t - v.start), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

struct Legend: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.settings.strictness
        HStack(spacing: 16) {
            item(.green, "In time (±\(Int(s.tight)) ms)")
            item(.orange, "Close (±\(Int(s.close)) ms)")
            item(.red, "Off")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func item(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) { Circle().fill(c).frame(width: 8, height: 8); Text(t) }
    }
}

/// AVKit's AppKit player view. (SwiftUI's VideoPlayer crashes when an app built with a newer SDK runs on macOS 26.)
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .inline
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
}
