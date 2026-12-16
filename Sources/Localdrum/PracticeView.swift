import LocaldrumKit
import SwiftUI

struct PracticeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if let run = model.exercise {
                ExerciseBanner(run: run)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
            } else {
                NowPlayingBar()
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                StatsRow()
                    .padding(.horizontal, 28)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
            }
            LiveLanes()
                .padding(.horizontal, 20)
            TimingMeter()
                .frame(height: 56)
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .opacity(model.settings.mode == .click && model.exercise == nil ? 1 : 0)
            if let last = model.lastTake, model.recording == nil, model.exercise == nil {
                LastTakeCard(folder: last.folder, analysis: last.analysis)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if model.exercise == nil {
                ControlBar()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            } else {
                Spacer().frame(height: 16)
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.settings.recordVideo {
                CameraThumb()
                    .padding(16)
            }
        }
        .animation(.smooth, value: model.lastTake?.folder)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: $model.settings.mode) {
                    ForEach(PracticeMode.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .disabled(model.recording != nil || model.exercise != nil)
            }
        }
        .navigationTitle("Practice")
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            if model.settings.mode == .click { model.toggleClick() }
            return .handled
        }
    }
}

// MARK: - numbers

struct StatsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.stats
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if model.settings.mode == .click {
                BigNumber(value: s.inTime.map(Format.percent) ?? "–", caption: "In time")
                BigNumber(value: s.meanMs.map(Format.tendency) ?? "–", caption: "Tendency")
                BigNumber(value: s.sdMs.map(Format.spread) ?? "–", caption: "Steadiness")
                BigNumber(value: "\(Int(model.isClicking ? (s.bpm ?? model.settings.bpm) : model.settings.bpm))", caption: "BPM")
            } else {
                BigNumber(value: s.bpm.map { "\(Int($0.rounded()))" } ?? "–", caption: "Your tempo")
                BigNumber(value: "\(model.hitCount)", caption: model.recording == nil ? "Hits" : "Hits this take")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Play freely")
                        .font(.title3.weight(.semibold))
                    Text("Your tempo is found from what you play. Record a take to see how steady it was.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            BeatDots()
        }
    }
}

struct BigNumber: View {
    var value: String
    var caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
            Text(caption)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 190, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One dot per beat of the bar; the current beat lights up.
struct BeatDots: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.animation(paused: !model.isClicking)) { ctx in
            let now = HostClock.now()
            let current = model.beats.last { $0.host <= now }
            let bpb = model.settings.beatsPerBar
            HStack(spacing: 8) {
                ForEach(0..<bpb, id: \.self) { i in
                    let on = model.isClicking && current.map { $0.beat % bpb == i } == true
                    let fresh = current.map { now - $0.host < 0.12 } ?? false
                    Circle()
                        .fill(on ? (i == 0 ? Color.accentColor : Color.primary) : Color.secondary.opacity(0.25))
                        .frame(width: i == 0 ? 14 : 11, height: i == 0 ? 14 : 11)
                        .scaleEffect(on && fresh ? 1.35 : 1)
                        .opacity(on && current?.audible == false ? 0.45 : 1)
                }
            }
            .animation(.snappy(duration: 0.12), value: current?.beat)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - lanes

struct LiveLanes: View {
    @Environment(AppModel.self) private var model
    static let past = 4.0
    static let future = 1.0

