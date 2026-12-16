import AVFoundation
import LocaldrumKit
import SwiftUI

/// The song transport, like an editor's: play / pause (Space), back to start, ← → by bar, where you are
/// (bar · time), a waveform scrubber, a loop by bar number, speed, song / drums balance, and sound.
struct Transport: View {
    @Environment(AppModel.self) private var model
    let song: Song
    let chart: Chart
    let folder: SongFolder
    var line: SongLibrary.Line = .song
    var isTakeChart = false
    @State private var peaks: [Float] = []
    @State private var showMix = false
    @State private var showTempo = false

    var body: some View {
        let p = model.chartPlayer!
        VStack(spacing: 8) {
            // the full row, or a compact one (icons) in a narrow window
            ViewThatFits(in: .horizontal) {
                controls(compact: false)
                controls(compact: true)
            }
            Scrubber(song: song, chart: chart, peaks: peaks)
                .frame(height: 64)
            TrackStrip(song: song, folder: folder, line: line, isTakeChart: isTakeChart)
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .onAppear {
            p.load(song: song, chart: chart, folder: folder, kit: model.settings.kit, line: line, isTakeChart: isTakeChart)
            model.chartMaker.separateTracks(folder)            // songs charted before tracks were kept
        }
        .onChange(of: chart.notes) { p.load(song: song, chart: chart, folder: folder, kit: model.settings.kit, line: line, isTakeChart: isTakeChart) }
        .onChange(of: isTakeChart) { p.load(song: song, chart: chart, folder: folder, kit: model.settings.kit, line: line, isTakeChart: isTakeChart) }
        .onChange(of: line) { p.load(song: song, chart: chart, folder: folder, kit: model.settings.kit, line: line, isTakeChart: isTakeChart) }
        .sheet(isPresented: $showTempo) {
            if let bpm = ChartPlayer.baseTempo(for: song) {
                TempoEditor(baseTempo: bpm, player: p)
            }
        }
        .task(id: song.id) { peaks = await Self.waveform(folder.recordingFile, bins: 1600) }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
    }

    private func controls(compact: Bool) -> some View {
        let p = model.chartPlayer!
        @Bindable var player = p
        return HStack(spacing: 12) {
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
                LoopControl(song: song, player: p)
                Menu {
                    Button("Set Tempo…") { showTempo = true }
                        .disabled(ChartPlayer.baseTempo(for: song) == nil)
                    Divider()
                    ForEach([50, 60, 70, 80, 85, 90, 100], id: \.self) { percent in
                        let rate = Double(percent) / 100
                        Button { p.speed = rate } label: {
                            if abs(p.speed - rate) < 1e-9 {
                                Label("\(percent)%", systemImage: "checkmark")
                            } else {
                                Text("\(percent)%")
                            }
                        }
                    }
                } label: {
                    let percent = (p.playbackSpeed(for: song) * 100).formatted(.number.precision(.fractionLength(0...2)))
                    if compact { Text("\(percent)%") } else { Label("\(percent)%", systemImage: "speedometer") }
                }
                    .menuStyle(.button)
                    .fixedSize()
                    .disabled(p.isRecording || p.followsMusicApp)
                    .help("Playback speed — the song keeps its pitch")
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
                } label: {
                    if compact { Image(systemName: "speaker.wave.2") } else { Label(p.sound == .mac ? "Mac sound" : "Kit sound", systemImage: "speaker.wave.2") }
                }
                    .menuStyle(.button)
                    .fixedSize()
            }
    }

    private func step(_ bars: Int) {
        guard let g = song.grid, let p = model.chartPlayer else { return }
        let map = song.bars
        let bar = map.bar(at: g.position(at: p.position) + 0.05) + bars
        p.seek(to: max(0, g.time(atPosition: map.start(max(0, bar)))))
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

private struct TempoEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var tempo = ""
    let baseTempo: Double
    let player: ChartPlayer

    private var rate: Double? {
        guard let bpm = try? Double(tempo, format: .number, lenient: false) else { return nil }
        let rate = bpm / baseTempo
        return ChartPlayer.speedRange.contains(rate) ? rate : nil
    }

    var body: some View {
        let minBPM = (baseTempo * ChartPlayer.speedRange.lowerBound)
            .formatted(.number.precision(.fractionLength(2)).rounded(rule: .up))
        let maxBPM = (baseTempo * ChartPlayer.speedRange.upperBound)
            .formatted(.number.precision(.fractionLength(2)).rounded(rule: .down))
        VStack(alignment: .leading, spacing: 12) {
            Text("Playback Tempo").font(.headline)
            HStack {
                TextField("Tempo in BPM", text: $tempo)
                    .labelsHidden()
                    .focused($focused)
                Text("BPM")
            }
            Text("\(minBPM)–\(maxBPM) BPM").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set Tempo") {
                    guard let rate else { return }
                    player.speed = rate
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(rate == nil || player.isRecording || player.followsMusicApp)
            }
        }
        .padding(20)
        .frame(width: 260)
        .onAppear {
            tempo = (baseTempo * player.speed).formatted(.number.precision(.fractionLength(0...2)))
            focused = true
        }
    }
}

