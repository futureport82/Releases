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
    /// A tester's pick is remembered between launches, unless the build or --tag pins a release.
    let pinned: Bool
    /// The remembered pick has been checked against GitHub this run.
    var pickChecked = false
    // Setup screen (shown while files are being installed)
    @Published var showSetup = false
    @Published var heading = ""
    @Published var fileText = ""
    @Published var amount = ""
    @Published var fileBar = 0.0
    @Published var allBar = 0.0
    @Published var setupStarted = Date()

    let facts: [String]
    /// Where the game is installed: ~/Library/Application Support/Futureport82 unless the player picked another
    /// place (saved in UserDefaults) or --install was given.
    private(set) var installDir: URL
    /// --install was given, so the location can't be changed from the launcher.
    let locationFixed: Bool
    let source: ReleaseSource
    let movieKey: Data?
    private(set) var updater: Updater
    var task: Task<Void, Never>?
    /// The game's drive was missing, so the updater read an empty install record: read it again once it's back.
    var reloadWhenDriveReturns = false

    static let locationKey = "InstallLocation"
    /// The release a tester picked, and the newest full release when they picked it: once a newer full release
    /// comes out (or the pick is deleted or becomes a full release), the launcher goes back to following the latest.
    static let pickKey = "ChosenRelease", pickLatestKey = "ChosenReleaseLatest"
    static let defaultInstallDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Futureport82")

    init() {
        let args = CommandLine.arguments
        func arg(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

        // The game installs next to the user's other app data, not inside this app (that would break its signature).
        locationFixed = arg("--install") != nil
        installDir = arg("--install").map { URL(fileURLWithPath: $0) }
            ?? UserDefaults.standard.string(forKey: Self.locationKey).map { URL(fileURLWithPath: $0) }
            ?? Self.defaultInstallDir
        if let dir = arg("--dir") {            // dev/test: a folder of builder output instead of GitHub
            source = DirectorySource(root: URL(fileURLWithPath: dir), tag: arg("--tag") ?? "")
            pinned = true
        } else {
            let pin = arg("--tag") ?? Bundle.main.object(forInfoDictionaryKey: "FP82ReleaseTag") as? String  // test builds pin their release
            pinned = pin != nil
            let tag = pin ?? UserDefaults.standard.string(forKey: Self.pickKey)
            source = GitHubSource(repo: arg("--repo") ?? Self.defaultRepo, tag: tag)
            chosenTag = tag
        }
        movieKey = Bundle.main.url(forResource: "movie", withExtension: "key")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .flatMap { Data(base64Encoded: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        updater = Updater(installDir: installDir, source: source, movieKey: movieKey)
        facts = (Bundle.main.url(forResource: "funfacts", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.shuffled()

        hookProgress()
    }

    func hookProgress() {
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
        versionText = missingDrive != nil ? "Drive not connected · \(launcher)"
            : updater.installedVersion == nil ? "Game not installed · \(launcher)"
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
        if !pinned {
            // Picking the newest full release is the same as picking Latest.
            let latestFull = releases.first { !$0.prerelease }?.tag
            if let tag, tag != latestFull {
                UserDefaults.standard.set(tag, forKey: Self.pickKey)
                UserDefaults.standard.set(latestFull, forKey: Self.pickLatestKey)
            } else {
                forgetPick()
            }
            pickChecked = true
        }
        run()
    }

    func forgetPick() {
        UserDefaults.standard.removeObject(forKey: Self.pickKey)
        UserDefaults.standard.removeObject(forKey: Self.pickLatestKey)
    }

    /// A pick remembered from an earlier run lasts until a newer full release comes out, or the picked release
    /// becomes a full release or is deleted; then the launcher follows the latest release again.
    func checkRememberedPick() async {
        guard !pinned, !pickChecked, let github = source as? GitHubSource, let tag = chosenTag else { return }
        guard let list = try? await github.macReleases() else { return }   // offline: keep the pick for now
        pickChecked = true
        releases = list
        let latestFull = list.first { !$0.prerelease }?.tag
        if tag == latestFull || !list.contains(where: { $0.tag == tag }) || latestFull != UserDefaults.standard.string(forKey: Self.pickLatestKey) {
            forgetPick()
            chosenTag = nil
            github.tag = nil
        }
    }

    var chosenName: String {
        guard let tag = chosenTag else { return "Latest" }
        return releases.first { $0.tag == tag }?.label ?? tag
    }

    func update(repair: Bool) async {
        if let drive = missingDrive {
            // Never download the game again onto the Mac just because its drive isn't plugged in.
            reloadWhenDriveReturns = true
            setState("Can't find the game's drive.", "The game is on \(drive). Plug it in, then press 'Check again'.\n"
                     + "Or choose Change Install Location in the Game menu.", canRetry: true)
            return
        }
        if reloadWhenDriveReturns {
            reloadWhenDriveReturns = false
            updater = Updater(installDir: installDir, source: source, movieKey: movieKey)
            hookProgress()
        }
        setState("Checking for updates...", busy: true)
        await checkRememberedPick()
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
                // Don't start a big download unasked (this also leaves time to pick another release or place).
                setState("Ready to install.", "The game is a \(Self.size(plan.downloadBytes)) download.\nIt will be installed on \(locationText).",
                         canInstall: true)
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

    // MARK: Install location and uninstall

    /// The drive (or folder) the game should be on, when it isn't there: an external drive that's unplugged.
    var missingDrive: String? {
        let parent = installDir.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.path) { return nil }
        let parts = installDir.standardizedFileURL.pathComponents
        if parts.count > 2 && parts[1] == "Volumes" { return "the drive \u{201C}\(parts[2])\u{201D}" }
        return (parent.path as NSString).abbreviatingWithTildeInPath
    }

    /// Where the game goes, for people: "this Mac" for the usual place, else the drive and folder.
    var locationText: String {
        if installDir.standardizedFileURL == Self.defaultInstallDir.standardizedFileURL { return "this Mac (in Application Support)" }
        let parts = installDir.standardizedFileURL.pathComponents
        if parts.count > 2 && parts[1] == "Volumes" {
            return "the drive \u{201C}\(parts[2])\u{201D}, in /\(parts.dropFirst(3).joined(separator: "/"))"
        }
        return (installDir.path as NSString).abbreviatingWithTildeInPath
    }

    /// The folder holds one of our installs (we only ever delete or move folders that do).
    static func isInstall(_ dir: URL) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(".fp82").path) }

    var installedSize: String {
        Self.size(updater.installedManifest?.files.reduce(Int64(0)) { $0 + $1.size } ?? 0)
    }

    var canManage: Bool { !busy && !locationFixed }

    func showInFinder() {
        if let app = updater.installedApp { NSWorkspace.shared.activateFileViewerSelecting([app]) }
        else if FileManager.default.fileExists(atPath: installDir.path) { NSWorkspace.shared.activateFileViewerSelecting([installDir]) }
    }

    @discardableResult
    func alert(_ title: String, _ text: String, _ buttons: [String] = ["OK"], critical: Bool = false) -> Int {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = critical ? .critical : .informational
        for b in buttons { a.addButton(withTitle: b) }
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    /// Switch to another install folder and look at what's there.
    func use(_ dir: URL) {
        installDir = dir.standardizedFileURL
        if installDir == Self.defaultInstallDir.standardizedFileURL { UserDefaults.standard.removeObject(forKey: Self.locationKey) }
        else { UserDefaults.standard.set(installDir.path, forKey: Self.locationKey) }
        updater = Updater(installDir: installDir, source: source, movieKey: movieKey)
        hookProgress()
        run()
    }

    /// Pick where the game goes. Before the first install it just changes the place; with the game installed it
    /// offers to move it there. Picking a folder that already has the game uses that copy.
    func chooseLocation() {
        guard canManage else { return }
        if gameRunning() { alert("Quit the game first.", "The game can't be moved while it's running."); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Install Here"
        panel.message = "Choose where to put the game. It goes in a folder called Futureport82 inside the one you pick."
        panel.directoryURL = installDir.deletingLastPathComponent()
        guard panel.runModal() == .OK, let picked = panel.url?.standardizedFileURL else { return }

        let fm = FileManager.default
        let target = Self.isInstall(picked) ? picked : picked.appendingPathComponent("Futureport82")
        if target == installDir.standardizedFileURL { return }
        guard fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            alert("Can't install there.", "The launcher isn't allowed to write to that folder. Choose another one."); return
        }
        if target.path.hasPrefix(installDir.standardizedFileURL.path + "/") {
            alert("Choose another place.", "That folder is inside the game's own folder."); return
        }
        if Self.isInstall(target) {
            // Already a copy there (e.g. a drive from another Mac): use it; it gets updated as usual.
            let old = Self.isInstall(installDir) ? "\n\nThe copy on \(locationText) is still there; you can delete it in Finder." : ""
            use(target)
            if !old.isEmpty { alert("Using the game in that folder.", "The launcher will check it and update it if needed." + old) }
            return
        }
        if fm.fileExists(atPath: target.path) {
            let empty = (try? fm.contentsOfDirectory(atPath: target.path))?.filter { $0 != ".DS_Store" }.isEmpty ?? false
            guard empty else { alert("Choose another place.", "There's already a folder called Futureport82 there with other files in it."); return }
            try? fm.removeItem(at: target)
        }
        guard Self.isInstall(installDir) else { use(target); return }

        let sameDrive = (try? installDir.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject)
            == (try? target.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject)
        let note = sameDrive ? "" : " Copying \(installedSize) to another drive can take several minutes."
        guard alert("Move the game?", "The game will be moved from \(locationText) to the folder you picked.\(note)",
                    ["Move", "Cancel"]) == 0 else { return }
        let from = installDir
        task?.cancel()
        setState("Moving the game...", sameDrive ? "" : "This can take several minutes. Don't unplug the drive.", busy: true)
        task = Task {
            do {
                try await Task.detached {
                    // Across drives: copy everything first, then delete the old copy, so nothing is lost if it fails.
                    if sameDrive { try fm.moveItem(at: from, to: target) }
                    else {
                        do { try fm.copyItem(at: from, to: target) } catch { try? fm.removeItem(at: target); throw error }
                        try fm.removeItem(at: from)
                    }
                }.value
                use(target)
            } catch {
                setState("Couldn't move the game.", Self.friendly(error), canPlay: gameInstalled, canRetry: true)
            }
        }
    }

    /// Delete the game folder. The launcher can't delete itself; the player drags it to the Trash.
    func uninstall() {
        guard !busy, Self.isInstall(installDir) else { return }
        if gameRunning() { alert("Quit the game first.", "The game can't be uninstalled while it's running."); return }
        guard alert("Uninstall Futureport '82?",
                    "This deletes the game (\(installedSize)) from \(locationText). Your game settings stay on this Mac.\n\n"
                    + "To remove the launcher too, drag it to the Trash afterwards.",
                    ["Uninstall", "Cancel"], critical: true) == 0 else { return }
        let dir = installDir
        task?.cancel()
        setState("Uninstalling...", busy: true)
        task = Task {
            do {
                try await Task.detached { try FileManager.default.removeItem(at: dir) }.value
                updater = Updater(installDir: installDir, source: source, movieKey: movieKey)
                hookProgress()
                installConfirmed = false
                setState("Game uninstalled.", "To remove the launcher too, quit it and drag it to the Trash.\n"
                         + "Or press Install to put the game back.", canInstall: true)
            } catch {
                setState("Couldn't uninstall the game.", Self.friendly(error), canRetry: true)
            }
        }
    }

    /// The Game menu items (menu bar and right-click), rebuilt each time a menu opens.
    func menuItems() -> [NSMenuItem] {
        func item(_ title: String, enabled: Bool, _ run: @escaping () -> Void) -> NSMenuItem {
            let i = MenuAction.item(title, run)
            i.isEnabled = enabled
            return i
        }
        let installed = Self.isInstall(installDir)
        return [
            item("Show Game in Finder", enabled: installed && missingDrive == nil) { [weak self] in self?.showInFinder() },
            item(installed ? "Move Game..." : "Change Install Location...", enabled: canManage) { [weak self] in self?.chooseLocation() },
            .separator(),
            item("Uninstall Game...", enabled: canManage && installed) { [weak self] in self?.uninstall() },
        ]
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
