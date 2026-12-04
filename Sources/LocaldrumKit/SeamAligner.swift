import Accelerate
import Foundation

/// Lines up a newly recorded stretch of a song with audio already recorded where they overlap, to the sample.
///
/// The music app reports its position only to within tens of milliseconds; after a jump (seek) that error would
/// show as a click or a stutter at the seam. Where the new stretch overlaps what is already there, its true place
/// is where the two waveforms agree best: normalised cross-correlation, first on a 4× decimated signal over the
/// whole search range, then at full rate around the best match. Cost: a few milliseconds per seam (vDSP dot
/// products), and only at seams.
public enum SeamAligner {
    public struct Match: Sendable, Equatable {
        /// samples to add to the guessed start (positive: the new stretch belongs later)
        public var lag: Int
        /// normalised correlation, −1…1; below ~0.5 the match is not trustworthy
        public var score: Double
    }

    /// - Parameters:
    ///   - existing: mono audio already recorded, starting `maxLag` samples before the guessed start of `new`
    ///     (length ≥ new.count + 2·maxLag)
    ///   - new: mono audio of the new stretch
    public static func align(existing: [Float], new: [Float], maxLag: Int) -> Match? {
        guard new.count > 1000, existing.count >= new.count + 2 * maxLag else { return nil }
        // coarse: 4× decimated
        let f = 4
        let e4 = decimate(existing, f), n4 = decimate(new, f)
        let coarse = best(e4, n4, lags: 0...(2 * maxLag / f))
        // fine: full rate around the coarse match
        let c = coarse.lag * f
        let lo = max(0, c - 2 * f), hi = min(2 * maxLag, c + 2 * f)
        let fine = best(existing, new, lags: lo...hi)
        return Match(lag: fine.lag - maxLag, score: fine.score)
    }

    static func decimate(_ x: [Float], _ f: Int) -> [Float] {
        stride(from: 0, to: x.count - f + 1, by: f).map { i in (0..<f).reduce(Float(0)) { $0 + x[i + $1] } / Float(f) }
    }

    /// The offset into `a` where `b` matches best (normalised correlation).
    static func best(_ a: [Float], _ b: [Float], lags: ClosedRange<Int>) -> (lag: Int, score: Double) {
        let n = vDSP_Length(b.count)
        var bb: Float = 0
        vDSP_svesq(b, 1, &bb, n)
        var bestLag = lags.lowerBound, bestScore = -Double.infinity
        a.withUnsafeBufferPointer { ap in
            for lag in lags where lag + b.count <= a.count {
                let p = ap.baseAddress! + lag
                var dot: Float = 0, aa: Float = 0
                vDSP_dotpr(p, 1, b, 1, &dot, n)
                vDSP_svesq(p, 1, &aa, n)
                let s = Double(dot) / (Double(aa * bb).squareRoot() + 1e-12)
                if s > bestScore { bestScore = s; bestLag = lag }
            }
        }
        return (bestLag, bestScore)
    }
}
