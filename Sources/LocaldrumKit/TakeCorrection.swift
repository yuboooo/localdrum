import Foundation

/// From what a player played along with a song to what they meant: the corrections applied before a take becomes
/// chart notes (or a tightened version of the take).
///
/// 1. Drop double triggers (the same drum twice within 30 ms) and stray brushes (velocity under 12).
/// 2. Remove the take's overall lean: the median distance to the beat grid of the confident hits (you, your
///    headphones and the room together) — so a player who is consistently 20 ms behind isn't charted as playing
///    off the grid.
/// 3. Snap to the chart: a hit within 60 ms of a chart note on the same drum *is* that note.
/// 4. Everything else to the nearest sixteenth or triplet (straight unless clearly a triplet).
/// 5. Two hands and two feet: per slot at most two hand notes and two foot notes, the loudest kept.
public enum TakeCorrection {
    public struct Report: Sendable, Hashable {
        /// how much the whole take was moved (ms, + = moved earlier because it was late)
        public var shiftMs: Double
        /// hits matched to a chart note / snapped to the grid / dropped
        public var toChart: Int
        public var toGrid: Int
        public var dropped: Int
        public var summary: String {
            var parts: [String] = []
            if abs(shiftMs) >= 2 { parts.append("moved \(Int(abs(shiftMs).rounded())) ms \(shiftMs > 0 ? "earlier" : "later")") }
            if toChart > 0 { parts.append("\(toChart) matched to the chart") }
            if toGrid > 0 { parts.append("\(toGrid) snapped to the beat") }
            if dropped > 0 { parts.append("\(dropped) double hits dropped") }
            return parts.isEmpty ? "played as charted" : parts.joined(separator: " · ")
        }
    }

    /// A hit in song time.
    public struct SongHit: Sendable {
        public var t: Double
        public var piece: DrumPiece
        public var velocity: Int
    }

    public static func songHits(_ take: Take) -> [SongHit] {
        guard let ref = take.song else { return [] }
        return take.hits.compactMap { h in ref.songTime(h.t).map { SongHit(t: $0, piece: h.piece, velocity: h.velocity) } }
    }

    /// 1. double triggers and brushes
    static func clean(_ hits: [SongHit]) -> (kept: [SongHit], dropped: Int) {
        var kept: [SongHit] = []
        var dropped = 0
        for h in hits.sorted(by: { $0.t < $1.t }) {
            if h.velocity < 12 { dropped += 1; continue }
            if let i = kept.lastIndex(where: { $0.piece.lane == h.piece.lane }), h.t - kept[i].t < 0.03 {
                if h.velocity > kept[i].velocity { kept[i].velocity = h.velocity }
                dropped += 1
                continue
            }
            kept.append(h)
        }
        return (kept, dropped)
    }

    /// 2. the take's lean (s): median signed distance to the nearest grid slot, over loud-enough hits
    static func lean(_ hits: [SongHit], grid: Grid) -> Double {
        let d = hits.filter { $0.velocity >= 40 }.map { h -> Double in
            let p = grid.position(at: h.t)
            return h.t - grid.time(atPosition: Quantizer.quantize(p))
        }.sorted()
        guard d.count >= 8 else { return 0 }
        let m = d[d.count / 2]
        return abs(m) < 0.08 ? m : 0                      // larger would mean the grid, not the player
    }

    /// Chart notes for a take, corrected as described above.
    public static func notes(_ take: Take, song: Song, chart: Chart?) -> (notes: [ChartNote], report: Report)? {
        guard let grid = song.grid else { return nil }
        let (hits, dropped) = clean(songHits(take))
        let shift = lean(hits, grid: grid)
        var report = Report(shiftMs: shift * 1000, toChart: 0, toGrid: 0, dropped: dropped)
        let chartNotes = (chart?.notes ?? []).map { ($0, grid.time(atPosition: $0.pos)) }.sorted { $0.1 < $1.1 }
        var best: [String: ChartNote] = [:]
        for h in hits {
            let t = h.t - shift
            var note: ChartNote
            // 3. a chart note on the same drum close by
            let near = chartNotes.lazy.filter { abs($0.1 - t) <= 0.06 && $0.0.piece.lane == h.piece.lane }
                .min { abs($0.1 - t) < abs($1.1 - t) }
            if let (c, _) = near {
                note = ChartNote(pos: c.pos, piece: h.piece, velocity: h.velocity)
                report.toChart += 1
            } else {
                note = ChartNote(pos: Quantizer.quantize(grid.position(at: t)), piece: h.piece, velocity: h.velocity)
                report.toGrid += 1
            }
            if let old = best[note.key], old.velocity >= note.velocity { continue }
            best[note.key] = note
        }
        // 5. limbs
        var bySlot: [Int: [ChartNote]] = [:]
        for n in best.values { bySlot[Int((n.pos * 12).rounded()), default: []].append(n) }
        var out: [ChartNote] = []
        for (_, ns) in bySlot {
            let feet = ns.filter { $0.piece == .kick || $0.piece == .hihatPedal }.sorted { $0.velocity > $1.velocity }
            let hands = ns.filter { !($0.piece == .kick || $0.piece == .hihatPedal) }.sorted { $0.velocity > $1.velocity }
            out += Array(feet.prefix(2)) + Array(hands.prefix(2))
        }
        return (out.sorted { ($0.pos, $0.piece.rawValue) < ($1.pos, $1.piece.rawValue) }, report)
    }

    /// The take's hits in song time for a tightened "my version": the overall lean removed, and each hit pulled
    /// toward where it was meant by `amount` (0 = your feel kept, 1 = exactly on the chart / grid).
    public static func tightened(_ take: Take, song: Song, chart: Chart?, amount: Double) -> [SongHit] {
        guard let grid = song.grid else { return songHits(take) }
        let (hits, _) = clean(songHits(take))
        guard let (notes, _) = notes(take, song: song, chart: chart) else { return hits }
        let shift = lean(hits, grid: grid)
        let targets = notes.map { (grid.time(atPosition: $0.pos), $0.piece.lane) }.sorted { $0.0 < $1.0 }
        return hits.map { h in
            let t = h.t - shift
            let target = targets.lazy.filter { $0.1 == h.piece.lane && abs($0.0 - t) < 0.12 }.min { abs($0.0 - t) < abs($1.0 - t) }?.0 ?? t
            var m = h
            m.t = t + (target - t) * amount            // the lean goes entirely; the feel is kept by (1 − amount)
            return m
        }
    }
}
