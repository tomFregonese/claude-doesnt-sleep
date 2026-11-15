// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ClaudeDoesntSleep",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure logic: decision policy, session file format, pixel art. No IOKit, fully unit-tested.
        .target(name: "DoesntSleepCore"),
        // The menu bar app: system probes, privileged calls, UI.
        .executableTarget(name: "ClaudeDoesntSleep", dependencies: ["DoesntSleepCore"]),
        // Build tool: renders the app icon from the same pixel art (used by scripts/build-app.sh).
        .executableTarget(name: "make-icon", dependencies: ["DoesntSleepCore"], path: "Sources/MakeIcon"),
        .testTarget(name: "DoesntSleepCoreTests", dependencies: ["DoesntSleepCore"]),
    ]
)
