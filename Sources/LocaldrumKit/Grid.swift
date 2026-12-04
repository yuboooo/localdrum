import Foundation

/// A beat grid (beat times, possibly with drifting tempo) subdivided into `subdivision` slots per beat.
/// Times before the first and after the last beat are extrapolated with the edge beat period.
public struct Grid: Sendable, Equatable {
    public var beats: [Double]
    public var subdivision: Int

    public init?(beats: [Double], subdivision: Int) {
        guard beats.count >= 2 else { return nil }
        self.beats = beats.sorted()
        self.subdivision = max(1, subdivision)
    }

    public struct Slot: Sendable, Equatable {
        /// beat number (negative before the first beat)
        public var beat: Int
        /// 0 ..< subdivision
        public var sub: Int
        public var time: Double
        /// length of the beat this slot is in
        public var beatPeriod: Double
    }

    /// The beat interval `t` falls in: index i with beats[i] <= t < beats[i+1], extrapolated at the ends.
    private func interval(_ t: Double) -> (beat: Int, start: Double, period: Double) {
        let n = beats.count
        if t < beats[0] {
            let p = beats[1] - beats[0]
            let k = Int(floor((t - beats[0]) / p))
            return (k, beats[0] + Double(k) * p, p)
        }
        if t >= beats[n - 1] {
            let p = beats[n - 1] - beats[n - 2]
            let k = Int(floor((t - beats[n - 1]) / p))
            return (n - 1 + k, beats[n - 1] + Double(k) * p, p)
        }
        var lo = 0, hi = n - 1                     // beats[lo] <= t < beats[hi]
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if beats[mid] <= t { lo = mid } else { hi = mid }
        }
        return (lo, beats[lo], beats[lo + 1] - beats[lo])
    }

    /// The grid slot closest to `t`.
    public func nearest(_ t: Double) -> Slot {
        let (b, start, p) = interval(t)
        let step = p / Double(subdivision)
        var k = Int(((t - start) / step).rounded())
        var beat = b
        var base = start
        var period = p
        if k >= subdivision {                       // closer to the next beat
            k = 0
            beat += 1
            base = start + p
            period = interval(base + 1e-9).period
        }
        return Slot(beat: beat, sub: k, time: base + Double(k) * step, beatPeriod: period)
    }

    /// Continuous position in beats (beat index + fraction) of time `t`.
    public func position(at t: Double) -> Double {
        let (b, start, p) = interval(t)
        return Double(b) + (t - start) / p
    }

    /// Time of a continuous beat position (inverse of `position(at:)`).
    public func time(atPosition pos: Double) -> Double {
        let k = Int(floor(pos))
        let a = time(ofBeat: k), b = time(ofBeat: k + 1)
        return a + (pos - Double(k)) * (b - a)
    }

    /// Time of a given beat number (extrapolated outside the recorded beats).
    public func time(ofBeat k: Int) -> Double {
        let n = beats.count
        if k < 0 { return beats[0] + Double(k) * (beats[1] - beats[0]) }
        if k >= n { return beats[n - 1] + Double(k - n + 1) * (beats[n - 1] - beats[n - 2]) }
        return beats[k]
    }
}

extension Array {
    /// First index whose element does not satisfy `belongs` (the array must be partitioned by it).
    func partitionPoint(_ belongs: (Element) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let m = (lo + hi) / 2
            if belongs(self[m]) { lo = m + 1 } else { hi = m }
        }
        return lo
    }
}
