import SwiftUI

/// localdrum Stage: the iPad on the music stand. It shows what the Mac shows — the chart with its cursor, the
/// practice block under way — and plays, pauses and moves on for you. Everything runs on the Mac (the kit, the
/// sound, scoring, the agent); this is its screen and remote.
@main
struct StageApp: App {
    @State private var client = StageClient()
    var body: some Scene {
        WindowGroup {
            StageRoot()
                .environment(client)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }      // a music stand doesn't go dark
                .task { client.startBrowsing() }
        }
    }
}
