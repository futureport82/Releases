import AppKit
import CryptoKit
import FP82Kit
import Foundation
import Security

/// Keeps the launcher itself up to date: at start it compares its version with the newest launcher-mac.json on
/// GitHub, and if that's newer it downloads the zip, checks its hash and that it's signed by the same developer,
/// swaps the app bundle in place and reopens. Anything unexpected (no network, a read-only location, an unsigned
/// dev build) just skips the update; the old launcher keeps working.
enum SelfUpdater {
    static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// True if "a" is a higher version than "b" (1.10.0 > 1.9.2).
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    static var bundleURL: URL { Bundle.main.bundleURL }
    static var oldURL: URL { bundleURL.deletingLastPathComponent().appendingPathComponent("." + bundleURL.lastPathComponent + ".old") }

    /// Returns true if a new launcher was installed and opened (the caller should quit).
    @MainActor
    static func run(_ source: GitHubSource, status: (String) -> Void) async -> Bool {
        try? FileManager.default.removeItem(at: oldURL)   // left over from the last update
        guard !CommandLine.arguments.contains("--no-self-update"),
              !bundleURL.path.contains("/AppTranslocation/"),   // run straight from a quarantined download: read-only
              let team = teamID(),                              // unsigned/ad-hoc dev build
              let info = try? await source.latestLauncher(),
              isNewer(info.version, than: currentVersion) else { return false }

        status("Updating the launcher to \(info.version)...")
        do {
            let zip = try await source.download(info.zip)
            let hash = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
            guard hash == info.sha256.lowercased() else { throw FP82Error.message("launcher download doesn't match its hash") }

            let fm = FileManager.default
            let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundleURL, create: true)
            defer { try? fm.removeItem(at: work) }
            let zipURL = work.appendingPathComponent(MacLauncherRelease.zipName)
            try zip.write(to: zipURL)
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zipURL.path, work.path]
            try ditto.run(); ditto.waitUntilExit()
            guard ditto.terminationStatus == 0,
                  let newApp = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
                  signedBy(team, newApp) else { throw FP82Error.message("downloaded launcher isn't signed by the same developer") }

            try fm.moveItem(at: bundleURL, to: oldURL)
            do { try fm.moveItem(at: newApp, to: bundleURL) }
            catch { try? fm.moveItem(at: oldURL, to: bundleURL); throw error }

            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.arguments = Array(CommandLine.arguments.dropFirst())
            _ = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
            return true
        } catch {
            NSLog("Launcher self-update skipped: \(error)")
            return false
        }
    }

    /// The Developer ID team that signed this launcher, or nil for ad-hoc/unsigned builds.
    static func teamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// The app at `url` is validly signed with a Developer ID from `team`.
    static func signedBy(_ team: String, _ url: URL) -> Bool {
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
              SecRequirementCreateWithString("anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" as CFString, [], &requirement) == errSecSuccess
        else { return false }
        return SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), requirement) == errSecSuccess
    }
}
