import AppKit
import CryptoKit
import FP82Kit
import Foundation

/// The launcher's state and flow; the Swift counterpart of FP82.Launcher/MainWindow.axaml.cs.
@MainActor
final class LauncherModel: ObservableObject {
    /// Where releases are hosted (override with --repo).
    static let defaultRepo = "futureport82/Releases"

    // Splash screen
    @Published var status = "Starting..."
    @Published var detail = ""
    @Published var busy = false
    @Published var canPlay = false
    @Published var canRetry = false
    @Published var canInstall = false       // first install waits for the Install button
    var installConfirmed = false
    @Published var versionText = ""
    @Published var buildText = ""
    // Release menu: nil follows the latest release; testers can pick another one.
    @Published var releases: [ReleaseInfo] = []
    @Published var chosenTag: String?
    // Setup screen (shown while files are being installed)
    @Published var showSetup = false
    @Published var heading = ""
    @Published var fileText = ""
    @Published var amount = ""
    @Published var fileBar = 0.0
    @Published var allBar = 0.0
    @Published var setupStarted = Date()

    let facts: [String]
    let installDir: URL
    let source: ReleaseSource
    let movieKey: Data?
    let updater: Updater
    var task: Task<Void, Never>?

    init() {
        let args = CommandLine.arguments
        func arg(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

        // The game installs next to the user's other app data, not inside this app (that would break its signature).
        installDir = arg("--install").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Futureport82")
        if let dir = arg("--dir") {            // dev/test: a folder of builder output instead of GitHub
            source = DirectorySource(root: URL(fileURLWithPath: dir), tag: arg("--tag") ?? "")
        } else {
            let tag = arg("--tag") ?? Bundle.main.object(forInfoDictionaryKey: "FP82ReleaseTag") as? String  // test builds pin their release
            source = GitHubSource(repo: arg("--repo") ?? Self.defaultRepo, tag: tag)
            chosenTag = tag
        }
        movieKey = Bundle.main.url(forResource: "movie", withExtension: "key")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .flatMap { Data(base64Encoded: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        updater = Updater(installDir: installDir, source: source, movieKey: movieKey)
        facts = (Bundle.main.url(forResource: "funfacts", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.shuffled()

        let model = self
        updater.progress = { p in DispatchQueue.main.async { model.show(p) } }
    }

    var gameInstalled: Bool { updater.installedApp != nil }

    func setState(_ status: String, _ detail: String = "", busy: Bool = false, canPlay: Bool = false, canRetry: Bool = false, canInstall: Bool = false) {
        self.busy = busy
        if !busy { showSetup = false }
        self.status = status
        self.detail = detail
        self.canPlay = canPlay
        self.canRetry = canRetry
        self.canInstall = canInstall
        let m = updater.installedManifest
        let launcher = "Launcher \(SelfUpdater.currentVersion)"
        versionText = updater.installedVersion == nil ? "Game not installed · \(launcher)"
            : "Game \(m?.release ?? updater.installedVersion!) · \(launcher)"
        buildText = updater.installedVersion.map { "Game files from release \($0)" } ?? ""
    }

    func startSetup(_ heading: String, _ amount: String) {
        self.heading = heading
        self.amount = amount
        fileText = ""
        fileBar = 0
        allBar = 0
        setupStarted = Date()
        showSetup = true
    }

    func run(repair: Bool = false) {
        task?.cancel()
        task = Task { await update(repair: repair) }
    }

    func cancel() { task?.cancel() }

    func install() {
        installConfirmed = true
        run()
    }

    func loadReleases() {
        guard let github = source as? GitHubSource else { return }
        Task { if let list = try? await github.macReleases() { releases = list } }
    }

    /// Switch to another release (nil: the latest) and install it.
    func choose(_ tag: String?) {
        guard let github = source as? GitHubSource, !busy, tag != chosenTag else { return }
        chosenTag = tag
        github.tag = tag
        run()
    }

    var chosenName: String {
        guard let tag = chosenTag else { return "Latest" }
        return releases.first { $0.tag == tag }?.label ?? tag
    }

    func update(repair: Bool) async {
        setState("Checking for updates...", busy: true)
        do {
            let manifest: Manifest
            do {
                manifest = try await source.latestManifest()
            } catch let e as URLError where !Task.isCancelled {
                // Offline or GitHub unreachable: play what's already installed.
                if gameInstalled { setState("Couldn't check for updates.", "You can still play the version you have installed.", canPlay: true, canRetry: true); return }
                throw e
            } catch FP82Error.notFound where gameInstalled && updater.installedVersion != nil {
                // No release has a Mac build (yet): nothing to update to, so play what's installed.
                setState("Ready to play.", repair ? "There's no release to check the files against yet." : "", canPlay: true, canRetry: repair)
                return
            }
            let plan = try await updater.plan(manifest: manifest, repair: repair)
            if updater.installedVersion == nil && !installConfirmed {
                // Don't start a big download unasked (this also leaves time to pick another release).
                setState("Ready to install.", "The game is a \(Self.size(plan.downloadBytes)) download.", canInstall: true)
                return
            }
            if plan.upToDate && updater.installedVersion == manifest.version {
                setState(repair ? "Ready to play. All files checked out fine." : "Ready to play.", canPlay: true)
                return
            }
            if gameRunning() { throw FP82Error.message("Quit the game, then press 'Check again' to update.") }
            if movieKey == nil && plan.toInstall.contains(where: \.encrypted) {
                throw FP82Error.message("This launcher build is missing its video key. Please download the latest launcher.")
            }
            let what = updater.installedVersion == nil ? "Installing the game" : repair ? "Repairing the game" : "Downloading update"
            setState("\(what)...", busy: true)
            if !plan.toInstall.isEmpty {
                startSetup("\(what)...", "\(plan.toInstall.count) \(plan.toInstall.count == 1 ? "file" : "files"), \(Self.size(plan.downloadBytes)) to download")
            }
            try await updater.apply(plan)
            setState("Ready to play.", canPlay: true)
        } catch is CancellationError {
            setState("Update cancelled.", gameInstalled ? "The game may be out of date." : "The game isn't installed yet.", canRetry: true)
        } catch {
            setState("Something went wrong.", Self.friendly(error), canPlay: gameInstalled && updater.installedVersion != nil, canRetry: true)
        }
    }

    func gameRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.standardizedFileURL.path.hasPrefix(installDir.standardizedFileURL.path + "/") == true }
    }

    func show(_ p: UpdateProgress) {
        guard busy else { return }
        guard showSetup else {
            if p.phase == .verifying { status = p.filesTotal > 0 ? "Checking installed files... \(p.filesDone + 1)/\(p.filesTotal)" : "Checking installed files..." }
            return
        }
        // "All files" runs once across the whole install: preparing 0-5%, downloading 5-90%, checking 90-100%.
        let file = 100 * min(max(p.itemDone, 0), 1)
        let files = p.filesTotal > 0 ? (Double(p.filesDone) + p.itemDone) / Double(p.filesTotal) : 0
        let all: Double
        switch p.phase {
        case .preparing:
            heading = "Preparing the update..."
            all = 5 * files
        case .downloading:
            heading = "Downloading..."
            all = 5 + (p.bytesTotal > 0 ? 85 * Double(p.bytesDone) / Double(p.bytesTotal) : 0)
            amount = "Downloaded \(Self.size(p.bytesDone)) of \(Self.size(p.bytesTotal))"
        case .finalizing:
            heading = "Checking the new files..."
            all = 90 + 10 * files
        default:
            return
        }
        fileText = p.message
        fileBar = file
        allBar = max(allBar, min(all, 100))
    }

    func play() {
        guard let app = updater.installedApp else { setState("Game files missing.", "Press 'Check again' to reinstall.", canRetry: true); return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            DispatchQueue.main.async {
                if let error { self.setState("Couldn't start the game.", error.localizedDescription, canPlay: true, canRetry: true) }
                else { NSApp.terminate(nil) }
            }
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes >= 1 << 30 ? String(format: "%.1f GB", Double(bytes) / 1073741824)
            : bytes >= 1 << 20 ? String(format: "%.0f MB", Double(bytes) / 1048576) : String(format: "%.0f KB", Double(bytes) / 1024)
    }

    static func friendly(_ e: Error) -> String {
        switch e {
        case is CryptoKitError: return "A downloaded video file couldn't be verified. Please try again; if it keeps happening, download the latest launcher."
        case let e as FP82Error: return e.localizedDescription
        case is URLError: return "Couldn't reach the download server. Check your internet connection and try again."
        case let e as CocoaError where e.code == .fileWriteOutOfSpace: return "Your Mac is out of disk space. Free some space and try again."
        case let e as CocoaError where e.code == .fileWriteNoPermission:
            return "The launcher doesn't have permission to write the game files.\n" + e.localizedDescription
        default: return e.localizedDescription
        }
    }
}