    var body: some View {
        TimelineView(.animation) { _ in
            let now = HostClock.now()
            Canvas { ctx, size in
                LaneCanvas.draw(ctx: ctx, size: size, from: now - Self.past, to: now + Self.future, now: now,
                                hits: model.hits.map { ($0.host, $0.piece.lane, $0.velocity, $0.grade) },
                                grid: gridLines(now: now), labelWidth: 78,
                                targets: model.exerciseTargets(from: now - Self.past, to: now + Self.future).map { ($0.0, $0.1.lane) })
            }
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            if !model.kitConnected {
                ContentUnavailableView("Connect your drum kit",
                                       systemImage: "cable.connector",
                                       description: Text("Plug the module into this Mac with USB. localdrum finds it automatically."))
            } else if model.hits.isEmpty && !model.isClicking && model.exercise == nil {
                Text(model.settings.mode == .click ? "Press Space to start the metronome — then play." : "Just play.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Live view of your hits")
    }

    private func gridLines(now: Double) -> [LaneCanvas.GridLine] {
        guard model.settings.mode == .click, model.isClicking, let last = model.beats.last else { return [] }
        let p = 60 / last.bpm
        let bpb = model.exercise?.exercise.beatsPerBar ?? model.settings.beatsPerBar
        let sub = model.settings.subdivision
        var lines: [LaneCanvas.GridLine] = []
        let lo = now - Self.past - p, hi = now + Self.future + p
        var k = Int(floor((lo - last.host) / p))
        while last.host + Double(k) * p < hi {
            let t = last.host + Double(k) * p
            let beat = last.beat + k
            lines.append(.init(t: t, kind: beat % bpb == 0 ? .bar : .beat))
            for s in 1..<max(1, sub) { lines.append(.init(t: t + Double(s) * p / Double(sub), kind: .sub)) }
            k += 1
        }
        return lines
    }
}

/// Draws drum lanes (rows), a time grid and hits. Shared by the live view and the take review.
enum LaneCanvas {
    struct GridLine { var t: Double; var kind: Kind; enum Kind { case bar, beat, sub } }
    static let lanes: [Lane] = [.crash, .ride, .hihat, .tom1, .tom2, .floorTom, .snare, .kick]

    static func draw(ctx: GraphicsContext, size: CGSize, from t0: Double, to t1: Double, now: Double?,
                     hits: [(Double, Lane, Int, TimingGrade?)], grid: [GridLine], labelWidth: CGFloat,
                     playhead: Double? = nil, targets: [(Double, Lane)] = []) {
        let top: CGFloat = 10, bottom: CGFloat = 10
        let rowH = (size.height - top - bottom) / CGFloat(lanes.count)
        let x0 = labelWidth, w = size.width - labelWidth - 12
        func x(_ t: Double) -> CGFloat { x0 + CGFloat((t - t0) / (t1 - t0)) * w }
        func y(_ lane: Lane) -> CGFloat {
            let i = lanes.firstIndex(of: lane == .other ? .snare : lane) ?? 0
            return top + rowH * (CGFloat(i) + 0.5)
        }
        // rows
        for (i, lane) in lanes.enumerated() {
            let yc = top + rowH * (CGFloat(i) + 0.5)
            var line = Path()
            line.move(to: CGPoint(x: x0, y: yc))
            line.addLine(to: CGPoint(x: x0 + w, y: yc))
            ctx.stroke(line, with: .color(.secondary.opacity(0.12)), lineWidth: 1)
            ctx.draw(Text(lane.name).font(.callout).foregroundStyle(.secondary),
                     at: CGPoint(x: 14, y: yc), anchor: .leading)
        }
        // grid
        for g in grid where g.t >= t0 && g.t <= t1 {
            var p = Path()
            p.move(to: CGPoint(x: x(g.t), y: top))
            p.addLine(to: CGPoint(x: x(g.t), y: size.height - bottom))
            switch g.kind {
            case .bar: ctx.stroke(p, with: .color(.primary.opacity(0.35)), lineWidth: 1.5)
            case .beat: ctx.stroke(p, with: .color(.primary.opacity(0.16)), lineWidth: 1)
            case .sub: ctx.stroke(p, with: .color(.primary.opacity(0.06)), lineWidth: 1)
            }
        }
        // now / playhead
        if let n = now ?? playhead, n >= t0, n <= t1 {
            var p = Path()
            p.move(to: CGPoint(x: x(n), y: 2))
            p.addLine(to: CGPoint(x: x(n), y: size.height - 2))
            ctx.stroke(p, with: .color(.accentColor), lineWidth: 2)
        }
        // targets: what to play (hollow)
        for (t, lane) in targets where t >= t0 - 0.05 && t <= t1 {
            let c = CGPoint(x: x(t), y: y(lane))
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)),
                       with: .color(.primary.opacity(0.55)), lineWidth: 2)
        }
        // hits
        for (t, lane, vel, grade) in hits where t >= t0 - 0.05 && t <= t1 {
            let r = 4 + 6 * CGFloat(vel) / 127
            let c = CGPoint(x: x(t), y: y(lane))
            let color = grade?.color ?? .accentColor
            let fade = now.map { max(0.25, 1 - ($0 - t) / 4.5) } ?? 1
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                     with: .color(color.opacity(fade)))
        }
    }
}

