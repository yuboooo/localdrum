import Foundation

/// A minimal SFZ reader — enough for multi-sampled drum kits (e.g. Virtuosity Drums): headers `<control>`,
/// `<global>`, `<master>`, `<group>`, `<region>` with inheritance; `#define` / `#include`; the opcodes a drum kit
/// needs: `sample`, `key` / `lokey` / `hikey`, `lovel` / `hivel`, `seq_length` / `seq_position` (round robins),
/// `volume`, `amp_veltrack`, `group` / `off_by` (choke: a closed hi-hat stops the open one), `trigger`,
/// `locc` / `hicc` (evaluated against `set_cc` defaults) and `default_path`. Everything else is ignored.
public struct SFZ: Sendable {
    public struct Region: Sendable, Hashable {
        public var sample: URL
        public var lokey: Int
        public var hikey: Int
        public var lovel: Int
        public var hivel: Int
        public var seqLength: Int
        public var seqPosition: Int
        public var volumeDB: Double
        public var velTrack: Double
        public var group: Int
        public var offBy: Int?
        /// velocity curve points (amp_velcurve_N): velocity → gain 0…1
        public var velCurve: [Int: Double] = [:]
        /// fixed level from cc-linked amplitudes (amplitude_oncc: a mic's level set by its controller's default)
        public var ccGain: Double = 1
        /// controller conditions (locc / hicc) checked when a hit plays, e.g. the hi-hat pedal (cc4)
        public var ccLo: [Int: Int] = [:]
        public var ccHi: [Int: Int] = [:]
    }

    public var regions: [Region]

    public static func load(_ url: URL) throws -> SFZ {
        let root = url.deletingLastPathComponent()
        var defines: [String: String] = [:]
        var text = try expand(url, root: root, defines: &defines, depth: 0)
        // longest names first so $KICK_X isn't eaten by $KICK
        for (k, v) in defines.sorted(by: { $0.key.count > $1.key.count }) { text = text.replacingOccurrences(of: k, with: v) }
        return parse(text, root: root)
    }

