// Renders a test "song" (drums + bass + piano, General MIDI sounds that ship with macOS) to a WAV file, plus the
// true drum hits as JSON — to measure the chart maker:
//   swift scripts/render-test-song.swift <out.wav> <truth.json> [bpm=120] [bars=16] [drums]
// Groove: kick 1 & 3 (+ "and" of 3 every other bar), snare 2 & 4, closed hi-hat eighths, open hi-hat on the "and"
// of 4 every 4th bar, crash on bar 1 of every 8, a tom fill (16ths, high → floor) at the end of every 4th bar.
import AVFoundation
import AudioToolbox

let a = CommandLine.arguments
let wavURL = URL(fileURLWithPath: a[1]), truthURL = URL(fileURLWithPath: a[2])
let bpm = a.count > 3 ? Double(a[3])! : 120
let bars = a.count > 4 ? Int(a[4])! : 16
let sr = 44100.0
let beat = 60 / bpm
let lead = 1.0                                     // silence before bar 1
let drumsOnly = a.count > 5 && a[5] == "drums"   // 5th argument "drums": no bass / piano

struct Ev { var t: Double; var ch: UInt8; var note: UInt8; var vel: UInt8; var piece: String? }
var evs: [Ev] = []
func drum(_ t: Double, _ n: UInt8, _ v: UInt8, _ p: String) { evs.append(Ev(t: lead + t, ch: 9, note: n, vel: v, piece: p)) }
for b in 0..<bars {
    let t0 = Double(b * 4) * beat
    let fillBar = b % 4 == 3
    for e in 0..<8 {
        let t = t0 + Double(e) * beat / 2
        if fillBar && e >= 4 { continue }
        if e == 7 && b % 4 == 2 { drum(t, 46, 85, "hihatOpen") } else { drum(t, 42, e % 2 == 0 ? 80 : 60, "hihatClosed") }
    }
    drum(t0, 36, 110, "kick"); drum(t0 + 2 * beat, 36, 105, "kick")
    if b % 2 == 1 { drum(t0 + 2.5 * beat, 36, 95, "kick") }
    drum(t0 + beat, 38, 112, "snare"); drum(t0 + 3 * beat, 38, 115, "snare")
    if b % 8 == 0 { drum(t0, 49, 115, "crash") }
    if fillBar {
        let toms: [(UInt8, String)] = [(50, "tom1"), (50, "tom1"), (47, "tom2"), (47, "tom2"), (43, "tom3"), (43, "tom3"), (41, "tom3"), (41, "tom3")]
        for (i, (n, p)) in toms.enumerated() { drum(t0 + 2 * beat + Double(i) * beat / 4, n, 100, p) }
    }
    // bass: root eighths; piano: a chord per bar
    let roots: [UInt8] = [40, 45, 43, 38]
    let root = roots[b % 4]
    if !drumsOnly {
        for e in 0..<8 { evs.append(Ev(t: lead + t0 + Double(e) * beat / 2, ch: 0, note: root, vel: 90, piece: nil)) }
        for n in [root + 24, root + 28, root + 31] { evs.append(Ev(t: lead + t0, ch: 1, note: n, vel: 70, piece: nil)) }
    }
}
evs.sort { $0.t < $1.t }

let engine = AVAudioEngine()
let dls = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
let drums = AVAudioUnitSampler(), bass = AVAudioUnitSampler(), keys = AVAudioUnitSampler()
for s in [drums, bass, keys] { engine.attach(s); engine.connect(s, to: engine.mainMixerNode, format: nil) }
try drums.loadSoundBankInstrument(at: dls, program: 0, bankMSB: UInt8(kAUSampler_DefaultPercussionBankMSB), bankLSB: 0)
try bass.loadSoundBankInstrument(at: dls, program: 33, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0)
try keys.loadSoundBankInstrument(at: dls, program: 0, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0)
let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 64)
try engine.start()
let file = try AVAudioFile(forWriting: wavURL, settings: fmt.settings)
let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 64)!
let total = AVAudioFramePosition((lead + Double(bars * 4) * beat + 2) * sr)
var i = 0
var offAt: [(AVAudioFramePosition, AVAudioUnitSampler, UInt8, UInt8)] = []
while engine.manualRenderingSampleTime < total {
    let now = engine.manualRenderingSampleTime
    while i < evs.count, AVAudioFramePosition(evs[i].t * sr) <= now {
        let e = evs[i]
        let s = e.ch == 9 ? drums : (e.ch == 0 ? bass : keys)
        s.startNote(e.note, withVelocity: e.vel, onChannel: e.ch)
        offAt.append((now + AVAudioFramePosition((e.ch == 1 ? 4 * beat : beat / 2) * sr), s, e.note, e.ch))
        i += 1
    }
    offAt.removeAll { if $0.0 <= now { $0.1.stopNote($0.2, onChannel: $0.3); return true }; return false }
    _ = try engine.renderOffline(64, to: buf)
    try file.write(from: buf)
}
file.close()
let truth = evs.compactMap { e in e.piece.map { ["t": (e.t * 10000).rounded() / 10000, "piece": $0] as [String: Any] } }
try JSONSerialization.data(withJSONObject: ["bpm": bpm, "first_downbeat": lead, "notes": truth], options: .prettyPrinted).write(to: truthURL)
print("rendered \(bars) bars at \(bpm) BPM → \(wavURL.path) (\(truth.count) drum hits)")
