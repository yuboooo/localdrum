// swift-tools-version: 6.0
// localdrum — practise on an electronic drum kit, record every hit (and the camera), review, and hand takes to localcut.
// Build the app: scripts/build.sh  (→ build/localdrum.app)   Tests: swift test
import PackageDescription

let package = Package(
    name: "Localdrum",
    platforms: [.macOS("26.0"), .iOS("26.0")],   // iOS: the iPad stage app (ipad/) uses LocaldrumKit
    products: [
        .library(name: "LocaldrumKit", targets: ["LocaldrumKit"]),
        .executable(name: "localdrum", targets: ["localdrum-cli"]),
    ],
    dependencies: [
        // MIDI I/O: managed, auto-reconnecting CoreMIDI connections, Swift 6 (MIT)
        .package(url: "https://github.com/orchetect/swift-midi-io", from: "1.1.0"),
        // the agent panel's terminal (MIT)
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
    ],
    targets: [
        // pure model + analysis + file formats; no UI, no audio, fully testable
        .target(name: "LocaldrumKit", path: "Sources/LocaldrumKit"),
        // command line for agents and localcut: list / analyze / export takes
        .executableTarget(name: "localdrum-cli", dependencies: ["LocaldrumKit"], path: "Sources/localdrum-cli"),
        // the Mac app
        .executableTarget(
            name: "LocaldrumApp",
            dependencies: ["LocaldrumKit", .product(name: "SwiftMIDIIO", package: "swift-midi-io"),
                           .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/Localdrum"
        ),
        .testTarget(name: "LocaldrumKitTests", dependencies: ["LocaldrumKit"], path: "Tests/LocaldrumKitTests"),
    ]
)
