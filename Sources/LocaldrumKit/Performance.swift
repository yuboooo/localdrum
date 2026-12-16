import Foundation

/// How a chart sounds: every stroke a drummer plays for it — the written notes, the grace strokes of flams and drags
/// just before them, and the strokes of rolls. For playback only; matching takes against a chart uses the written
/// notes (a roll is one note there).
public enum Performance {
    /// grace strokes: this far before the main stroke, each (seconds), and this soft relative to it
    static let graceGap = 0.028, graceLevel = 0.55
    /// buzz rolls: one stroke every …, softer than the written note
    static let buzzGap = 0.035, buzzLevel = 0.6

    public static func strokes(_ notes: [ChartNote], grid: Grid) -> [(Double, DrumPiece, Int)] {
        var out: [(Double, DrumPiece, Int)] = []
        for n in notes {
            let t = grid.time(atPosition: n.pos)
            if let g = n.grace, g > 0 {
                for k in (1...min(4, g)).reversed() {
                    out.append((t - Double(k) * graceGap, n.piece, max(1, Int(Double(n.velocity) * graceLevel))))
                }
            }
            if let tr = n.tremolo, let len = n.length, len > 0 {
                let end = grid.time(atPosition: n.pos + len)
                if tr == 0 {                                                     // buzz: a dense, soft press
                    var s = t
                    var first = true
                    while s < end - buzzGap * 0.5 {
                        out.append((s, n.piece, first ? n.velocity : max(1, Int(Double(n.velocity) * buzzLevel))))
                        first = false
                        s += buzzGap
                    }
                } else {                                                         // measured: 1 slash = eighths, 2 = 16ths, 3 = 32nds
                    let step = 1 / pow(2, Double(min(4, tr)))
                    var p = n.pos
                    while p < n.pos + len - 1e-6 {
                        out.append((grid.time(atPosition: p), n.piece, n.velocity))
                        p += step
                    }
                }
                continue
            }
            out.append((t, n.piece, n.velocity))
        }
        return out.sorted { $0.0 < $1.0 }
    }
}
