import Foundation

/// One complete recording of a song. The one in use is `recording.m4a`; earlier ones are kept in `_legacy/`
/// (never deleted). They are numbered by when they were recorded: Recording 1, 2, …
public struct SongRecording: Sendable, Hashable, Identifiable {
    public var number: Int
    public var url: URL
    public var date: Date
    public var inUse: Bool
    public var id: URL { url }
}

extension SongFolder {
    public var legacyDir: URL { url.appending(path: "_legacy") }

    /// Every complete recording, oldest first (Recording 1 is the first).
    public func recordings() -> [SongRecording] {
        let fm = FileManager.default
        var files: [(URL, Bool)] = []
        if fm.fileExists(atPath: recordingFile.path) { files.append((recordingFile, true)) }
        for n in (try? fm.contentsOfDirectory(atPath: legacyDir.path)) ?? [] where n.hasPrefix("recording-") && n.hasSuffix(".m4a") {
            files.append((legacyDir.appending(path: n), false))
        }
        let dated = files.map { u, inUse -> (URL, Bool, Date) in
            let a = try? fm.attributesOfItem(atPath: u.path)
            return (u, inUse, (a?[.creationDate] as? Date) ?? (a?[.modificationDate] as? Date) ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        return dated.enumerated().map { SongRecording(number: $0.offset + 1, url: $0.element.0, date: $0.element.2, inUse: $0.element.1) }
    }

    /// The number of the recording in use (nil: none yet).
    public var recordingInUse: Int? { recordings().first(where: \.inUse)?.number }

    /// Make an earlier recording the one in use. The one in use and its split tracks move to `_legacy/`; the
    /// tracks are made again from the chosen recording (they come from the recording, so they'd be wrong).
    public func useRecording(_ r: SongRecording) throws {
        guard !r.inUse else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        if fm.fileExists(atPath: recordingFile.path) {
            try fm.moveItem(at: recordingFile, to: legacyDir.appending(path: "recording-\(stamp).m4a"))
        }
        for (f, name) in [(drumsStemFile, "stem-drums"), (musicStemFile, "stem-music")] where fm.fileExists(atPath: f.path) {
            try fm.moveItem(at: f, to: legacyDir.appending(path: "\(name)-\(stamp).m4a"))
        }
        try fm.moveItem(at: r.url, to: recordingFile)
    }
}
