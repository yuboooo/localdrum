import CoreServices
import Foundation
import LocaldrumKit

/// Keeps the agent beside the player in the loop: what is on screen goes to `.app/context.json` (when it changes,
/// and the playhead about once a second), and changes the agent makes in the library show up in the app at once.
@MainActor
final class AgentLink {
    private var last: AppContext?
    private var watcher: FSEventStreamRef?
    private var onChange: (() -> Void)?
    private var pendingRefresh = false

    /// Write what's on screen, if it changed.
    func publish(_ c: AppContext) {
        var a = c, b = last
        a.updatedAt = .distantPast; b?.updatedAt = .distantPast
        guard a != b else { return }
        last = c
        try? c.save()
    }

    /// Call `changed` (at most every half second) when anything under these folders changes.
    func watch(_ dirs: [URL], changed: @escaping () -> Void) {
        onChange = changed
        for d in dirs { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let link = Unmanaged<AgentLink>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in link.fired() }
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, dirs.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        watcher = s
    }

    private func fired() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            pendingRefresh = false
            onChange?()
        }
    }
}
