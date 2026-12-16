import Foundation

/// Where things live.
/// - Takes: `~/Movies/localdrum/<yyyy-MM-dd-HHmmss>/` (override: `LOCALDRUM_TAKES`) — take.json, take.mid,
///   video.mov, localcut/ (hand-off files). Under ~/Movies so sandboxed editors (DaVinci Resolve) can read videos.
/// - Settings: `~/.config/localdrum/settings.json` (override: `LOCALDRUM_HOME`).
public enum Paths {
    public static var takesRoot: URL {
        if let p = ProcessInfo.processInfo.environment["LOCALDRUM_TAKES"], !p.isEmpty { return URL(filePath: p) }
        return userHome.appending(path: "Movies/localdrum")
    }
    public static var home: URL {
        if let p = ProcessInfo.processInfo.environment["LOCALDRUM_HOME"], !p.isEmpty { return URL(filePath: p) }
        return userHome.appending(path: ".config/localdrum")
    }
    /// the user's home folder (on iPad: the app's own container)
    static var userHome: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
        #else
        URL(filePath: NSHomeDirectory())
        #endif
    }
    public static var settingsFile: URL { home.appending(path: "settings.json") }
}

/// A take on disk.
public struct TakeFolder: Sendable, Hashable, Identifiable {
    public let url: URL
    public var id: URL { url }
    public init(url: URL) { self.url = url }

    public var takeFile: URL { url.appending(path: "take.json") }
    public var midiFile: URL { url.appending(path: "take.mid") }
    public var localcutDir: URL { url.appending(path: "localcut") }
    public func videoURL(_ take: Take) -> URL? { take.video.map { url.appending(path: $0.file) } }

    public func load() throws -> Take { try Take.decode(Data(contentsOf: takeFile)) }

    public func save(_ take: Take) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try take.encoded().write(to: takeFile, options: .atomic)
        try MIDIFileWriter.data(for: take, bpm: take.bpm ?? Analyzer.analyze(take)?.bpm ?? 120).write(to: midiFile, options: .atomic)
    }
}

public enum TakeStore {
    static let nameFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f
    }()

    /// A new, not yet existing take folder named after `date`.
    public static func newFolder(at date: Date = Date(), root: URL = Paths.takesRoot) -> TakeFolder {
        var url = root.appending(path: nameFormat.string(from: date))
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appending(path: nameFormat.string(from: date) + "-\(n)")
            n += 1
        }
        return TakeFolder(url: url)
    }

    /// All takes, newest first.
    public static func list(root: URL = Paths.takesRoot) -> [TakeFolder] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.map { TakeFolder(url: root.appending(path: $0)) }
            .filter { FileManager.default.fileExists(atPath: $0.takeFile.path) }
            .sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    /// Find a take by folder path or folder name.
    public static func find(_ ref: String, root: URL = Paths.takesRoot) -> TakeFolder? {
        let direct = URL(filePath: (ref as NSString).expandingTildeInPath)
        if FileManager.default.fileExists(atPath: direct.appending(path: "take.json").path) { return TakeFolder(url: direct) }
        if ref == "latest" { return list(root: root).first }
        return list(root: root).first { $0.url.lastPathComponent == ref || $0.url.lastPathComponent.hasPrefix(ref) }
    }
}