struct PositionLabel: View {
    let song: Song
    let t: Double

    var body: some View {
        let bar = song.grid.map { song.bars.bar(at: $0.position(at: t)) + 1 } ?? 1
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

private struct LoopControl: View {
    let song: Song
    let player: ChartPlayer
    @State private var editing = false
    @State private var firstBar = ""
    @State private var lastBar = ""

    var body: some View {
        let limit = song.barCount
        let activeBars = player.loop.flatMap { range in
            song.grid.map { grid in
                let map = song.bars
                let first = map.bar(at: grid.position(at: range.lowerBound) + 0.0001) + 1
                let last = map.bar(at: grid.position(at: range.upperBound) - 0.0001) + 1
                return max(1, first)...max(1, first, last)
            }
        }
        Button {
            let current = song.grid.map { song.bars.bar(at: $0.position(at: player.position) + 0.0001) + 1 } ?? 1
            let bar = min(max(1, current), limit)
            firstBar = String(activeBars?.lowerBound ?? bar)
            lastBar = String(activeBars?.upperBound ?? bar)
            editing = true
        } label: {
            Label(activeBars.map { "\($0.lowerBound)–\($0.upperBound)" } ?? "Loop", systemImage: "repeat")
                .foregroundStyle(activeBars == nil ? Color.primary : Color.accentColor)
        }
        .fixedSize()
        .help("Choose bars to loop")
        .accessibilityLabel(activeBars.map { "Loop bars \($0.lowerBound) through \($0.upperBound)" } ?? "Loop")
        .disabled(limit == 0 || player.isRecording || player.followsMusicApp)
        .popover(isPresented: $editing) {
            let range = loopRange(limit: limit)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    barField("Start bar", value: $firstBar)
                    barField("End bar", value: $lastBar)
                }
                Text("Bars 1–\(limit)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    if activeBars != nil {
                        Button("Turn Off") {
                            player.clearLoop()
                            editing = false
                        }
                    }
                    Spacer()
                    Button("Set Loop") {
                        guard let range else { return }
                        player.setLoop(range)
                        editing = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(range == nil)
                }
            }
            .padding(14)
            .frame(width: 230)
        }
    }

    private func barField(_ title: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout)
            TextField(title, text: value).labelsHidden().monospacedDigit()
        }
    }

    private func loopRange(limit: Int) -> ClosedRange<Double>? {
        guard let first = Int(firstBar), let last = Int(lastBar),
              first >= 1, last >= first, last <= limit, let grid = song.grid else { return nil }
        let map = song.bars
        let start = max(0, grid.time(atPosition: map.start(first - 1)))
        let end = min(song.duration, grid.time(atPosition: map.end(last - 1)))
        return start < end ? start...end : nil
    }
}

/// Waveform with bar lines, chart density, the active loop, and a scrubbable playhead.
struct Scrubber: View {
    @Environment(AppModel.self) private var model
    let song: Song
    let chart: Chart
    let peaks: [Float]
    @GestureState private var scrubTime: Double?

