import Accelerate
import AVFoundation
import AudioToolbox
import AppKit
import CoreAudioKit
import LocaldrumKit

/// Drum sound from an instrument plugin (Audio Unit) the user installed — a produced, mixed drum kit like the ones
/// in GarageBand or Logic. Charts and takes are rendered through it offline (faster than real time). Its settings
/// (kit, mix) are the plugin's own, edited in its window and kept in `~/.config/localdrum/plugins/<id>.plist`.
@MainActor final class PluginDrums {
    static let shared = PluginDrums()

    /// silent: loaded, but no sound yet — sampled kits often open with no kit chosen (choose one in its window)
    enum Status: Equatable { case off, loading, silent, ready, failed(String) }
    private(set) var status: Status = .off
    private(set) var ref: PluginRef?
    private var unit: AVAudioUnitMIDIInstrument?
    private var engine: AVAudioEngine?
    /// changes with the plugin and its settings, so renders made with other settings aren't reused
    private(set) var tag = "gm"
    var onChange: (() -> Void)?
    private var window: NSWindow?

    let rate = 44_100.0
    /// MIDI channel for the drums (0-based): 9 is General MIDI's drum channel
    var channel: UInt8 = 9

    /// Instrument plugins on this Mac (not Apple's basic synths).
    static func installed() -> [AVAudioUnitComponent] {
        let any = AudioComponentDescription(componentType: kAudioUnitType_MusicDevice, componentSubType: 0, componentManufacturer: 0,
                                            componentFlags: 0, componentFlagsMask: 0)
        return AVAudioUnitComponentManager.shared().components(matching: any)
            .filter { $0.audioComponentDescription.componentManufacturer != kAudioUnitManufacturer_Apple }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func ref(_ c: AVAudioUnitComponent) -> PluginRef {
        let d = c.audioComponentDescription
        return PluginRef(type: d.componentType, subType: d.componentSubType, manufacturer: d.componentManufacturer,
                         name: c.name, manufacturerName: c.manufacturerName)
    }

    private static func stateFile(_ r: PluginRef) -> URL { Paths.home.appending(path: "plugins/\(r.id).plist") }

    /// Load a plugin (nil: none). It's ready once it makes sound — sampled kits load their samples after opening.
    func load(_ r: PluginRef?) async {
        saveState()
        window?.close()
        window = nil
        engine?.stop()
        engine = nil
        unit = nil
        ref = r
        guard let r else { status = .off; tag = "gm"; onChange?(); return }
        status = .loading
        onChange?()
        let desc = AudioComponentDescription(componentType: r.type, componentSubType: r.subType, componentManufacturer: r.manufacturer,
                                             componentFlags: 0, componentFlagsMask: 0)
        do {
            let u = try await AVAudioUnit.instantiate(with: desc, options: [.loadInProcess])
            guard let inst = u as? AVAudioUnitMIDIInstrument else { status = .failed("not an instrument"); onChange?(); return }
            if let data = try? Data(contentsOf: Self.stateFile(r)),
               let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                inst.auAudioUnit.fullState = state
            }
            let e = AVAudioEngine()
            e.attach(inst)
            guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
            e.connect(inst, to: e.mainMixerNode, format: fmt)
            try e.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 512)
            inst.auAudioUnit.isRenderingOffline = true          // lets disk-streaming samplers wait for their samples
            unit = inst
            engine = e
            updateTag()
            await waitForSound(r)
        } catch {
            status = .failed(error.localizedDescription)
        }
        onChange?()
    }

    /// What the plugin looks like to us (self-test report).
    func diagnose() -> String {
        guard let u = unit, let e = engine else { return "no unit" }
        let au = u.auAudioUnit
        var r = "midiBlock \(au.scheduleMIDIEventBlock != nil) offline \(au.isRenderingOffline) outBusses \(au.outputBusses.count) "
        r += "fmt \(au.outputBusses.count > 0 ? au.outputBusses[0].format.description : "-")\n"
        r += "state keys: \((au.fullState ?? [:]).keys.sorted().joined(separator: ","))\n"
        r += "factory presets: \((au.factoryPresets ?? []).map(\.name).prefix(10))\n"
        for ch: UInt8 in [9, 0] {
            channel = ch
            let peak = render([(0.3, 36, 120), (0.6, 38, 120), (0.9, 42, 120)], frames: Int(3 * rate), engine: e, unit: u, into: nil)
            r += "ch\(ch + 1) peak \(peak)\n"
        }
        channel = 9
        return r
    }

    /// Ready once a test hit sounds (up to 30 s: kits load their samples after opening); else silent.
    private func waitForSound(_ r: PluginRef) async {
        status = .loading
        onChange?()
        for _ in 0..<60 {
            guard ref == r else { return }
            if probe() { status = .ready; onChange?(); return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        status = .silent
    }

    /// One kick and snare through the plugin into a scratch buffer: does it sound yet?
    private func probe() -> Bool {
        guard let e = engine, let u = unit else { return false }
        let out = render([(0, 36, 110), (0.05, 38, 110)], frames: Int(0.5 * rate), engine: e, unit: u, into: nil)
        return out > 0.001
    }

    // MARK: rendering

    /// The key for each drum. Drum plugins follow the General MIDI drum map; the rim is the rimshot (40), not GM's
    /// side stick (37), because that's what an e-kit's rim zone is.
    static func note(for piece: DrumPiece) -> Int {
        switch piece {
        case .kick: 36
        case .snare: 38
        case .snareRim: 40
        case .hihatClosed: 42
        case .hihatPedal: 44
        case .hihatOpen: 46
        case .tom1: 48
        case .tom2: 45
        case .tom3: 43
        case .tom4: 41
        case .crash: 49
        case .crash2: 57
        case .splash: 55
        case .ride: 51
        case .rideBell: 53
        case .other: 38
        }
    }

    /// Hits (seconds, drum, velocity) → an audio file; nil when no plugin is ready.
    func render(_ hits: [(Double, DrumPiece, Int)], duration: Double, to url: URL) -> URL? {
        guard status == .ready, let e = engine, let u = unit else { return nil }
        let events = hits.filter { $0.0 >= 0 }.map { ($0.0, Self.note(for: $0.1), $0.2) }
        try? FileManager.default.removeItem(at: url)
        guard let file = try? AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate,
                                                                       AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24],
                                          commonFormat: .pcmFormatFloat32, interleaved: false) else { return nil }
        let frames = Int((max(duration, (events.map(\.0).max() ?? 0)) + 3) * rate)
        _ = render(events, frames: frames, engine: e, unit: u, into: file)
        file.close()
        return url
    }

    /// Renders `frames` with the notes sent sample-accurately; writes to `file` if given; returns the peak.
    private func render(_ notes: [(Double, Int, Int)], frames: Int, engine e: AVAudioEngine, unit u: AVAudioUnitMIDIInstrument,
                        into file: AVAudioFile?) -> Float {
        // note-on, and a note-off 100 ms later (some plugins want them)
        var msgs: [(frame: Int, bytes: [UInt8])] = []
        for (t, n, v) in notes {
            let f = Int(t * rate)
            msgs.append((f, [0x90 | channel, UInt8(n), UInt8(max(1, min(127, v)))]))
            msgs.append((f + Int(0.1 * rate), [0x80 | channel, UInt8(n), 0]))
        }
        msgs.sort { $0.frame < $1.frame }
        u.auAudioUnit.reset()
        guard (try? e.start()) != nil,
              let buf = AVAudioPCMBuffer(pcmFormat: e.manualRenderingFormat, frameCapacity: 512) else { return 0 }
        defer { e.stop() }
        let send = u.auAudioUnit.scheduleMIDIEventBlock
        var done = 0, i = 0
        var peak: Float = 0
        while done < frames {
            let n = min(512, frames - done)
            while i < msgs.count, msgs[i].frame < done + n {
                let m = msgs[i]
                let offset = AUEventSampleTime(max(0, m.frame - done))
                if let send {
                    m.bytes.withUnsafeBufferPointer { send(AUEventSampleTimeImmediate + offset, 0, 3, $0.baseAddress!) }
                } else {
                    u.sendMIDIEvent(m.bytes[0], data1: m.bytes[1], data2: m.bytes[2])
                }
                i += 1
            }
            guard (try? e.renderOffline(AVAudioFrameCount(n), to: buf)) == .success else { break }
            if let ch = buf.floatChannelData {
                for c in 0..<Int(buf.format.channelCount) {
                    var p: Float = 0
                    vDSP_maxmgv(ch[c], 1, &p, vDSP_Length(buf.frameLength))
                    peak = max(peak, p)
                }
            }
            if let file { try? file.write(from: buf) }
            done += n
        }
        return peak
    }

    // MARK: state and window

    private func updateTag() {
        guard let r = ref else { tag = "gm"; return }
        var h: UInt64 = 1469598103934665603
        let state = unit.flatMap { $0.auAudioUnit.fullState }.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) } ?? Data()
        for b in Data(r.id.utf8) + state { h = (h ^ UInt64(b)) &* 1099511628211 }
        tag = "au-" + String(h, radix: 36)
    }

    /// Keep the plugin's settings (its kit and mix), for next launch.
    func saveState() {
        guard let r = ref, let state = unit?.auAudioUnit.fullState,
              let data = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else { return }
        try? FileManager.default.createDirectory(at: Self.stateFile(r).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.stateFile(r))
    }

    /// The plugin's own window, to choose its kit and mix. Closing it keeps the settings (and re-renders).
    func openWindow() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        guard let u = unit else { return }
        u.auAudioUnit.requestViewController { [weak self] vc in
            Task { @MainActor in
                guard let self else { return }
                let content: NSViewController
                if let vc { content = vc } else {
                    let v = AUGenericView(audioUnit: u.audioUnit)
                    let c = NSViewController()
                    c.view = v
                    content = c
                }
                let w = NSWindow(contentViewController: content)
                w.title = self.ref?.name ?? "Drum sound"
                w.isReleasedWhenClosed = false
                NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.saveState()
                        self.updateTag()
                        self.window = nil
                        if let r = self.ref { await self.waitForSound(r) }      // a kit may have been chosen just now
                        self.onChange?()
                    }
                }
                self.window = w
                w.makeKeyAndOrderFront(nil)
            }
        }
    }
}
