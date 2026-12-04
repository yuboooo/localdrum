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

    /// Where each hit was meant to be: the same drum's chart note within 120 ms, else the nearest grid slot.
    static func targets(_ hits: [SongHit], grid: Grid, chart: Chart?) -> [Double] {
        let chartNotes = (chart?.notes ?? []).map { (grid.time(atPosition: $0.pos), $0.piece.lane) }.sorted { $0.0 < $1.0 }
        let times = chartNotes.map(\.0)
        return hits.map { h in
            var i = times.partitionPoint { $0 < h.t - 0.12 }
            var best: Double?
            while i < times.count, times[i] <= h.t + 0.12 {
                if chartNotes[i].1 == h.piece.lane, best.map({ abs(times[i] - h.t) < abs($0 - h.t) }) ?? true { best = times[i] }
                i += 1
            }
            return best ?? grid.time(atPosition: Quantizer.quantize(grid.position(at: h.t)))
        }
    }

    /// The slow drift of a take against the song (s, per hit): the median deviation of the hits around each one
    /// (± `window` seconds). Rushing or dragging through a section is removed; the feel inside a bar is not.
    public static func drift(_ hits: [SongHit], grid: Grid, chart: Chart?, window: Double = 3) -> [Double] {
        let tg = targets(hits, grid: grid, chart: chart)
        let dev = zip(hits, tg).map { $0.t - $1 }
        let ts = hits.map(\.t)
        return hits.indices.map { i in
            let lo = ts.partitionPoint { $0 < ts[i] - window }, hi = ts.partitionPoint { $0 <= ts[i] + window }
            let near = dev[lo..<hi].filter { abs($0) < 0.15 }.sorted()
            return near.count >= 4 ? near[near.count / 2] : 0
        }
    }

    /// Chart notes for a take, corrected as described above.
    public static func notes(_ take: Take, song: Song, chart: Chart?) -> (notes: [ChartNote], report: Report)? {
        guard let grid = song.grid else { return nil }
        let (hits, dropped) = clean(songHits(take))
        let shift = lean(hits, grid: grid)
        let local = drift(hits, grid: grid, chart: chart)
        var report = Report(shiftMs: shift * 1000, toChart: 0, toGrid: 0, dropped: dropped)
        let chartNotes = (chart?.notes ?? []).map { ($0, grid.time(atPosition: $0.pos)) }.sorted { $0.1 < $1.1 }
        var best: [String: ChartNote] = [:]
        for (k, h) in hits.enumerated() {
            let t = h.t - (local[k] != 0 ? local[k] : shift)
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

    /// The take's hits in song time for "my version": the slow drift against the song removed (aligned), and each
    /// hit pulled toward where it was meant by `amount` (0 = aligned, your feel kept; 1 = exactly on the chart / grid).
    public static func tightened(_ take: Take, song: Song, chart: Chart?, amount: Double) -> [SongHit] {
        guard let grid = song.grid else { return songHits(take) }
        let (hits, _) = clean(songHits(take))
        let local = drift(hits, grid: grid, chart: chart)
        let aligned = zip(hits, local).map { h, d -> SongHit in var m = h; m.t = h.t - d; return m }
        guard amount > 0 else { return aligned }
        let tg = targets(aligned, grid: grid, chart: chart)
        return zip(aligned, tg).map { h, target -> SongHit in
            var m = h
            if abs(target - h.t) < 0.12 { m.t = h.t + (target - h.t) * amount }
            return m
        }
    }
}