    var body: some View {
        let p = model.chartPlayer!
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, d = max(0.001, song.duration)
            let time: (CGFloat) -> Double = { x in
                guard w > 0 else { return 0 }
                return min(1, max(0, Double(x / w))) * song.duration
            }
            ZStack {
                // what doesn't move (bars, waveform, chart strip, loop) is drawn once, not every frame
                Canvas { ctx, size in
                    func x(_ t: Double) -> CGFloat { CGFloat(t / d) * w }
                    // bars
                    if let g = song.grid {
                        let map = song.bars
                        var bar = 0
                        while true {
                            let t = g.time(atPosition: map.start(bar))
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
                    if let l = p.loop {
                        ctx.fill(Path(CGRect(x: x(l.lowerBound), y: 0, width: x(l.upperBound) - x(l.lowerBound), height: h)),
                                 with: .color(.accentColor.opacity(0.18)))
                    }
                }
                .drawingGroup()
                // only the playhead redraws each frame while playing
                TimelineView(.animation(paused: !p.isPlaying)) { tl in
                    let now = tl.date                   // an input that changes every frame, so the canvas redraws
                    Canvas { ctx, size in
                    _ = now
                    let px = CGFloat((scrubTime ?? p.position) / d) * w
                    var ph = Path(); ph.move(to: CGPoint(x: px, y: 0)); ph.addLine(to: CGPoint(x: px, y: h))
                    ctx.stroke(ph, with: .color(.accentColor), lineWidth: 2)
                    ctx.fill(Path(ellipseIn: CGRect(x: px - 5, y: -2, width: 10, height: 10)), with: .color(.accentColor))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($scrubTime) { value, preview, _ in
                        preview = time(value.location.x)
                    }
                    .onEnded { value in
                        p.seek(to: time(value.location.x))
                    }
            )
        }
        .help("Click or drag to move the playhead")
    }
}

/// The four tracks you can hear, each a clear on/off — like a stem player.
struct TrackStrip: View {
    @Environment(AppModel.self) private var model
    let song: Song
    let folder: SongFolder
    let line: SongLibrary.Line
    let isTakeChart: Bool

    var body: some View {
        @Bindable var p = model.chartPlayer!
        let split = folder.hasStems
        let takes = SongLibrary.takes(forSongID: song.id)
        VStack(alignment: .leading, spacing: 6) {
            // full names when there's room, short ones in a narrow window
            ViewThatFits(in: .horizontal) {
                chips(short: false, split: split, takes: takes)
                chips(short: true, split: split, takes: takes)
            }
            Text((takes.isEmpty && !split) || !folder.hasAudio ? p.hearing : p.hearing + (split ? "" : " · “Without drums” becomes available once the song is split"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func chips(short: Bool, split: Bool, takes: [(TakeFolder, Take)]) -> some View {
        @Bindable var p = model.chartPlayer!
        return HStack(spacing: 8) {
                if !folder.hasAudio { chip("Click", "metronome", "The click on every beat (this chart has no recording)", $p.musicOn) }
                else { chip(split ? (short ? "Music" : "Music without drums") : "The song", "music.note", "From the recording", $p.musicOn) }
                if split { chip(short ? "Drums" : "The song's drums", "waveform", "Separated from the recording", $p.songDrumsOn) }
                chip(isTakeChart ? "Take chart" : line == .mine ? "My chart" : (short ? "Chart" : "Song's chart"), "music.note.list", "The notation, played by the kit", $p.chartOn)
                HStack(spacing: 0) {
                    chip(short ? "My take" : (p.mine.map { "My take · \($0.name)" } ?? "My take"), "person.wave.2",
                         "What you played, in step with the song, played by the kit", Binding(get: { p.takeOn }, set: { on in
                             if on, p.mine == nil, let (f, t) = takes.first { p.useTake(f, take: t, tightened: false) } else { p.takeOn = on }
                         }))
                        .disabled(takes.isEmpty)
                    Menu {
                        ForEach(takes, id: \.0) { f, t in
                            Button(Format.takeLabel(t)) { p.useTake(f, take: t, tightened: false) }
                        }
                    } label: { EmptyView() }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(takes.isEmpty)
                        .help("Choose which take")
                }
                Spacer(minLength: 0)
        }
    }

    private func chip(_ title: String, _ icon: String, _ help: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { Label(title, systemImage: icon).lineLimit(1) }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .tint(on.wrappedValue ? .accentColor : .secondary)
            .help(help)
    }
}

struct MixPopover: View {
    @Environment(AppModel.self) private var model
    let folder: SongFolder

    var body: some View {
        @Bindable var p = model.chartPlayer!
        let split = folder.hasStems
        VStack(alignment: .leading, spacing: 12) {
            Text("Levels").font(.headline)
            slider(split ? "Music without drums" : "The song", "music.note", $p.musicLevel)
            if split { slider("The song's drums", "waveform", $p.songDrumsLevel) }
            slider("The chart", "music.note.list", $p.chartLevel)
            slider("My take", "person.wave.2", $p.takeLevel)
        }
        .padding(16)
        .frame(width: 280)
    }

    private func slider(_ title: String, _ icon: String, _ v: Binding<Float>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon).font(.callout)
            Slider(value: v, in: 0...1)
        }
    }
}