// MARK: - early / late meter

struct TimingMeter: View {
    @Environment(AppModel.self) private var model
    static let range = 60.0

    var body: some View {
        let recent = Array(model.hits.suffix(16).filter { $0.deviationMs != nil })
        GeometryReader { geo in
            let w = geo.size.width, mid = w / 2
            ZStack {
                Capsule()
                    .fill(.quaternary.opacity(0.6))
                    .frame(height: 10)
                // in-time zone
                Capsule()
                    .fill(Color.green.opacity(0.22))
                    .frame(width: w * model.settings.strictness.tight / Self.range, height: 10)
                Rectangle()
                    .fill(.secondary)
                    .frame(width: 1.5, height: 22)
                ForEach(Array(recent.enumerated()), id: \.element.id) { i, h in
                    let d = max(-Self.range, min(Self.range, h.deviationMs ?? 0))
                    let newest = i == recent.count - 1
                    Circle()
                        .fill((h.grade ?? .inTime).color)
                        .frame(width: newest ? 16 : 9, height: newest ? 16 : 9)
                        .opacity(newest ? 1 : 0.25 + 0.6 * Double(i) / Double(max(1, recent.count)))
                        .offset(x: CGFloat(d / Self.range) * mid)
                }
                HStack {
                    Text("Early")
                    Spacer()
                    if let d = recent.last?.deviationMs {
                        Text(Format.signedMs(d)).monospacedDigit().foregroundStyle(.primary)
                    }
                    Spacer()
                    Text("Late")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .offset(y: 22)
            }
            .frame(maxHeight: .infinity)
        }
        .animation(.snappy(duration: 0.15), value: recent.last?.id)
        .accessibilityElement()
        .accessibilityLabel("Last hit")
        .accessibilityValue(recent.last?.deviationMs.map(Format.signedMs) ?? "none")
    }
}

// MARK: - controls

struct ControlBar: View {
    @Environment(AppModel.self) private var model
    @State private var showTempo = false
    @State private var showTrainer = false
    @State private var showGap = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(compact: false)
            bar(compact: true)
        }
    }

    private func bar(compact: Bool) -> some View {
        @Bindable var model = model
        let s = model.settings
        let rec = model.recording != nil
        return GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if s.mode == .click {
                    HStack(spacing: 4) {
                        Button { model.setTempo(s.bpm - 1) } label: { Image(systemName: "minus") }
                            .buttonStyle(.borderless)
                            .help("Slower (⌘↓)")
                        Button { showTempo.toggle() } label: {
                            VStack(spacing: 0) {
                                Text("\(Int(s.bpm))").font(.title2.weight(.semibold)).monospacedDigit()
                                Text("BPM").font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(width: 58)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showTempo) { TempoPopover() }
                        Button { model.setTempo(s.bpm + 1) } label: { Image(systemName: "plus") }
                            .buttonStyle(.borderless)
                            .help("Faster (⌘↑)")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect()

                    Menu {
                        Picker("Beats per bar", selection: $model.settings.beatsPerBar) {
                            ForEach([2, 3, 4, 5, 6, 7], id: \.self) { Text("\($0)/4").tag($0) }
                        }
                        Picker("Grid", selection: $model.settings.subdivision) {
                            Text("Quarter notes").tag(1)
                            Text("Eighth notes").tag(2)
                            Text("Triplets").tag(3)
                            Text("Sixteenth notes").tag(4)
                            Text("Sextuplets").tag(6)
                        }
                    } label: {
                        Text("\(s.beatsPerBar)/4 · \(Self.gridName(s.subdivision))")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.glass)
                    .fixedSize()
                    .help("Time signature and the grid hits are judged against")

                    Button { showTrainer.toggle() } label: {
                        Label("Speed trainer", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .buttonStyle(.glass(s.trainerOn ? .regular.tint(.accentColor) : .regular))
                    .popover(isPresented: $showTrainer) { TrainerPopover() }

                    Button { showGap.toggle() } label: {
                        Label("Gap click", systemImage: "speaker.slash")
                    }
                    .buttonStyle(.glass(s.gapOn ? .regular.tint(.accentColor) : .regular))
                    .popover(isPresented: $showGap) { GapPopover() }
                }

                Spacer(minLength: 8)

                Button { model.settings.recordVideo.toggle() } label: {
                    Label("Camera", systemImage: s.recordVideo ? "video.fill" : "video.slash")
                }
                .buttonStyle(.glass)
                .disabled(rec)
                .help("Record video with every take")

                if s.mode == .click {
                    Button { model.toggleClick() } label: {
                        Label(model.isClicking ? "Stop" : "Start", systemImage: model.isClicking ? "stop.fill" : "play.fill")
                            .frame(minWidth: 64)
                    }
                    .buttonStyle(.glass)
                    .help("Start or stop the metronome (Space)")
                    .disabled(rec)
                }

                RecordButton()
            }
            .labelStyle(compact ? AnyLabelStyle(.iconOnly) : AnyLabelStyle(.titleAndIcon))
            .controlSize(.large)
            .fixedSize(horizontal: !compact, vertical: false)
        }
    }

    static func gridName(_ s: Int) -> String {
        switch s {
        case 1: "♩"
        case 2: "♪"
        case 3: "triplets"
        case 4: "16ths"
        case 6: "sextuplets"
        default: "1/\(s)"
        }
    }
}

struct RecordButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rec = model.recording
        Button { model.toggleRecording() } label: {
            HStack(spacing: 8) {
                Image(systemName: rec == nil ? "record.circle" : "stop.circle.fill")
                    .symbolEffect(.pulse, isActive: rec != nil)
                if let rec {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text(Format.duration(HostClock.now() - rec.startHost)).monospacedDigit()
                    }
                } else {
                    Text("Record")
                }
            }
            .frame(minWidth: 96)
        }
        .buttonStyle(.glassProminent)
        .tint(.red)
        .disabled(model.isSaving)
        .help("Record a take (⌘R)")
    }
}

struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ style: S) { make = { AnyView(Label($0).labelStyle(style)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

struct TempoPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tempo").font(.headline)
            HStack {
                Slider(value: Binding(get: { model.settings.bpm }, set: { model.setTempo($0) }), in: 30...250)
                Text("\(Int(model.settings.bpm)) BPM").monospacedDigit().frame(width: 70, alignment: .trailing)
            }
            HStack {
                ForEach([60, 80, 100, 120, 140], id: \.self) { v in
                    Button("\(v)") { model.setTempo(Double(v)) }
                }
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

struct TrainerPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Toggle("Speed trainer", isOn: $model.settings.trainerOn)
            Text("The metronome speeds up while you play, so you build speed without stopping.")
                .font(.callout).foregroundStyle(.secondary)
            Stepper("Add \(Int(model.settings.trainerStep)) BPM", value: $model.settings.trainerStep, in: 1...20)
            Stepper("every \(model.settings.trainerBars) bars", value: $model.settings.trainerBars, in: 1...16)
            Stepper("up to \(Int(model.settings.trainerMax)) BPM", value: $model.settings.trainerMax, in: 40...300, step: 5)
        }
        .formStyle(.grouped)
        .frame(width: 320)
        .disabled(model.isClicking)
    }
}

struct GapPopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Toggle("Gap click", isOn: $model.settings.gapOn)
            Text("The click goes silent for a few bars. Keep time on your own — your timing is still measured.")
                .font(.callout).foregroundStyle(.secondary)
            Stepper("Play \(model.settings.gapPlayBars) bars", value: $model.settings.gapPlayBars, in: 1...8)
            Stepper("then \(model.settings.gapMuteBars) silent", value: $model.settings.gapMuteBars, in: 1...8)
        }
        .formStyle(.grouped)
        .frame(width: 320)
        .disabled(model.isClicking)
    }
}

