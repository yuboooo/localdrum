// A virtual drum kit for testing: a CoreMIDI source named "Test Kit" that plays a steady rock groove
// (kick 1 & 3, snare 2 & 4, hi-hat eighths) at the given tempo for the given time.
//   swift scripts/fake-kit.swift [bpm=120] [seconds=10] [jitter-ms=0]
import CoreMIDI
import Foundation

let args = CommandLine.arguments
let bpm = args.count > 1 ? Double(args[1])! : 120
let seconds = args.count > 2 ? Double(args[2])! : 10
let jitter = args.count > 3 ? Double(args[3])! : 0
var client = MIDIClientRef(), src = MIDIEndpointRef()
MIDIClientCreateWithBlock("fake-kit" as CFString, &client, nil)
MIDISourceCreateWithProtocol(client, "Test Kit" as CFString, ._1_0, &src)
Thread.sleep(forTimeInterval: 2)                     // let listeners connect

var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
func ticks(_ s: Double) -> UInt64 { UInt64(s * 1e9 * Double(tb.denom) / Double(tb.numer)) }
func send(_ note: UInt8, _ vel: UInt8, at host: UInt64) {
    var list = MIDIEventList()
    let pkt = MIDIEventListInit(&list, ._1_0)
    let word: UInt32 = 0x2000_0000 | 0x0099_0000 | UInt32(note) << 8 | UInt32(vel)
    var w = word
    MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, pkt, host, 1, &w)
    MIDIReceivedEventList(src, &list)
}
let start = mach_absolute_time() + ticks(0.5)
let eighth = 30 / bpm
var n = 0
while Double(n) * eighth < seconds {
    let j = jitter > 0 ? Double.random(in: -jitter...jitter) / 1000 : 0
    let at = start + ticks(Double(n) * eighth + max(0, j + 0.01)) - ticks(0.01)
    while mach_absolute_time() < at { usleep(200) }
    let beatPos = n % 8
    send(42, 70, at: at)
    if beatPos == 0 || beatPos == 4 { send(36, 100, at: at) }
    if beatPos == 2 || beatPos == 6 { send(38, 105, at: at) }
    n += 1
}
print("sent \(n) eighths at \(bpm) BPM")