    /// Text with comments removed and includes inlined; collects #defines.
    static func expand(_ url: URL, root: URL, defines: inout [String: String], depth: Int) throws -> String {
        guard depth < 16 else { return "" }
        var raw = try String(contentsOf: url, encoding: .utf8)
        while let a = raw.range(of: "/*"), let b = raw.range(of: "*/", range: a.upperBound..<raw.endIndex) { raw.removeSubrange(a.lowerBound..<b.upperBound) }
        var out: [String] = []
        for var line in raw.components(separatedBy: .newlines) {
            if let c = line.range(of: "//") { line = String(line[..<c.lowerBound]) }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#define") {
                let parts = t.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                if parts.count == 3 { defines[String(parts[1])] = String(parts[2]).trimmingCharacters(in: .whitespaces) }
            } else if t.hasPrefix("#include") {
                if let q1 = t.firstIndex(of: "\""), let q2 = t[t.index(after: q1)...].firstIndex(of: "\"") {
                    let rel = String(t[t.index(after: q1)..<q2])
                    out.append(try expand(root.appending(path: rel), root: root, defines: &defines, depth: depth + 1))
                }
            } else {
                out.append(line)
            }
        }
        return out.joined(separator: "\n")
    }

    static func parse(_ text: String, root: URL) -> SFZ {
        var control: [String: String] = [:], global: [String: String] = [:], master: [String: String] = [:]
        var group: [String: String] = [:], region: [String: String]?
        var current = "control"
        var regions: [Region] = []
        func finish() {
            guard let r = region else { return }
            var all = control
            for d in [global, master, group, r] { all.merge(d) { $1 } }
            if let reg = makeRegion(all, root: root, control: control) { regions.append(reg) }
            region = nil
        }
        let opcode = try! NSRegularExpression(pattern: "([A-Za-z0-9_]+)=")
        for line in text.components(separatedBy: "\n") {
            var rest = Substring(line)
            while !rest.isEmpty {
                rest = rest.drop { $0 == " " || $0 == "\t" }
                if rest.first == "<", let close = rest.firstIndex(of: ">") {
                    let h = String(rest[rest.index(after: rest.startIndex)..<close])
                    finish()
                    current = h
                    switch h {
                    case "control": control = [:]
                    case "global": global = [:]; master = [:]; group = [:]
                    case "master": master = [:]; group = [:]
                    case "group": group = [:]
                    case "region": region = [:]
                    default: break
                    }
                    rest = rest[rest.index(after: close)...]
                    continue
                }
                // opcodes on the rest of the line: a value runs until the next opcode (sample paths may have spaces)
                let s = String(rest)
                let ns = s as NSString
                let ms = opcode.matches(in: s, range: NSRange(location: 0, length: ns.length))
                guard !ms.isEmpty else { break }
                for (i, m) in ms.enumerated() {
                    let key = ns.substring(with: m.range(at: 1))
                    let vStart = m.range.location + m.range.length
                    var vEnd = i + 1 < ms.count ? ms[i + 1].range.location : ns.length
                    if let lt = s.dropFirst(vStart).firstIndex(of: "<") { vEnd = min(vEnd, s.distance(from: s.startIndex, to: lt)) }
                    let value = ns.substring(with: NSRange(location: vStart, length: max(0, vEnd - vStart))).trimmingCharacters(in: .whitespaces)
                    switch current {
                    case "control": control[key] = value
                    case "global": global[key] = value
                    case "master": master[key] = value
                    case "group": group[key] = value
                    case "region": region?[key] = value
                    default: break
                    }
                }
                // a header later on the same line
                if let lt = rest.firstIndex(of: "<"), rest[lt...].contains(">") { rest = rest[lt...] } else { break }
            }
        }
        finish()
        return SFZ(regions: regions)
    }

    static func makeRegion(_ o: [String: String], root: URL, control: [String: String]) -> Region? {
        guard let sample = o["sample"], (o["trigger"] ?? "attack") == "attack" else { return nil }
        // cc conditions: ones with a kit default (set_ccN) are settled now; the rest (the hi-hat pedal) per hit
        var ccLo: [Int: Int] = [:], ccHi: [Int: Int] = [:]
        for (k, v) in o where k.hasPrefix("locc") || k.hasPrefix("hicc") {
            guard let n = Int(k.dropFirst(4)), let limit = Int(Double(v) ?? 0) as Int? else { continue }
            if let d = control["set_cc\(n)"].flatMap(Double.init) {
                if k.hasPrefix("locc") && d < Double(limit) { return nil }
                if k.hasPrefix("hicc") && d > Double(limit) { return nil }
            } else if k.hasPrefix("locc") { ccLo[n] = limit } else { ccHi[n] = limit }
        }
        func int(_ k: String, _ d: Int) -> Int { o[k].flatMap { Int($0) ?? noteNumber($0) } ?? d }
        // a mic's level from its controller (amplitude_oncc101=100 with set_cc101=127 → full; with 0 → off)
        var ccGain = 1.0
        for (k, v) in o where k.hasPrefix("amplitude_oncc") {
            let n = String(k.dropFirst("amplitude_oncc".count))
            let cc = Double(control["set_cc" + n] ?? "0") ?? 0
            ccGain *= cc / 127 * (Double(v) ?? 100) / 100
        }
        if o.keys.contains(where: { $0.hasPrefix("amplitude_oncc") }) && ccGain <= 0.001 { return nil }   // that mic is off
        var curve: [Int: Double] = [:]
        for (k, v) in o where k.hasPrefix("amp_velcurve_") {
            if let n = Int(k.dropFirst("amp_velcurve_".count)), let g = Double(v) { curve[n] = g }
        }
        let key = o["key"].flatMap { Int($0) ?? noteNumber($0) }
        let path = (o["default_path"] ?? "") + sample.replacingOccurrences(of: "\\", with: "/")
        return Region(sample: root.appending(path: path).standardizedFileURL,
                      lokey: key ?? int("lokey", 0), hikey: key ?? int("hikey", 127),
                      lovel: int("lovel", 1), hivel: int("hivel", 127),
                      seqLength: int("seq_length", 1), seqPosition: int("seq_position", 1),
                      volumeDB: Double(o["volume"] ?? "0") ?? 0, velTrack: Double(o["amp_veltrack"] ?? "100") ?? 100,
                      group: int("group", 0), offBy: o["off_by"].flatMap(Int.init), velCurve: curve, ccGain: ccGain,
                      ccLo: ccLo, ccHi: ccHi)
    }

    /// "c4" / "f#3" → MIDI note (c4 = 60)
    static func noteNumber(_ s: String) -> Int? {
        let names = ["c": 0, "d": 2, "e": 4, "f": 5, "g": 7, "a": 9, "b": 11]
        let l = s.lowercased()
        guard let f = l.first, let base = names[String(f)] else { return nil }
        var rest = l.dropFirst(), acc = 0
        if rest.first == "#" { acc = 1; rest = rest.dropFirst() } else if rest.first == "b" && rest.count > 1 { acc = -1; rest = rest.dropFirst() }
        guard let oct = Int(rest) else { return nil }
        return (oct + 1) * 12 + base + acc
    }

    /// The regions a hit plays: key and velocity match, and the round robin's turn (`counter` counts hits per key).
    public func regions(note: Int, velocity: Int, counter: Int, cc: [Int: Int] = [:]) -> [Region] {
        regions.filter { r in
            r.lokey <= note && note <= r.hikey && r.lovel <= velocity && velocity <= r.hivel
                && (r.seqLength <= 1 || ((counter % r.seqLength) + 1) == r.seqPosition)
                && r.ccLo.allSatisfy { (cc[$0.key] ?? 0) >= $0.value } && r.ccHi.allSatisfy { (cc[$0.key] ?? 0) <= $0.value }
        }
    }

    /// Gain of a region for a velocity, with its volume and mic level. The velocity curve is the region's own
    /// (amp_velcurve_N points, linear in between, from (0, 0) to (127, 1) unless given), else the SFZ default
    /// (vel/127)², both scaled by amp_veltrack.
    public static func gain(_ r: Region, velocity: Int) -> Double {
        let v = Double(max(0, min(127, velocity)))
        let track = r.velTrack / 100
        var curve: Double
        if r.velCurve.isEmpty {
            curve = (v / 127) * (v / 127)
        } else {
            var pts = r.velCurve
            if pts[0] == nil { pts[0] = 0 }
            if pts[127] == nil { pts[127] = 1 }
            let keys = pts.keys.sorted()
            let hi = keys.first { Double($0) >= v } ?? 127
            let lo = keys.last { Double($0) <= v } ?? 0
            if hi == lo { curve = pts[lo]! }
            else {
                let f = (v - Double(lo)) / Double(hi - lo)
                curve = pts[lo]! + f * (pts[hi]! - pts[lo]!)
            }
            // past the last defined point the region is at its top level (its layer ends there)
            if let last = r.velCurve.keys.max(), Double(last) <= v { curve = max(curve, r.velCurve[last]!) }
        }
        let g = 1 - track + track * curve
        return g * pow(10, r.volumeDB / 20) * r.ccGain
    }
}
