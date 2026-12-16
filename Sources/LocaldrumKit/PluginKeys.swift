import Foundation

/// Which key of a drum plugin plays each drum. Drum plugins mostly follow the General MIDI drum map; one that
/// doesn't gets a user file next to its settings, `~/.config/localdrum/plugins/<id>.keys.json`:
/// `{"name": "…", "keys": {"hihatClosed": 66, "hihatOpen": 71, …}}` — drums not listed keep their GM key.
public enum PluginKeys {
    /// General MIDI, with the rim as the rimshot (40, what an e-kit's rim zone is), not GM's side stick (37).
    public static let generalMIDI: [DrumPiece: Int] = [
        .kick: 36, .snare: 38, .snareRim: 40, .hihatClosed: 42, .hihatPedal: 44, .hihatOpen: 46,
        .tom1: 48, .tom2: 45, .tom3: 43, .tom4: 41, .crash: 49, .crash2: 57, .splash: 55, .ride: 51, .rideBell: 53, .other: 38,
        .crossStick: 37, .china: 52, .cowbell: 56,
    ]

    struct File: Codable {
        var name: String?
        var keys: [String: Int]
    }

    /// GM, overridden by the file's keys (unknown drum names and out-of-range keys are ignored).
    public static func load(_ url: URL) -> [DrumPiece: Int] {
        var map = generalMIDI
        guard let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: data) else { return map }
        for (name, key) in f.keys {
            if let p = DrumPiece(rawValue: name), (0...127).contains(key) { map[p] = key }
        }
        return map
    }
}
