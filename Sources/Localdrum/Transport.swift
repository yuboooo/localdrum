import AVFoundation
import LocaldrumKit
import SwiftUI

/// The song transport, like an editor's: play / pause (Space), back to start, ← → by bar, where you are
/// (bar · time), a waveform timeline you click to jump or drag across to loop, speed, song / drums balance, sound.
struct Transport: View {
    @Environment(AppModel.self) private var model
    let song: Song
    let chart: Chart
    let folder: SongFolder
    var line: SongLibrary.Line = .song
    @State private var peaks: [Float] = []
    @State private var showMix = false

    var body: some View {
        let p = model.chartPlayer!
        @Bindable var player = p
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { p.stop() } label: { Image(systemName: "backward.end.fill") }
                    .buttonStyle(.borderless)
                    .help("Back to the start")
                Button { p.toggle() } label: {
                    Image(systemName: p.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 34, height: 28)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.space, modifiers: [])
                .help(p.isPlaying ? "Pause (Space)" : "Play (Space)")
                Button { p.isRecording ? p.stopRecording() : p.record() } label: {
                    Image(systemName: p.isRecording ? "stop.fill" : "record.circle")
                        .font(.title2)
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse, isActive: p.isRecording)
                        .frame(width: 30, height: 28)
                }
                .buttonStyle(.bordered)
                .disabled(!model.kitConnected)
                .help(model.kitConnected ? (p.isRecording ? "Stop recording your take" : "Record your take along with the song, from here")
                                         : "Connect your kit to record")
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    if let since = p.recordingSince {
                        HStack(spacing: 6) {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            Text("Recording your take · \(PositionLabel.clock(HostClock.now() - since))").monospacedDigit()
                        }
                        .font(.headline)
                    } else {
                        PositionLabel(song: song, t: p.position)
                    }
                }
                Spacer()
                if let l = p.loop, let g = song.grid {
                    let a = Int(floor(g.position(at: l.lowerBound) / Double(song.beatsPerBar))) + 1
                    let b = Int(ceil(g.position(at: l.upperBound) / Double(song.beatsPerBar)))
                    HStack(spacing: 4) {
                        Image(systemName: "repeat")
                        Text(a >= b ? "Loop bar \(a)" : "Loop bars \(a)–\(b)")
                        Button { p.loop = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .help("Stop looping")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
                Menu {
                    Picker("Speed", selection: $player.speed) {
                        ForEach([0.5, 0.6, 0.7, 0.8, 0.85, 0.9, 1.0], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: { Label("\(Int(p.speed * 100))%", systemImage: "speedometer") }
                    .menuStyle(.button)
                    .fixedSize()
                    .help("Speed — the song keeps its pitch")
                Menu {
                    Picker("Music", selection: $player.music) {
                        ForEach(ChartPlayer.Music.allCases) { m in
                            Text(m.name).tag(m).disabled(m == .drumless && !folder.hasStems)
                        }
                    }
                    .pickerStyle(.inline)
                } label: { Label(p.music.name, systemImage: "music.note") }
                    .menuStyle(.button)
                    .fixedSize()
                    .help(folder.hasStems ? "The music you hear" : "The music you hear (\"without drums\" once the song has been split)")
                Menu {
                    Button { p.drums = .off } label: { check(p.drums == .off, "No drums") }
                    Button { p.drums = .chart } label: { check(p.drums == .chart, line == .mine ? "My chart" : "The song's chart") }
                    let takes = SongLibrary.takes(forSongID: song.id)
                    if !takes.isEmpty {
                        Section("Your takes") {
                            ForEach(takes, id: \.0) { f, t in
                                Button { p.useTake(f, take: t, tightened: false) } label: {
                                    check(p.drums == .take && p.mine?.folder == f && p.mine?.tightened == false, Format.date(t.createdAt))
                                }
                                Button { p.useTake(f, take: t, tightened: true) } label: {
                                    check(p.drums == .take && p.mine?.folder == f && p.mine?.tightened == true, Format.date(t.createdAt) + " — tightened")
                                }
                            }
                        }
                    }
                } label: { Label(drumsLabel(p), systemImage: "circle.grid.2x2") }
                    .menuStyle(.button)
                    .fixedSize()
                    .help("The drums on top: none, the chart, or one of your takes (kept in step with the song)")
                Button { showMix.toggle() } label: { Image(systemName: "slider.vertical.3") }
                    .help("Levels")
                    .popover(isPresented: $showMix) { MixPopover(folder: folder) }
                Menu {
                    Picker("Sound", selection: $player.sound) {
                        Text("This Mac — always in time").tag(ChartPlayer.Sound.mac)
                        Text(model.deviceName.map { "Your kit (\($0))" } ?? "Your kit").tag(ChartPlayer.Sound.kit)
                    }
                    .pickerStyle(.inline)
                    if model.nowPlaying?.id == song.id {
                        Divider()
                        Button("Follow Spotify Instead") { p.followMusicApp() }
                    }
                } label: { Label(p.sound == .mac ? "Mac sound" : "Kit sound", systemImage: "speaker.wave.2") }
                    .menuStyle(.button)
                    .fixedSize()
            }
            Scrubber(song: song, chart: chart, peaks: peaks)
                .frame(height: 64)
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .onAppear {
            p.load(song: song, chart: chart, folder: folder, kit: model.settings.kit, line: line)
            model.chartMaker.separateTracks(folder)            // songs charted before tracks were kept
        }
        .onChange(of: chart.notes) { p.load(song: song, chart: chart, folder: folder, kit: model.settings.kit, line: line) }
        .onChange(of: line) { p.load(song: song, chart: chart, folder: folder, kit: model.settings.kit, line: line) }
        .task(id: song.id) { peaks = await Self.waveform(folder.recordingFile, bins: 1600) }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
    }

    private func check(_ on: Bool, _ title: String) -> some View {
        Label(title, systemImage: on ? "checkmark" : "")
    }

    private func drumsLabel(_ p: ChartPlayer) -> String {
        switch p.drums {
        case .off: "No drums"
        case .chart: line == .mine ? "My chart" : "Chart"
        case .take: p.mine.map { "My take" + ($0.tightened ? " (tight)" : "") } ?? "My take"
        }
    }

    private func step(_ bars: Int) {
        guard let g = song.grid, let p = model.chartPlayer else { return }
        let bpb = Double(song.beatsPerBar)
        let bar = floor(g.position(at: p.position) / bpb + 0.02) + Double(bars)
        p.seek(to: max(0, g.time(atPosition: bar * bpb)))
    }

    /// Peak levels of the recording (0…1), for drawing.
    static func waveform(_ url: URL, bins: Int) async -> [Float] {
        await Task.detached(priority: .utility) {
            guard let f = try? AVAudioFile(forReading: url), f.length > 0,
                  let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 65_536) else { return [] }
            var out = [Float](repeating: 0, count: bins)
            let per = max(1, Int(f.length) / bins)
            var frame = 0
            while (try? f.read(into: buf)) != nil, buf.frameLength > 0, let ch = buf.floatChannelData {
                for i in 0..<Int(buf.frameLength) {
                    let b = min(bins - 1, (frame + i) / per)
                    out[b] = max(out[b], abs(ch[0][i]))
                }
                frame += Int(buf.frameLength)
            }
            let m = out.max() ?? 1
            return m > 0 ? out.map { $0 / m } : out
        }.value
    }
}

struct PositionLabel: View {
    let song: Song
    let t: Double

    var body: some View {
        let bar = song.grid.map { Int(floor($0.position(at: t) / Double(song.beatsPerBar))) + 1 } ?? 1
        HStack(spacing: 10) {
            Text("Bar \(max(1, bar))").font(.headline.monospacedDigit())
            Text("\(Self.clock(t)) / \(Self.clock(song.duration))").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    static func clock(_ s: Double) -> String {
        let v = max(0, Int(s))
        return "\(v / 60):\(String(format: "%02d", v % 60))"
    }
}

/// Waveform of the recording with bar lines, the chart's density, the loop and the playhead.
/// Click: jump there. Drag: loop that stretch (snapped to bars).
struct Scrubber: View {
    @Environment(AppModel.self) private var model
    let song: Song
    let chart: Chart
    let peaks: [Float]
    @State private var dragFrom: Double?
    @State private var dragTo: Double?

    var body: some View {
        let p = model.chartPlayer!
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, d = max(1, song.duration)
            TimelineView(.animation(paused: !p.isPlaying)) { tl in
                let now = tl.date                       // an input that changes every frame, so the canvas redraws
                Canvas { ctx, size in
                    _ = now
                    func x(_ t: Double) -> CGFloat { CGFloat(t / d) * w }
                    // bars
                    if let g = song.grid {
                        let bpb = Double(song.beatsPerBar)
                        var bar = 0
                        while true {
                            let t = g.time(atPosition: Double(bar) * bpb)
                            if t > d { break }
                            if t >= 0 {
                                var l = Path(); l.move(to: CGPoint(x: x(t), y: 0)); l.addLine(to: CGPoint(x: x(t), y: bar % 4 == 0 ? 10 : 5))
                                ctx.stroke(l, with: .color(.secondary.opacity(bar % 4 == 0 ? 0.6 : 0.3)), lineWidth: 1)
                                if bar % 16 == 0 {
                                    ctx.draw(Text("\(bar + 1)").font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: x(t) + 2, y: 6), anchor: .leading)
                                }
                            }
                            bar += 1
                        }
                    }
                    // waveform
                    let mid = h / 2 + 4
                    if !peaks.isEmpty {
                        var path = Path()
                        for (i, v) in peaks.enumerated() {
                            let xx = CGFloat(i) / CGFloat(peaks.count) * w
                            let a = CGFloat(v) * (h / 2 - 10)
                            path.move(to: CGPoint(x: xx, y: mid - a)); path.addLine(to: CGPoint(x: xx, y: mid + a))
                        }
                        ctx.stroke(path, with: .color(.secondary.opacity(0.5)), lineWidth: max(1, w / CGFloat(peaks.count)))
                    } else {
                        var line = Path(); line.move(to: CGPoint(x: 0, y: mid)); line.addLine(to: CGPoint(x: w, y: mid))
                        ctx.stroke(line, with: .color(.secondary.opacity(0.3)), lineWidth: 1)
                    }
                    // the chart: a thin strip of hits
                    if let g = song.grid {
                        for n in chart.notes where n.piece == .kick || n.piece == .snare {
                            let xx = x(g.time(atPosition: n.pos))
                            ctx.fill(Path(CGRect(x: xx, y: h - 6, width: 1, height: n.piece == .kick ? 6 : 4)), with: .color(.accentColor.opacity(0.6)))
                        }
                    }
                    // loop (or the one being dragged)
                    if let a = dragFrom, let b = dragTo {
                        ctx.fill(Path(CGRect(x: x(min(a, b)), y: 0, width: abs(x(b) - x(a)), height: h)), with: .color(.accentColor.opacity(0.18)))
                    } else if let l = p.loop {
                        ctx.fill(Path(CGRect(x: x(l.lowerBound), y: 0, width: x(l.upperBound) - x(l.lowerBound), height: h)),
                                 with: .color(.accentColor.opacity(0.18)))
                    }
                    // playhead
                    let px = x(p.position)
                    var ph = Path(); ph.move(to: CGPoint(x: px, y: 0)); ph.addLine(to: CGPoint(x: px, y: h))
                    ctx.stroke(ph, with: .color(.accentColor), lineWidth: 2)
                    ctx.fill(Path(ellipseIn: CGRect(x: px - 5, y: -2, width: 10, height: 10)), with: .color(.accentColor))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let t = Double(v.location.x / w) * d
                        if dragFrom == nil { dragFrom = Double(v.startLocation.x / w) * d }
                        if abs(v.translation.width) > 6 { dragTo = t }
                    }
                    .onEnded { v in
                        let start = Double(v.startLocation.x / w) * d
                        if let a = dragFrom, let b = dragTo, abs(v.translation.width) > 6 {
                            p.loop = snapped(min(a, b)...max(a, b))
                            p.seek(to: p.loop?.lowerBound ?? start)
                        } else {
                            p.seek(to: start)
                        }
                        dragFrom = nil
                        dragTo = nil
                    }
            )
        }
        .help("Click to jump there · drag across to loop that stretch")
    }

    /// Loop ends on bar lines.
    private func snapped(_ r: ClosedRange<Double>) -> ClosedRange<Double> {
        guard let g = song.grid else { return r }
        let bpb = Double(song.beatsPerBar)
        let a = floor(g.position(at: r.lowerBound) / bpb + 0.25), b = max(a + 1, (g.position(at: r.upperBound) / bpb).rounded())
        return max(0, g.time(atPosition: a * bpb))...min(song.duration, g.time(atPosition: b * bpb))
    }
}

struct MixPopover: View {
    @Environment(AppModel.self) private var model
    let folder: SongFolder

    var body: some View {
        @Bindable var p = model.chartPlayer!
        VStack(alignment: .leading, spacing: 12) {
            Text("Levels").font(.headline)
            VStack(alignment: .leading, spacing: 2) {
                Label("Music — \(p.music.name.lowercased())", systemImage: "music.note").font(.callout)
                Slider(value: $p.musicLevel, in: 0...1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Label("Drums on top", systemImage: "circle.grid.2x2").font(.callout)
                Slider(value: $p.drumsLevel, in: 0...1)
            }
            if !folder.hasStems {
                Text(model.chartMaker.separating != nil ? "Separating the song into music and drums…"
                     : "Without drums becomes available once the song has been split.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 280)
    }
}
