import Foundation

/// Finds the beat of a performance played without a metronome.
///
/// Classic dynamic-programming beat tracking (D. Ellis, "Beat Tracking by Dynamic Programming", 2007 — the method
/// behind librosa's `beat_track`), fed with the MIDI hits instead of an audio onset envelope:
/// 1. an onset envelope from the hits (velocity- and piece-weighted impulses, lightly smoothed),
/// 2. the global tempo from its autocorrelation with a log-normal prior around 120 BPM,
/// 3. beats by dynamic programming (reward onsets, penalise deviation from the tempo),
/// 4. a smoothed grid: a local linear fit over neighbouring beats, so slow tempo drift is followed but single hits
///    don't pull the grid onto themselves (otherwise every hit would look perfectly in time).
public enum BeatTracker {
    public struct Result: Sendable {
        public var bpm: Double
        /// smoothed beat times (s)
        public var beats: [Double]
    }

    static let fps = 200.0

    static func weight(_ p: DrumPiece) -> Double {
        switch p.lane {
        case .kick, .snare: 1.0
        case .hihat, .ride: 0.55
        default: 0.75
        }
    }

    public static func track(_ hits: [Hit], minBPM: Double = 40, maxBPM: Double = 240) -> Result? {
        let times = hits.map(\.t)
        guard hits.count >= 8, let first = times.min(), let last = times.max(), last - first >= 2 else { return nil }
        let origin = first - 1.0
        let n = Int(((last - origin) + 2.0) * fps)

        // 1. onset envelope
        var env = [Double](repeating: 0, count: n)
        for h in hits {
            let i = Int(((h.t - origin) * fps).rounded())
            if i >= 0 && i < n { env[i] += weight(h.piece) * (0.4 + 0.6 * Double(h.velocity) / 127) }
        }
        env = gaussianSmooth(env, sigma: 1.5)

        // 2. tempo by autocorrelation, weighted by a prior (std 1 octave around 120 BPM)
        let minLag = Int(60 * fps / maxBPM), maxLag = min(n - 1, Int(60 * fps / minBPM))
        guard maxLag > minLag + 2 else { return nil }
        var ac = [Double](repeating: 0, count: maxLag + 2)
        for lag in minLag...(maxLag + 1) where lag < n {
            var s = 0.0
            for i in 0..<(n - lag) where env[i] != 0 { s += env[i] * env[i + lag] }
            ac[lag] = s
        }
        var bestLag = minLag, bestScore = -Double.infinity
        for lag in minLag...maxLag {
            let bpm = 60 * fps / Double(lag)
            let prior = exp(-0.5 * pow(log2(bpm / 120), 2))
            let score = ac[lag] * prior
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        guard bestScore > 0 else { return nil }
        // parabolic refinement of the peak
        var period = Double(bestLag)
        if bestLag > minLag && bestLag < maxLag {
            let a = ac[bestLag - 1], b = ac[bestLag], c = ac[bestLag + 1]
            let d = a - 2 * b + c
            if d < 0 { period += 0.5 * (a - c) / d }
        }

        // 3. dynamic programming
        let tightness = 100.0
        // like librosa: onsets normalised by their spread, so rewards and tempo penalty are on a fixed scale
        var local = gaussianSmooth(env, sigma: max(1, period / 32))
        let lm = local.reduce(0, +) / Double(n)
        let lsd = (local.map { ($0 - lm) * ($0 - lm) }.reduce(0, +) / Double(n)).squareRoot()
        if lsd > 0 { local = local.map { $0 / lsd } }
        var cum = [Double](repeating: 0, count: n)
        var back = [Int](repeating: -1, count: n)
        let lo = Int((period / 2).rounded()), hi = Int((period * 2).rounded())
        for i in 0..<n {
            var best = -Double.infinity, arg = -1
            if i - lo >= 0 {
                for j in max(0, i - hi)...(i - lo) {
                    let d = Double(i - j)
                    let s = cum[j] - tightness * pow(log(d / period), 2)
                    if s > best { best = s; arg = j }
                }
            }
            if arg >= 0 && best > 0 {
                cum[i] = local[i] + best
                back[i] = arg
            } else {
                cum[i] = local[i]
            }
        }
        // last beat: the last strong local maximum of the cumulative score
        var maxima: [Int] = []
        for i in 1..<(n - 1) where cum[i] > cum[i - 1] && cum[i] >= cum[i + 1] { maxima.append(i) }
        guard !maxima.isEmpty else { return nil }
        let med = maxima.map { cum[$0] }.sorted()[maxima.count / 2]
        var i = maxima.last { cum[$0] >= 0.5 * med } ?? maxima.last!
        var frames: [Int] = []
        while i >= 0 {
            frames.append(i)
            i = back[i]
        }
        frames.reverse()
        var raw = frames.map { origin + Double($0) / fps }
        let beatLen = period / fps
        raw = raw.filter { $0 >= first - beatLen / 2 && $0 <= last + beatLen / 2 }
        guard raw.count >= 3 else { return nil }

        // 4. smooth: local linear fit (time vs beat index) over ±4 beats
        let smoothed = localLinearFit(raw, halfWidth: 4)
        let periods = zip(smoothed.dropFirst(), smoothed).map { $0 - $1 }
        let meanPeriod = periods.reduce(0, +) / Double(periods.count)
        return Result(bpm: 60 / meanPeriod, beats: smoothed)
    }

    static func gaussianSmooth(_ x: [Double], sigma: Double) -> [Double] {
        let r = Int(ceil(3 * sigma))
        let k = (-r...r).map { exp(-0.5 * pow(Double($0) / sigma, 2)) }
        let ks = k.reduce(0, +)
        var y = [Double](repeating: 0, count: x.count)
        for (i, v) in x.enumerated() where v != 0 {
            for (o, w) in k.enumerated() {
                let j = i + o - r
                if j >= 0 && j < x.count { y[j] += v * w / ks }
            }
        }
        return y
    }

    /// Replace each point by the value of a least-squares line through its neighbours (index → time).
    static func localLinearFit(_ y: [Double], halfWidth: Int) -> [Double] {
        y.indices.map { i in
            let lo = max(0, i - halfWidth), hi = min(y.count - 1, i + halfWidth)
            let xs = (lo...hi).map(Double.init), ys = Array(y[lo...hi])
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            var sxy = 0.0, sxx = 0.0
            for (a, b) in zip(xs, ys) { sxy += (a - mx) * (b - my); sxx += (a - mx) * (a - mx) }
            let slope = sxx > 0 ? sxy / sxx : 0
            return my + slope * (Double(i) - mx)
        }
    }
}
