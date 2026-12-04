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
            }

            Section("Sound") {
                Slider(value: $model.settings.clickVolume, in: 0...1) { Text("Click volume") }
                Toggle("Accent the first beat", isOn: $model.settings.accentFirstBeat)
                DrumKitSetupRow()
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

/// The sampled drum kit used to render charts and your versions.
struct DrumKitSetupRow: View {
    @State private var running = false
    @State private var lastLine = ""
    @State private var installed = KitSampler.installedKit != nil

    var body: some View {
        LabeledContent {
            if installed {
                Label(KitSampler.kitName, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if running {
                ProgressView().controlSize(.small)
            } else {
                Button("Download…") { install() }
            }
        } label: {
            Text("Drum sound")
            Text(installed ? "Charts and your versions are played with a multi-sampled acoustic kit (Virtuosity Drums, public domain)."
                 : running ? (lastLine.isEmpty ? "Downloading about 1.2 GB…" : lastLine)
                 : "A real, multi-sampled acoustic kit for charts and your versions (Virtuosity Drums, public domain, about 1.2 GB). Without it: the Mac's basic drum sounds.")
            if installed && KitSampler.shared == nil { Text("Restart localdrum to use it.").foregroundStyle(.orange) }
        }
    }

    private func install() {
        guard let script = Bundle.main.resourceURL?.appending(path: "kits/install-drumkit.sh") else { return }
        running = true
        let p = Process()
        p.executableURL = URL(filePath: "/bin/zsh")
        p.arguments = [script.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(data: h.availableData, encoding: .utf8) ?? ""
            if let line = s.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).last.map(String.init), !line.isEmpty {
                Task { @MainActor in lastLine = String(line.prefix(80)) }
            }
        }
        p.terminationHandler = { _ in
            Task { @MainActor in
                running = false
                installed = KitSampler.installedKit != nil
                if !installed { lastLine = "Download failed — try again, or run scripts/install-drumkit.sh." }
            }
        }
        try? p.run()
    }
}
