import Foundation

/// Where manifests and assets come from: GitHub Releases, or a local folder of builder output for testing.
public protocol ReleaseSource {
    func latestManifest() async throws -> Manifest
    /// Exactly `length` bytes of an asset, starting at `offset`.
    func read(_ m: Manifest, _ a: AssetRef, offset: Int64, length: Int) async throws -> Data
}

/// A GitHub release that has Mac files, for the launcher's release menu.
public struct ReleaseInfo: Hashable, Sendable {
    public let tag: String, name: String, prerelease: Bool
    /// What the menu shows: test builds by their tag (their titles are all alike), full releases by name.
    public var label: String { prerelease ? "\(tag) (test)" : name }
}

/// A published Mac launcher (launcher-mac.json next to Futureport82Launcher-Mac.zip).
public struct MacLauncherRelease: Sendable {
    public static let fileName = "launcher-mac.json", zipName = "Futureport82Launcher-Mac.zip"
    /// The release that holds the current Mac launcher (never marked Latest, so game updates aren't affected).
    public static let releaseTag = "mac-launcher"
    public let version: String, sha256: String, zip: URL
}

public final class GitHubSource: ReleaseSource {
    let repo: String
    /// nil follows the latest release; set it to install one release instead.
    public var tag: String?
    let session: URLSession

    /// `tag` pins one release (pre-releases included) instead of following the latest one.
    public init(repo: String, tag: String? = nil) {
        self.repo = repo
        self.tag = tag
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 30 * 60
        c.httpAdditionalHeaders = ["User-Agent": "Futureport82-MacLauncher/1.0"]
        c.urlCache = nil
        session = URLSession(configuration: c)
    }

    func get(_ url: URL, headers: [String: String] = [:]) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The newest Mac launcher: from the "mac-launcher" release; else "Latest" if it has one, else the newest full
    /// release with one, else the newest pre-release with one (same rule as the game). nil if no release has one yet.
    public func latestLauncher() async throws -> MacLauncherRelease? {
        struct File: Decodable { var version: String; var sha256: String }
        for base in ["https://github.com/\(repo)/releases/download/\(MacLauncherRelease.releaseTag)/",
                     "https://github.com/\(repo)/releases/latest/download/"] {
            let (d, s) = try await get(URL(string: base + MacLauncherRelease.fileName)!)
            if s == 200 {
                let f = try JSONDecoder().decode(File.self, from: d)
                return MacLauncherRelease(version: f.version, sha256: f.sha256, zip: URL(string: base + MacLauncherRelease.zipName)!)
            }
            guard s == 404 else { throw URLError(.badServerResponse) }
        }
        struct Asset: Decodable { var name: String; var browser_download_url: String }
        struct Release: Decodable { var draft: Bool; var prerelease: Bool; var assets: [Asset] }
        let (list, ls) = try await get(URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30")!,
                                       headers: ["Accept": "application/vnd.github+json"])
        guard ls == 200 else { throw URLError(.badServerResponse) }
        let published = try JSONDecoder().decode([Release].self, from: list).filter { !$0.draft }
        func urls(_ r: Release) -> (URL, URL)? {
            guard let j = r.assets.first(where: { $0.name == MacLauncherRelease.fileName }).flatMap({ URL(string: $0.browser_download_url) }),
                  let z = r.assets.first(where: { $0.name == MacLauncherRelease.zipName }).flatMap({ URL(string: $0.browser_download_url) }) else { return nil }
            return (j, z)
        }
        guard let (json, zip) = published.lazy.filter({ !$0.prerelease }).compactMap(urls).first ?? published.lazy.compactMap(urls).first
        else { return nil }
        let (jd, js) = try await get(json)
        guard js == 200 else { throw URLError(.badServerResponse) }
        let f = try JSONDecoder().decode(File.self, from: jd)
        return MacLauncherRelease(version: f.version, sha256: f.sha256, zip: zip)
    }

