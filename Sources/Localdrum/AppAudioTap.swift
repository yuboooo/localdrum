import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Listens to the sound one app is playing (Core Audio process tap, macOS 14.2+), so the chart maker can work on
/// the song the player is hearing. The app's audio is not changed or muted, and nothing is written to disk here:
/// blocks of stereo samples (interleaved), stamped with the host clock, are handed to the caller.
/// First use asks for "System Audio Recording" permission.
final class AppAudioTap: @unchecked Sendable {
    struct Block: Sendable {
        /// host time (s) of the first frame
        var host: Double
        /// interleaved stereo: L R L R …
        var samples: [Float]
        var frames: Int { samples.count / 2 }
    }

    enum TapError: Error, CustomStringConvertible {
        case appNotPlaying, core(String, OSStatus)
        var description: String {
            switch self {
            case .appNotPlaying: "The music app isn't producing sound yet."
            case let .core(what, s): "\(what) failed (\(s))"
            }
        }
    }

    private(set) var sampleRate: Double = 48_000
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "localdrum.tap", qos: .userInitiated)
    private let pending = Mutex<[Block]>([])
    /// first / last block host time and samples received, to check the sample rate against the clock
    private let measured = Mutex<(first: Double, last: Double, samples: Int)>((0, 0, 0))

    /// Sample rate as measured against the host clock (after a few seconds), or the device's nominal rate.
    var effectiveRate: Double {
        let m = measured.withLock { $0 }
        guard m.last - m.first > 3 else { return sampleRate }
        let r = Double(m.samples) / (m.last - m.first)
        // snap to the common rate it is closest to
        return [44_100.0, 48_000, 88_200, 96_000, 32_000, 22_050].min { abs($0 - r) < abs($1 - r) } ?? sampleRate
    }
    /// diagnostics: IO callbacks so far, and the last input buffer layout seen
    let callbacks = Atomic<Int>(0)
    let lastLayout = Mutex<String>("")
    var isRunning: Bool { procID != nil }
    private(set) var formatNote = ""
    private(set) var startNote = ""

    /// Start listening to every audio process whose bundle id starts with `bundlePrefix`.
    func start(bundlePrefix: String) throws {
        stop()
        let processes = Self.audioProcesses(bundlePrefix: bundlePrefix)
        guard !processes.isEmpty else { throw TapError.appNotPlaying }
        let desc = CATapDescription(stereoMixdownOfProcesses: processes)
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        var s = AudioHardwareCreateProcessTap(desc, &tap)
        guard s == noErr else { throw TapError.core("Creating the audio tap", s) }
        tapID = tap

        var fmt = AudioStreamBasicDescription()
        formatNote = ""
        defer { formatNote = "rate \(fmt.mSampleRate) ch \(fmt.mChannelsPerFrame) flags \(fmt.mFormatFlags) bytes/frame \(fmt.mBytesPerFrame)" }
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &fmt) == noErr, fmt.mSampleRate > 0 { sampleRate = fmt.mSampleRate }

        let outputUID = Self.defaultOutputUID() ?? ""
        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "localdrum listening",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var aggID = AudioObjectID(kAudioObjectUnknown)
        s = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID)
        guard s == noErr else { stop(); throw TapError.core("Creating the listening device", s) }
        aggregateID = aggID

        // the tap's format can say 48 kHz while the device it runs in plays at another rate (e.g. 44.1 kHz on
        // Bluetooth headphones): the device's own rate is what the samples are at
        var devRate: Float64 = 0
        var rateSize = UInt32(MemoryLayout<Float64>.size)
        var rateAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(aggID, &rateAddr, 0, nil, &rateSize, &devRate) == noErr, devRate > 0 { sampleRate = devRate }
        measured.withLock { $0 = (0, 0, 0) }
        let interleaved = fmt.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        var proc: AudioDeviceIOProcID?
        s = AudioDeviceCreateIOProcIDWithBlock(&proc, aggID, queue) { [weak self] _, input, inputTime, _, _ in
            guard let self else { return }
            self.callbacks.add(1, ordering: .relaxed)
            let host = inputTime.pointee.mFlags.contains(.hostTimeValid)
                ? HostClock.seconds(inputTime.pointee.mHostTime) : HostClock.now()
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            if self.callbacks.load(ordering: .relaxed) % 50 == 1 {
                let desc = abl.map { "\($0.mNumberChannels)ch \($0.mDataByteSize)B \($0.mData == nil ? "nil" : "data")" }.joined(separator: ", ")
                self.lastLayout.withLock { $0 = "\(abl.count) buffers: \(desc)" }
            }
            // keep stereo (interleaved L R) — the recording is kept for practice, so it should sound like the song
            var stereo: [Float] = []
            if interleaved, let b = abl.first, let d = b.mData {
                let ch = max(1, Int(b.mNumberChannels))
                let n = Int(b.mDataByteSize) / MemoryLayout<Float>.size / ch
                let p = d.assumingMemoryBound(to: Float.self)
                stereo.reserveCapacity(n * 2)
                for i in 0..<n {
                    stereo.append(p[i * ch])
                    stereo.append(p[i * ch + (ch > 1 ? 1 : 0)])
                }
            } else {
                let bufs = abl.compactMap { b -> UnsafeBufferPointer<Float>? in
                    b.mData.map { UnsafeBufferPointer(start: $0.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4) }
                }
                guard let n = bufs.map(\.count).min(), n > 0 else { return }
                stereo.reserveCapacity(n * 2)
                for i in 0..<n {
                    stereo.append(bufs[0][i])
                    stereo.append(bufs[bufs.count > 1 ? 1 : 0][i])
                }
            }
            guard !stereo.isEmpty else { return }
            self.measured.withLock { m in
                if m.first == 0 { m.first = host }
                m.last = host
                m.samples += stereo.count / 2
            }
            self.pending.withLock { $0.append(Block(host: host, samples: stereo)) }
        }
        guard s == noErr, let proc else { stop(); throw TapError.core("Listening", s) }
        procID = proc
        s = AudioDeviceStart(aggID, proc)
        guard s == noErr else { stop(); throw TapError.core("Starting to listen", s) }
        var running: UInt32 = 0
        var rsize = UInt32(MemoryLayout<UInt32>.size)
        var raddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                               mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let rs = AudioObjectGetPropertyData(aggID, &raddr, 0, nil, &rsize, &running)
        startNote = "tap \(tap) agg \(aggID) output \(outputUID) running \(running) (\(rs))"
    }

    func stop() {
        if let p = procID {
            AudioDeviceStop(aggregateID, p)
            AudioDeviceDestroyIOProcID(aggregateID, p)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        _ = drain()
    }

    /// Blocks received since the last call.
    func drain() -> [Block] {
        pending.withLock { p in
            defer { p.removeAll(keepingCapacity: true) }
            return p
        }
    }

    // MARK: Core Audio lookups

    static func audioProcesses(bundlePrefix: String) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { (bundleID(of: $0) ?? "").hasPrefix(bundlePrefix) }
    }

    static func bundleID(of obj: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func defaultOutputUID() -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return nil }
        addr.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &uid) == noErr, let u = uid else { return nil }
        return u.takeRetainedValue() as String
    }
}
