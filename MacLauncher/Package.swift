// swift-tools-version:5.9
// Mac launcher for Futureport '82. Reads the same release format as the Windows launcher
// (Tools/Release/ReleaseTool), from manifest-mac.json on the shared GitHub release. Build with build-launcher.sh.
import PackageDescription

let package = Package(
    name: "FP82MacLauncher",
    platforms: [.macOS(.v13)],
    targets: [
        // Release format, downloads and patching (the Swift counterpart of FP82.Release.Core + FP82.Updater).
        .target(name: "FP82Kit"),
        // The launcher app.
        .executableTarget(name: "FP82Launcher", dependencies: ["FP82Kit"]),
        // Command-line updater, for testing against a local folder of builder output.
        .executableTarget(name: "fp82-update", dependencies: ["FP82Kit"]),
    ]
)