    public func download(_ url: URL) async throws -> Data {
        let (data, status) = try await get(url)
        guard status == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// Every published release that has Mac files, newest first.
    public func macReleases() async throws -> [ReleaseInfo] {
        struct Asset: Decodable { var name: String }
        struct Release: Decodable { var tag_name: String; var name: String?; var draft: Bool; var prerelease: Bool; var assets: [Asset] }
        let (data, s) = try await get(URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=50")!,
                                      headers: ["Accept": "application/vnd.github+json"])
        guard s == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([Release].self, from: data)
            .filter { !$0.draft && $0.assets.contains { $0.name == Manifest.macFileName } }
            .map { ReleaseInfo(tag: $0.tag_name, name: ($0.name ?? "").isEmpty ? $0.tag_name : $0.name!, prerelease: $0.prerelease) }
    }

    /// The newest published release that has a Mac manifest. Usually that's "Latest"; if the latest release has no Mac
    /// build (yet), the GitHub API finds the newest one that does.
    public func latestManifest() async throws -> Manifest {
        let release = tag.map { "download/" + ($0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0) } ?? "latest/download"
        var (data, status) = try await get(URL(string: "https://github.com/\(repo)/releases/\(release)/\(Manifest.macFileName)")!)
        if status == 404 && tag == nil {
            struct Asset: Decodable { var name: String; var browser_download_url: String }
            struct Release: Decodable { var draft: Bool; var prerelease: Bool; var assets: [Asset] }
            let (list, s) = try await get(URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30")!,
                                          headers: ["Accept": "application/vnd.github+json"])
            guard s == 200 else { throw s == 404 ? FP82Error.notFound : URLError(.badServerResponse) }
            let releases = try JSONDecoder().decode([Release].self, from: list)
            // Newest full release with Mac files; until there is one, the newest pre-release with Mac files (testing).
            func macManifest(_ r: Release) -> URL? { r.assets.first { $0.name == Manifest.macFileName }.flatMap { URL(string: $0.browser_download_url) } }
            let published = releases.filter { !$0.draft }
            guard let url = published.lazy.filter({ !$0.prerelease }).compactMap(macManifest).first
                    ?? published.lazy.compactMap(macManifest).first
            else { throw FP82Error.notFound }
            (data, status) = try await get(url)
        }
        guard status == 200 else { throw status == 404 ? FP82Error.notFound : URLError(.badServerResponse) }
        var m = try Manifest.decode(data)
        if m.repo.isEmpty { m.repo = repo }
        return m
    }

    public func read(_ m: Manifest, _ a: AssetRef, offset: Int64, length: Int) async throws -> Data {
        guard length > 0 else { return Data() }
        let (data, status) = try await get(m.assetURL(a), headers: ["Range": "bytes=\(offset)-\(offset + Int64(length) - 1)"])
        switch status {
        case 206 where data.count == length: return data
        case 200 where data.count >= Int(offset) + length: return data.subdata(in: Int(offset)..<Int(offset) + length)   // Range ignored
        case 404: throw FP82Error.message("A file of this release is missing from the server (\(a.name)). Please try again later.")
        default: throw URLError(.networkConnectionLost)
        }
    }
}

/// A folder laid out like builder output: root/<tag>/manifest-mac.json and root/<tag>/assets/<name>.
public final class DirectorySource: ReleaseSource {
    let root: URL, tag: String

    public init(root: URL, tag: String) { self.root = root; self.tag = tag }

    public func latestManifest() async throws -> Manifest {
        try Manifest.decode(Data(contentsOf: root.appendingPathComponent(tag).appendingPathComponent(Manifest.macFileName)))
    }

    public func read(_ m: Manifest, _ a: AssetRef, offset: Int64, length: Int) async throws -> Data {
        let h = try FileHandle(forReadingFrom: root.appendingPathComponent(a.tag).appendingPathComponent("assets").appendingPathComponent(a.name))
        defer { try? h.close() }
        try h.seek(toOffset: UInt64(offset))
        let d = try h.read(upToCount: length) ?? Data()
        guard d.count == length else { throw FP82Error.corrupt("Incomplete download of \(a.name)") }
        return d
    }
}
