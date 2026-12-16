import AVFoundation
import LocaldrumKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Timing") {
                Picker("Judging", selection: $model.settings.strictness) {
                    ForEach(Strictness.allCases) { s in
                        Text("\(s.name) (±\(Int(s.tight)) ms)").tag(s)
                    }
                }
                LabeledContent("Click delay") {
                    HStack {
                        TextField("", value: $model.settings.outputLatencyMs, format: .number)
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                        Text("ms")
                    }
                }
                LabeledContent("Pad delay") {
                    HStack {
                        TextField("", value: $model.settings.inputLatencyMs, format: .number)
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                        Text("ms")
                    }
                }
                calibrationRow
                LabeledContent {
                    HStack {
                        TextField("", value: $model.settings.songDelayMs, format: .number)
                            .frame(width: 60)
                            .multilineTextAlignment(.trailing)
                        Text("ms")
                    }
                } label: {
                    Text("Song delay")
                    Text("If your hits on a song all look late, the music reaches your ears later than the app reports. Enter that delay here.")
                }
            }

            Section("Charts") {
                Toggle("Make a chart when I play along with a song", isOn: $model.settings.autoChart)
                Toggle("Keep each song's recording on this Mac", isOn: $model.settings.keepRecordings)
                Text("localdrum records a song while it plays in Spotify and, once it has heard the whole song, makes the drum chart from the recording. Kept recordings (in the song's folder) let you re-chart later and practise with the real song. They stay on this Mac — check your music service's terms.")
                    .font(.callout).foregroundStyle(.secondary)
                ChartMakerSetupRow()
                LabeledContent {
                    TextField("", text: Binding(get: { model.settings.yourName ?? "" },
                                                set: { model.settings.yourName = $0.isEmpty ? nil : $0 }), prompt: Text("Optional"))
                        .frame(width: 180)
                } label: {
                    Text("Your name")
                    Text("Printed on charts you export (“Transcribed by …”).")
                }
            }

            Section("iPad") {
                Toggle("Show the screen on an iPad", isOn: $model.settings.stageOn)
                Text("Put an iPad on the music stand: it shows the chart with its cursor and the practice block under way, and plays, pauses and moves on for you. Install localdrum Stage on the iPad (scripts/build-ipad.sh). Only on your local network, and only for an iPad given the code below.")
                    .font(.callout).foregroundStyle(.secondary)
                if model.settings.stageOn {
                    LabeledContent("Pairing code") {
                        HStack {
                            Text(model.stage.code).font(.title3.monospacedDigit().weight(.semibold)).textSelection(.enabled)
                            Button("New Code") { model.stage.newCode() }
                                .help("Every iPad has to be given the new code")
                        }
                    }
                    LabeledContent("Status") {
                        switch model.stage.state {
                        case .ready: Text(model.stage.connected.isEmpty ? "Waiting for an iPad" : "Showing on " + model.stage.connected.joined(separator: ", "))
                        case .starting: Text("Starting…")
                        case .failed(let e): Text("Couldn't start: \(e)").foregroundStyle(.red)
                        case .off: Text("Off")
                        }
                    }
                }
            }

            Section("Sound") {
                Slider(value: $model.settings.clickVolume, in: 0...1) { Text("Click volume") }
                Toggle("Accent the first beat", isOn: $model.settings.accentFirstBeat)
                DrumSoundRow()
                Toggle("Play kit sounds on this Mac", isOn: $model.settings.playKitSounds)
                Text("Most players listen to the drum module itself. Turn this on to hear the kit through the Mac instead.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section("Camera") {
                Toggle("Record video with every take", isOn: $model.settings.recordVideo)
                Picker("Camera", selection: $model.settings.cameraID) {
                    Text("Default").tag(String?.none)
                    ForEach(model.cameras) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Microphone", selection: $model.settings.microphoneID) {
                    Text("Default").tag(String?.none)
                    ForEach(model.microphones) { Text($0.name).tag(Optional($0.id)) }
                }
                Text("Your iPhone works as a camera (Continuity Camera). Video and hits share one clock, so they always line up.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section("Storage") {
                LabeledContent("Takes") {
                    Button(Paths.takesRoot.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                        try? FileManager.default.createDirectory(at: Paths.takesRoot, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(Paths.takesRoot)
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 560)
        .onAppear { model.refreshDevices() }
    }

    @ViewBuilder private var calibrationRow: some View {
        if let c = model.calibration {
            VStack(alignment: .leading, spacing: 8) {
                Text("Hit the snare exactly with each click.").font(.headline)
                ProgressView(value: Double(c.beatsHeard), total: Double(Calibration.beats + 1))
                HStack {
                    Text("\(c.deviations.count) hits").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("Cancel") { model.cancelCalibration() }
                }
            }
        } else {
            LabeledContent {
                Button("Calibrate…") { model.startCalibration() }
                    .disabled(!model.kitConnected)
            } label: {
                Text("Calibrate")
                Text("Play along with 20 clicks; localdrum sets the click delay so that playing with the click scores 0 ms.")
            }
        }
    }
}

/// Status of the chart maker, with a one-time setup.
struct ChartMakerSetupRow: View {
    @State private var running = false
    @State private var lastLine = ""
    @State private var installed = ChartMaker.isInstalled

    static var hasADTOF: Bool {
        let site = ChartMaker.pythonURL.deletingLastPathComponent().deletingLastPathComponent().appending(path: "lib")
        let items = (try? FileManager.default.contentsOfDirectory(atPath: site.path)) ?? []
        return items.contains { FileManager.default.fileExists(atPath: site.appending(path: "\($0)/site-packages/adtof_pytorch").path) }
    }

    var body: some View {
        LabeledContent {
            if installed {
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if running {
                ProgressView().controlSize(.small)
            } else {
                Button("Set Up…") { install() }
            }
        } label: {
            Text("Chart maker")
            Text(installed ? (Self.hasADTOF ? "Drum separation (Demucs) and transcription (ADTOF) run on this Mac." : "Drum separation and transcription run on this Mac (built-in transcription; set up again for ADTOF).") :
                    (running ? (lastLine.isEmpty ? "Downloading (about 1 GB)…" : lastLine)
                             : "A one-time download (about 1 GB) of the drum separation model and its tools."))
        }
    }

    private func install() {
        guard let script = Bundle.main.resourceURL?.appending(path: "transcriber/install.sh") else { return }
        running = true
        let p = Process()
        p.executableURL = URL(filePath: "/bin/zsh")
        p.arguments = [script.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(data: h.availableData, encoding: .utf8) ?? ""
            if let line = s.split(separator: "\n").last.map(String.init), !line.isEmpty {
                Task { @MainActor in lastLine = String(line.prefix(80)) }
            }
        }
        p.terminationHandler = { _ in
            Task { @MainActor in
                running = false
                installed = ChartMaker.isInstalled
                if !installed { lastLine = "Setup failed — see the README (needs uv)." }
            }
        }
        try? p.run()
    }
}

/// The drum sound for charts and your versions: an instrument plugin (Audio Unit) you installed, or the Mac's basic kit.
struct DrumSoundRow: View {
    @Environment(AppModel.self) private var model
    @State private var plugins = PluginDrums.installed()

    var body: some View {
        let d = PluginDrums.shared
        let _ = model.drumSoundChanges                 // redraw when the plugin loads or its settings change
        LabeledContent {
            HStack {
                Picker("Drum sound", selection: Binding(get: { model.settings.drumPlugin }, set: { model.setDrumPlugin($0) })) {
                    Text("Mac basic drums").tag(PluginRef?.none)
                    ForEach(plugins, id: \.self) { c in Text(c.name).tag(Optional(PluginDrums.ref(c))) }
                }
                .labelsHidden()
                .fixedSize()
                if d.status == .ready || d.status == .silent {
                    Button("Open…") { d.openWindow() }.help("The plugin's own window: choose its kit and mix")
                }
            }
        } label: {
            Text("Drum sound")
            switch d.status {
            case .off:
                Text(plugins.isEmpty
                     ? "Charts and your versions play with the Mac's basic drums. For a produced kit like GarageBand's, install a drum instrument plugin (Audio Unit), then pick it here."
                     : "Charts and your versions play with the Mac's basic drums. Pick a drum plugin for a produced kit.")
            case .silent:
                Text("\(d.ref?.name ?? "The plugin") is loaded but has no kit yet: click Open…, choose a kit in its window, then close it.")
                    .foregroundStyle(.orange)
            case .loading: Text("Loading \(d.ref?.name ?? "the plugin")… (big kits take a while)")
            case .ready:
                Text("Charts and your versions play through \(d.ref?.name ?? "the plugin"). Changes in its window apply to the next playback.")
                if !d.silentDrums.isEmpty {
                    Text("No sound from: \(d.silentDrums.map(\.name).joined(separator: ", ")). Its kit may not have them, or the plugin puts them on other keys (see README › Drum sound).")
                        .foregroundStyle(.orange)
                }
            case let .failed(why): Text("\(d.ref?.name ?? "The plugin") didn't load: \(why).").foregroundStyle(.orange)
            }
        }
        .onAppear { plugins = PluginDrums.installed() }
    }
}
