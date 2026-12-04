import Foundation

/// Velocities as a drum plugin should hear them. E-kit pads usually report far softer hits than a real drummer
/// plays (and than charts made from records, which are near full strength), so a take rendered as played sounds
/// thin next to the song's chart. Per drum, the player's strong hits (90th percentile) are raised to full strength
/// (118); every hit is scaled by the same factor, so accents and ghost notes keep their relation. Never softens.
public enum Dynamics {
    public static let full = 118.0

    public static func leveled(_ hits: [(Double, DrumPiece, Int)]) -> [(Double, DrumPiece, Int)] {
        var gain: [DrumPiece: Double] = [:]
        for (piece, vs) in Dictionary(grouping: hits.map { ($0.1, $0.2) }, by: { $0.0 }) {
            let sorted = vs.map(\.1).sorted()
            guard sorted.count >= 4 else { continue }                    // too few to judge this drum
            let strong = Double(sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))])
            gain[piece] = max(1, min(2.2, full / max(1, strong)))
        }
        return hits.map { h in (h.0, h.1, min(127, max(1, Int((Double(h.2) * (gain[h.1] ?? 1)).rounded())))) }
    }
}