struct LastTakeCard: View {
    @Environment(AppModel.self) private var model
    let folder: TakeFolder
    let analysis: TakeAnalysis?

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Take saved").font(.headline)
                Text(analysis?.summary ?? "Not enough hits to judge the timing.")
                    .font(.callout).foregroundStyle(.secondary)
                if let sf = model.lastSong, let song = try? sf.song() {
                    let n = sf.proposals().pending.count
                    Text(n > 0 ? "\(song.title): \(n) bar\(n == 1 ? "" : "s") to review for your chart" : "\(song.title): played as charted")
                        .font(.callout).foregroundStyle(.tint)
                }
            }
            Spacer()
            if let sf = model.lastSong {
                Button("Open Song") { model.selection = .song(sf.url) }
            }
            Button("Review") { model.selection = .take(folder.url) }
                .buttonStyle(.borderedProminent)
            Button { model.lastTake = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Dismiss")
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct CameraThumb: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.cameraAllowed {
                CameraPreview(session: model.camera.session)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "video.slash")
                    Text("Allow camera access in System Settings › Privacy & Security.")
                        .font(.caption)
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
                .padding()
            }
        }
        .frame(width: 256, height: 144)
        .background(.black.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .topLeading) {
            if model.recording != nil {
                Circle().fill(.red).frame(width: 10, height: 10).padding(8)
            }
        }
        .shadow(radius: 8, y: 2)
    }
}

// MARK: - song / exercise

