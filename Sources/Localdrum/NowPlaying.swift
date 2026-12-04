import AppKit
import Foundation

/// What the music app on this Mac is playing, and where in the song it is.
///
/// Reads Spotify through its scripting interface (the same one Shortcuts and Alfred use): track id, title, artist,
/// duration, play state and position. Nothing is recorded — only these values. Polled twice a second on its own
/// thread; each reading is stamped with the host clock so takes can map their hits onto song time.
final class NowPlaying: @unchecked Sendable {
    struct Track: Sendable, Equatable {
        var id: String
        var title: String
        var artist: String
        var duration: Double
        var playing: Bool
        /// song position (s) at `host`
        var position: Double
        var host: Double

        /// song position now, extrapolated from the last reading
        func position(at h: Double) -> Double { playing ? position + (h - host) : position }
    }

    static let spotifyBundleID = "com.spotify.client"
    private let queue = DispatchQueue(label: "localdrum.nowplaying")
    private var script: NSAppleScript?
    private var timer: DispatchSourceTimer?

    private static let source = """
    if application id "com.spotify.client" is running then
      tell application id "com.spotify.client"
        if player state is stopped then return "stopped"
        set t to current track
        return (player state as string) & "\t" & (id of t) & "\t" & (name of t) & "\t" & (artist of t) & "\t" & (duration of t) & "\t" & (player position as string)
      end tell
    end if
    return ""
    """

    private var fast = false

    /// Read 10× a second while a song is being recorded (seeks are noticed within 0.1 s), else 2×.
    func setFast(_ on: Bool) {
        guard on != fast else { return }
        fast = on
        timer?.schedule(deadline: .now() + (on ? 0.1 : 0.5), repeating: on ? 0.1 : 0.5)
    }

    func start(_ update: @escaping @Sendable (Track?) -> Void) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in update(self?.read()) }
        t.resume()
        timer = t
    }

    private func read() -> Track? {
        let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Self.spotifyBundleID }
        guard running else { return nil }
        if script == nil {
            script = NSAppleScript(source: Self.source)
            script?.compileAndReturnError(nil)
        }
        var err: NSDictionary?
        let before = HostClock.now()
        guard let out = script?.executeAndReturnError(&err).stringValue else { return nil }
        let after = HostClock.now()
        let f = out.components(separatedBy: "\t")
        guard f.count == 6 else { return nil }
        // the position was read somewhere during the call; the midpoint is the best guess
        let pos = Double(f[5].replacingOccurrences(of: ",", with: ".")) ?? 0
        return Track(id: f[1], title: f[2], artist: f[3], duration: (Double(f[4]) ?? 0) / 1000,
                     playing: f[0] == "playing", position: pos, host: (before + after) / 2)
    }
}
