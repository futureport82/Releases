import Foundation

// Swift copy of Tools/Release/ReleaseTool/FP82.Release.Core/Manifest.cs (schema 2). Keep the two in step.

/// One downloadable file on a GitHub release: a whole file, an encrypted movie, or a "pack" of pieces.
public struct AssetRef: Codable, Hashable {
    public var tag: String
    public var name: String
    /// Size and SHA-256 of the downloaded bytes (ciphertext for encrypted files).
    public var size: Int64
    public var sha256: String
}

/// One piece of a file, and where its bytes can be downloaded from.
public struct ChunkRef: Codable {
    public var hash: String     // first 16 bytes of SHA-256 of the uncompressed piece, hex
    public var length: Int      // uncompressed length
    public var asset: Int       // index into Manifest.assets
    public var offset: Int64    // where it starts in that asset
    public var stored: Int      // bytes stored in the asset; less than length means Brotli compressed

    enum CodingKeys: String, CodingKey { case hash = "h", length = "l", asset = "a", offset = "o", stored = "s" }
}

public struct FileEntry: Codable {
    /// Path relative to the install folder, forward slashes.
    public var path: String
    /// Size and SHA-256 of the installed (plain) file.
    public var size: Int64
    public var sha256: String
    /// pak | movie | binary | other
    public var kind: String
    /// True for movies: stored as one AssetCrypto-encrypted asset. Otherwise the file is made of chunks.
    public var encrypted: Bool
    public var asset: Int?
    public var chunks: [ChunkRef]?
    /// Mac: the file needs its executable bit (the game binary, dylibs, scripts).
    public var exec: Bool?
}

public struct LauncherInfo: Codable {
    public var version: String
    public var asset: Int
}

public struct Manifest: Codable {
    public static let currentSchema = 2
    /// The Mac launcher's manifest, next to the Windows launcher's manifest.json on the same release.
    public static let macFileName = "manifest-mac.json"

    public var schema: Int
    public var game: String
    /// Unique build tag (also the GitHub release tag).
    public var version: String
    /// Official release number shown to players.
    public var release: String?
    public var platform: String
    public var createdUtc: String?
    /// GitHub "owner/repo" that hosts the releases.
    public var repo: String
    /// Installs older than this can't be patched and reinstall fully.
    public var minBaseVersion: String?
    public var requiresFullReinstall: Bool
    public var launcher: LauncherInfo?
    /// Every asset this release needs, including ones hosted on older releases.
    public var assets: [AssetRef]
    public var files: [FileEntry]

    public static func decode(_ data: Data) throws -> Manifest {
        struct Head: Decodable { var schema: Int? }
        guard (try? JSONDecoder().decode(Head.self, from: data))?.schema == currentSchema else {
            throw FP82Error.message("This release uses a different format. Please download the latest launcher.")
        }
        return try JSONDecoder().decode(Manifest.self, from: data)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    public func assetURL(_ a: AssetRef) -> URL {
        func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s }
        return URL(string: "https://github.com/\(repo)/releases/download/\(esc(a.tag))/\(esc(a.name))")!
    }

    /// The game's app bundle, e.g. "Futureport82.app": the top folder that holds Contents/MacOS.
    public var appBundleName: String? {
        files.lazy.map(\.path).first { $0.contains(".app/Contents/MacOS/") }.map { String($0.split(separator: "/")[0]) }
    }
}

public enum FP82Error: LocalizedError {
    case message(String)
    case corrupt(String)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .message(let s), .corrupt(let s): return s
        case .notFound: return "No game release is available to download yet. Please try again later."
        }
    }
}
