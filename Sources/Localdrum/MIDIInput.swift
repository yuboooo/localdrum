import Foundation
import SwiftMIDIIO

/// One incoming MIDI message we care about, stamped with the driver's host time (s).
struct MIDIHit: Sendable {
    enum Kind: Sendable { case note(Int, velocity: Int), control(Int, value: Int) }
    var host: Double
    var kind: Kind
    var source: String?
}

/// Listens to every MIDI source in the system (an e-kit, an interface, a DAW's virtual port) and keeps listening
/// across unplug / replug — SwiftMIDI's managed connection does the reconnecting.
final class MIDIInput: @unchecked Sendable {
    private let manager = MIDIManager(clientName: "localdrum", model: "localdrum", manufacturer: "localdrum")
    private let tag = "all-sources"

    /// `onMessage` is called on a MIDI thread — keep it short; `playNote` gets the raw note first for sound.
    func start(playNote: @escaping @Sendable (UInt8, UInt8) -> Void, onMessage: @escaping @Sendable (MIDIHit) -> Void) {
        do {
            try manager.start()
            try manager.addInputConnection(
                to: .allOutputs, tag: tag, filter: .owned(),
                receiver: .events { events, timeStamp, source in
                    let host = timeStamp > 0 ? HostClock.seconds(timeStamp) : HostClock.now()
                    let name = source?.displayName
                    for e in events {
                        switch e {
                        case let .noteOn(p):
                            let v = Int(p.velocity.midi1Value)
                            guard v > 0 else { continue }                         // note-on with 0 = note-off
                            playNote(UInt8(p.note.number), UInt8(v))
                            onMessage(MIDIHit(host: host, kind: .note(Int(p.note.number), velocity: v), source: name))
                        case let .cc(p):
                            onMessage(MIDIHit(host: host, kind: .control(Int(p.controller.number), value: Int(p.value.midi1Value)), source: name))
                        default:
                            break
                        }
                    }
                }
            )
        } catch {
            NSLog("localdrum: MIDI setup failed: \(error)")
        }
    }

    /// Names of the sources currently present, updated live.
    func sourceNames() -> AsyncStream<[String]> {
        let stream = manager.endpointsStream()
        return AsyncStream { cont in
            let task = Task {
                for await e in stream {
                    cont.yield(e.outputs.map(\.displayName).filter { !$0.isEmpty && $0 != "localdrum" })
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

enum HostClock {
    nonisolated(unsafe) private static var timebase: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb
    }()
    static func seconds(_ ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }
    static func now() -> Double { seconds(mach_absolute_time()) }
    /// seconds → host ticks (absolute times or durations)
    static func ticks(_ s: Double) -> UInt64 {
        UInt64(max(0, s) * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }
}