/// The song that's playing and its chart: none yet · being made (with progress) · partly made · ready.
struct NowPlayingBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cm = model.chartMaker
        HStack(spacing: 12) {
            if let t = model.nowPlaying {
                Image(systemName: t.playing ? "music.note" : "pause.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .symbolEffect(.pulse, isActive: t.playing)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.headline).lineLimit(1)
                    Text(t.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 16)
                status(t, cm)
            } else {
                Image(systemName: "music.note").font(.title3).foregroundStyle(.tertiary)
                Text("Play a song in Spotify to practise along with it — localdrum writes its drum chart for you.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func status(_ t: NowPlaying.Track, _ cm: ChartMaker) -> some View {
        let _ = model.songsRevision + cm.revision
        let folder = model.songFolder(id: t.id)
        let chart = folder?.currentChart()
        if cm.songID == t.id && (cm.isListening || cm.phase == .making) {
            VStack(alignment: .trailing, spacing: 4) {
                if cm.phase == .making {
                    Text("Making the chart").font(.callout.weight(.medium))
                    ProgressView().progressViewStyle(.linear).frame(width: 200)
                    Text((cm.working ?? "Working") + "… (about a minute)").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        Text("Recording the song").font(.callout.weight(.medium))
                        Text(Format.percent(cm.progress)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    ProgressView(value: cm.progress).frame(width: 200)
                    Text(cm.phase == .paused ? "Paused with the song — what's recorded is kept"
                         : "The chart is made once the whole song has played. Skipping around is fine.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let e = cm.lastError {
                    Text(e.prefix(70)).font(.caption2).foregroundStyle(.orange).lineLimit(1)
                }
            }
            if cm.phase != .making { Button("Stop") { cm.stop() } }
        } else if cm.phase == .needsSetup {
            Text("Making charts needs a one-time setup").font(.callout).foregroundStyle(.secondary)
            SettingsLink { Text("Set Up…") }
        } else if case let .failed(msg) = cm.phase, cm.songID == t.id {
            Label(msg, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange).lineLimit(2)
            Button("Try Again") { model.makeChart() }
        } else if let folder, let chart {
            let pending = folder.proposals().pending.count
            Button {
                model.selection = .song(folder.url)
            } label: {
                Label(pending > 0 ? "Chart v\(chart.version) · \(pending) to review" : "Chart v\(chart.version)", systemImage: "music.note.list")
            }
            .buttonStyle(.borderedProminent)
        } else if let folder, let done = model.recordedShare(folder), done > 0 {
            Text("Recorded \(Format.percent(done)) of the song").font(.callout.weight(.medium))
            Button("Continue") { model.makeChart() }
            Button("View") { model.selection = .song(folder.url) }
        } else {
            VStack(alignment: .trailing, spacing: 2) {
                Text("No chart yet").font(.callout.weight(.medium))
                Text(model.settings.autoChart ? "Starts by itself when you play along · takes one play of the song" : "Takes one play of the song")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Make a Chart") { model.makeChart() }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// "Chart ready" — shown once when a song's chart is finished.
struct ChartReadyToast: View {
    @Environment(AppModel.self) private var model
    let folder: SongFolder

    var body: some View {
        let song = try? folder.song()
        HStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 1) {
                Text("Automatic draft ready: \(song?.title ?? "")").font(.headline)
                Text("\(song?.barCount ?? 0) bars. Review the transcription with your agent or open the draft.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Button("Review with Agent") {
                model.selection = .song(folder.url)
                model.chartMaker.finished = nil
                model.transcribeWithAgent(folder)
            }
            Button("Open") {
                model.selection = .song(folder.url)
                model.chartMaker.finished = nil
            }
            .buttonStyle(.borderedProminent)
            Button { model.chartMaker.finished = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
        }
        .padding(14)
        .glassEffect(in: RoundedRectangle(cornerRadius: 16))
        .padding(.top, 12)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct ExerciseBanner: View {
    @Environment(AppModel.self) private var model
    let run: ExerciseRun

    var body: some View {
        let ex = run.exercise
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ex.songTitle).font(.callout).foregroundStyle(.secondary)
                    Text(ex.title).font(.title2.weight(.semibold))
                }
                Spacer()
                HStack(spacing: 6) {
                    Button { model.changeExerciseSpeed(by: -0.05) } label: { Image(systemName: "tortoise") }
                        .help("5% slower")
                    Text("\(Int(ex.bpm)) BPM").monospacedDigit().frame(minWidth: 70)
                    Button { model.changeExerciseSpeed(by: 0.05) } label: { Image(systemName: "hare") }
                        .help("5% faster")
                }
                .buttonStyle(.glass)
                Button("Done") { model.stopExercise() }
                    .buttonStyle(.glassProminent)
            }
            HStack(spacing: 8) {
                if run.passes.isEmpty {
                    Text("One bar count-in, then play the circles. The loop repeats until you press Done.")
                        .foregroundStyle(.secondary)
                }
                ForEach(run.passes.suffix(8)) { p in
                    let good = p.result.score >= 0.9 && p.result.extra.count <= 1
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pass \(p.index + 1)").font(.caption).foregroundStyle(.secondary)
                        Text(p.summary).font(.callout.weight(.medium)).monospacedDigit()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background((good ? Color.green : Color.orange).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer()
                if let last = run.passes.last, last.result.score >= 0.9, last.result.extra.count <= 1,
                   run.passes.suffix(2).count == 2, run.passes.suffix(2).allSatisfy({ $0.result.score >= 0.9 }), ex.speed < 1 {
                    Button("Clean twice — go 5% faster") { model.changeExerciseSpeed(by: 0.05) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}
