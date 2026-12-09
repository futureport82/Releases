import Foundation

// Swift port of Tools/Release/ReleaseTool/FP82.Updater/Updater.cs. Same steps and the same guarantees: every new
// file is rebuilt in a staging folder (from pieces already on disk plus downloaded ones) and verified before any
// installed file is replaced, and a cancelled or failed run resumes where it stopped.

public enum UpdatePhase { case checking, verifying, preparing, downloading, finalizing, done }

public struct UpdateProgress {
    public var phase: UpdatePhase
    public var message: String
    public var bytesDone: Int64 = 0, bytesTotal: Int64 = 0
    public var filesDone = 0, filesTotal = 0
    /// How far through the file named in `message`, 0 to 1.
    public var itemDone = 0.0
}

public struct UpdatePlan {
    public let manifest: Manifest
    public let toInstall: [FileEntry]       // missing or changed files
    public let toDelete: [String]           // files we installed that the release no longer has
    public let fullReinstall: Bool
    public let downloadBytes: Int64         // estimate: pieces not already on disk, plus videos
    public var upToDate: Bool { toInstall.isEmpty && toDelete.isEmpty }
}

/// Installed-state cache so 8 GB isn't re-hashed on every launch: a file is trusted while its size and mtime match.
struct InstallState: Codable {
    var version = ""
    var files: [String: StateFile] = [:]
    struct StateFile: Codable { var size: Int64; var mtime: Double; var sha256: String }
}

public final class Updater {
    static let rangeGap: Int64 = 128 * 1024        // download small gaps rather than start another request
    static let rangeMax: Int64 = 16 * 1024 * 1024
    static let attempts = 4

    public let root: URL
    let metaDir, tmpDir, statePath, installedPath: URL
    let source: ReleaseSource
    let movieKey: Data?
    var state: InstallState
    let fm = FileManager.default
    /// Called from background threads.
    public var progress: ((UpdateProgress) -> Void)?

    public init(installDir: URL, source: ReleaseSource, movieKey: Data?) {
        root = installDir.standardizedFileURL
        metaDir = root.appendingPathComponent(".fp82")
        tmpDir = metaDir.appendingPathComponent("tmp")      // same volume as the install, so the final rename is atomic
        statePath = metaDir.appendingPathComponent("state.json")
        installedPath = metaDir.appendingPathComponent("manifest.json")
        self.source = source
        self.movieKey = movieKey
        state = (try? JSONDecoder().decode(InstallState.self, from: Data(contentsOf: statePath))) ?? InstallState()
    }

    public var installedVersion: String? { state.version.isEmpty ? nil : state.version }
    public var installedManifest: Manifest? { try? Manifest.decode(Data(contentsOf: installedPath)) }
    /// The installed game app, if its executable is there.
    public var installedApp: URL? {
        guard let name = installedManifest?.appBundleName else { return nil }
        let app = root.appendingPathComponent(name)
        return fm.fileExists(atPath: app.appendingPathComponent("Contents/MacOS").path) ? app : nil
    }

    func report(_ p: UpdateProgress) { progress?(p) }

    /// Free space on the drive holding `dir`. The "important usage" figure includes space macOS can purge, but it's
    /// only reported for the Mac's own (APFS) disks; external exFAT/HFS drives report 0, so fall back to plain free space.
    static func freeSpace(_ dir: URL) -> Int64? {
        guard let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        let important = v.volumeAvailableCapacityForImportantUsage ?? 0
        let plain = Int64(v.volumeAvailableCapacity ?? 0)
        let free = max(important, plain)
        return free > 0 ? free : nil
    }

    func saveState() throws { try writeAtomic(statePath, JSONEncoder().encode(state)) }

    func writeAtomic(_ url: URL, _ data: Data) throws {
        try fm.createDirectory(at: metaDir, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func local(_ rel: String) throws -> URL {
        let url = root.appendingPathComponent(rel).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else { throw FP82Error.corrupt("The release lists a file outside the install folder: \(rel)") }
        return url
    }

    func attrs(_ url: URL) -> (size: Int64, mtime: Double)? {
        guard let a = try? fm.attributesOfItem(atPath: url.path), (a[.type] as? FileAttributeType) == .typeRegular,
              let size = a[.size] as? NSNumber, let date = a[.modificationDate] as? Date else { return nil }
        return (size.int64Value, date.timeIntervalSince1970)
    }

    // MARK: Plan

    /// Compares the install with the latest manifest. Hashes only files whose size or mtime changed since the last
    /// check, or every file when `repair` is set.
    public func plan(manifest: Manifest? = nil, repair: Bool = false) async throws -> UpdatePlan {
        report(UpdateProgress(phase: .checking, message: "Checking for updates..."))
        let m: Manifest
        if let manifest { m = manifest } else { m = try await source.latestManifest() }
        if repair { state.files.removeAll() }

        var full = m.requiresFullReinstall || (m.minBaseVersion.map { !state.version.isEmpty && state.version < $0 } ?? false)
        if state.version == m.version { full = false }    // already reinstalled for this release

        var toInstall: [FileEntry] = [], current: [FileEntry] = []
        for (i, f) in m.files.enumerated() {
            try Task.checkCancellation()
            report(UpdateProgress(phase: .verifying, message: f.path, filesDone: i, filesTotal: m.files.count))
            if try full || !(isCurrent(f)) { toInstall.append(f) } else { current.append(f) }
        }
        let keep = Set(m.files.map { $0.path.lowercased() })
        let installed = installedManifest
        var managed = Set(state.files.keys)
        installed?.files.forEach { managed.insert($0.path) }
        // Only files WE installed are ever deleted.
        let toDelete = try managed.filter { p in try !keep.contains(p.lowercased()) && fm.fileExists(atPath: local(p).path) }.sorted()

        let have = full ? [:] : try localPieces(installed, current)
        var seen = Set<String>(), bytes: Int64 = 0
        for f in toInstall {
            if f.encrypted, let ai = f.asset { if seen.insert(m.assets[ai].name).inserted { bytes += m.assets[ai].size } }
            else { for c in f.chunks ?? [] where have[c.hash] == nil && seen.insert(c.hash).inserted { bytes += Int64(c.stored) } }
        }
        try saveState()
        return UpdatePlan(manifest: m, toInstall: toInstall, toDelete: toDelete, fullReinstall: full, downloadBytes: bytes)
    }

    func isCurrent(_ f: FileEntry) throws -> Bool {
        let url = try local(f.path)
        guard let a = attrs(url), a.size == f.size else { return false }
        if let s = state.files[f.path], s.size == a.size, s.mtime == a.mtime, s.sha256 == f.sha256 { return true }   // cached verdict
        guard try FileHash.sha256(url) == f.sha256 else { return false }
        state.files[f.path] = .init(size: a.size, mtime: a.mtime, sha256: f.sha256)
        return true
    }

    /// Where pieces can be found on disk. Entries may be stale; every piece is re-hashed before it's used.
    func localPieces(_ installed: Manifest?, _ current: [FileEntry]) throws -> [String: (URL, Int64)] {
        var map: [String: (URL, Int64)] = [:]
        for f in current + (installed?.files ?? []) {
            guard let chunks = f.chunks else { continue }
            let url = try local(f.path)
            guard fm.fileExists(atPath: url.path) else { continue }
            var at: Int64 = 0
            for c in chunks { if map[c.hash] == nil { map[c.hash] = (url, at) }; at += Int64(c.length) }
        }
        return map
    }

    // MARK: Apply

    final class Need { let chunk: ChunkRef; var targets: [(URL, Int64)] = []; init(_ c: ChunkRef) { chunk = c } }

    func staged(_ f: FileEntry) -> URL { tmpDir.appendingPathComponent(f.sha256 + ".new") }

    public func apply(_ plan: UpdatePlan) async throws {
        let m = plan.manifest
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let changing = Set(plan.toInstall.map(\.path))
        let have = plan.fullReinstall ? [:] : try localPieces(installedManifest, m.files.filter { !changing.contains($0.path) })
        // Identical content is built once.
        var groups: [[FileEntry]] = [], groupIndex: [String: Int] = [:]
        for f in plan.toInstall {
            if let i = groupIndex[f.sha256] { groups[i].append(f) } else { groupIndex[f.sha256] = groups.count; groups.append([f]) }
        }

        var need: Int64 = 0
        for g in groups { need += g[0].size * Int64(g.count) - (attrs(staged(g[0]))?.size ?? 0) }
        need += plan.toInstall.filter(\.encrypted).map(\.size).max() ?? 0
        if let free = Self.freeSpace(root.deletingLastPathComponent()), free < need {
            throw FP82Error.message("Not enough disk space: need about \(need >> 20) MB free, have \(free >> 20) MB.")
        }

        // 1. Fill staged files from what's already on disk; collect the pieces still missing.
        var missing: [String: Need] = [:], missingOrder: [String] = []
        for (index, g) in groups.enumerated() where !g[0].encrypted {
            try Task.checkCancellation()
            let f = g[0], url = staged(f)
            report(UpdateProgress(phase: .preparing, message: f.path, filesDone: index, filesTotal: groups.count))
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            let dst = try FileHandle(forUpdating: url)
            defer { try? dst.close() }
            let existing = Int64(try dst.seekToEnd())
            try dst.truncate(atOffset: UInt64(f.size))
            var sources: [URL: FileHandle] = [:]
            defer { sources.values.forEach { try? $0.close() } }
            var at: Int64 = 0, reported: Int64 = 0
            for c in f.chunks ?? [] {
                try autoreleasepool {
                    var ok = false
                    if at + Int64(c.length) <= existing, let d = try readAt(dst, at, c.length), Pieces.hash(d) == c.hash { ok = true }   // resumed
                    if !ok, let (path, offset) = have[c.hash] {
                        if sources[path] == nil { sources[path] = try FileHandle(forReadingFrom: path) }
                        if let d = try readAt(sources[path]!, offset, c.length), Pieces.hash(d) == c.hash {
                            try dst.seek(toOffset: UInt64(at)); try dst.write(contentsOf: d); ok = true
                        }
                    }
                    if !ok {
                        if missing[c.hash] == nil { missing[c.hash] = Need(c); missingOrder.append(c.hash) }
                        missing[c.hash]!.targets.append((url, at))
                    }
                }
                at += Int64(c.length)
                if at - reported >= 16 << 20 || at == f.size {
                    reported = at
                    report(UpdateProgress(phase: .preparing, message: f.path, filesDone: index, filesTotal: groups.count, itemDone: Double(at) / Double(max(f.size, 1))))
                }
            }
        }

        // 2. Download missing pieces, joining neighbours into ranges, then the videos.
        let videos = groups.filter { $0[0].encrypted && !fm.fileExists(atPath: staged($0[0]).path) }
        let total = missing.values.reduce(Int64(0)) { $0 + Int64($1.chunk.stored) } + videos.reduce(Int64(0)) { $0 + m.assets[$1[0].asset!].size }
        var done: Int64 = 0
        let names = Dictionary(groups.map { (staged($0[0]), $0[0].path) }, uniquingKeysWith: { a, _ in a })
        var wanted: [URL: Int64] = [:], got: [URL: Int64] = [:]
        for n in missing.values { for (u, _) in n.targets { wanted[u, default: 0] += Int64(n.chunk.stored) } }
        func dl(_ what: String, _ extra: Int64 = 0, _ item: Double = 0) {
            report(UpdateProgress(phase: .downloading, message: what, bytesDone: done + extra, bytesTotal: total, filesTotal: plan.toInstall.count, itemDone: item))
        }

        var byAsset: [Int: [Need]] = [:]
        for h in missingOrder { let n = missing[h]!; byAsset[n.chunk.asset, default: []].append(n) }
        for assetIndex in byAsset.keys.sorted() {
            let asset = m.assets[assetIndex]
            let list = byAsset[assetIndex]!.sorted { $0.chunk.offset < $1.chunk.offset }
            var writers: [URL: FileHandle] = [:]
            defer { writers.values.forEach { try? $0.close() } }
            var i = 0
            while i < list.count {
                try Task.checkCancellation()
                let start = list[i].chunk.offset
                var end = start + Int64(list[i].chunk.stored), j = i + 1
                while j < list.count, list[j].chunk.offset - end <= Self.rangeGap, list[j].chunk.offset + Int64(list[j].chunk.stored) - start <= Self.rangeMax {
                    end = max(end, list[j].chunk.offset + Int64(list[j].chunk.stored)); j += 1
                }
                let data = try await fetchRange(m, asset, start, Int(end - start), Array(list[i..<j]))
                var filling: URL?
                for n in list[i..<j] {
                    let bytes = try piece(data, start, n.chunk)
                    for (url, offset) in n.targets {
                        if writers[url] == nil { writers[url] = try FileHandle(forWritingTo: url) }
                        try writers[url]!.seek(toOffset: UInt64(offset))
                        try writers[url]!.write(contentsOf: bytes)
                        got[url, default: 0] += Int64(n.chunk.stored)
                        filling = url
                    }
                    done += Int64(n.chunk.stored)
                }
                if let f = filling { dl(names[f] ?? f.lastPathComponent, 0, Double(got[f]!) / Double(max(wanted[f]!, 1))) }
                i = j
            }
        }

        for g in videos {
            let f = g[0], asset = m.assets[f.asset!]
            guard let movieKey else { throw FP82Error.message("This release has encrypted files but no key is available.") }
            let part = tmpDir.appendingPathComponent(asset.name + ".part")
            try await download(m, asset, to: part) { b in dl(f.path, b, Double(b) / Double(max(asset.size, 1))) }
            done += asset.size
            let decrypting = staged(f).appendingPathExtension("dec")
            try AssetCrypto.decrypt(input: part, output: decrypting, masterKey: movieKey)   // throws on tamper or wrong key
            try replace(decrypting, staged(f))
            try? fm.removeItem(at: part)
        }

        // 3. Verify every staged file before touching the install.
        for (index, g) in groups.enumerated() {
            let f = g[0]
            report(UpdateProgress(phase: .finalizing, message: f.path, bytesDone: done, bytesTotal: total, filesDone: index, filesTotal: groups.count))
            let sha = try FileHash.sha256(staged(f)) { b in
                self.report(UpdateProgress(phase: .finalizing, message: f.path, bytesDone: done, bytesTotal: total, filesDone: index, filesTotal: groups.count, itemDone: f.size == 0 ? 1 : Double(b) / Double(f.size)))
            }
            if sha != f.sha256 {
                try? fm.removeItem(at: staged(f))
                throw FP82Error.corrupt("\(f.path) failed verification. Try again.")
            }
        }

        // 4. Swap in. From here on we don't cancel.
        for g in groups {
            let src = staged(g[0])
            for (i, f) in g.enumerated() {
                let dest = try local(f.path)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if i < g.count - 1 { try? fm.removeItem(at: dest); try fm.copyItem(at: src, to: dest) } else { try replace(src, dest) }
                try fm.setAttributes([.posixPermissions: Self.executable(f) ? 0o755 : 0o644], ofItemAtPath: dest.path)
                if let a = attrs(dest) { state.files[f.path] = .init(size: a.size, mtime: a.mtime, sha256: f.sha256) }
            }
        }
        for p in plan.toDelete {
            let url = try local(p)
            try? fm.removeItem(at: url)
            state.files[p] = nil
            pruneEmptyDirs(url.deletingLastPathComponent())
        }
        state.version = m.version
        try writeAtomic(installedPath, m.encoded())
        try saveState()
        try? fm.removeItem(at: tmpDir)
        report(UpdateProgress(phase: .done, message: "Up to date (\(m.version))", bytesDone: total, bytesTotal: total, filesDone: plan.toInstall.count, filesTotal: plan.toInstall.count))
    }

    /// The manifest says which files are executable; older manifests without it fall back to the usual Mac places.
    static func executable(_ f: FileEntry) -> Bool {
        if let e = f.exec { return e }
        return f.path.contains("/Contents/MacOS/") || f.path.hasSuffix(".dylib") || f.path.hasSuffix(".sh")
    }

    /// rename(2): replaces the destination atomically.
    func replace(_ src: URL, _ dst: URL) throws {
        guard rename(src.path, dst.path) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: dst.path]) }
    }

    func readAt(_ h: FileHandle, _ offset: Int64, _ count: Int) throws -> Data? {
        try h.seek(toOffset: UInt64(offset))
        let d = try h.read(upToCount: count) ?? Data()
        return d.count == count ? d : nil
    }

    func piece(_ range: Data, _ rangeStart: Int64, _ c: ChunkRef) throws -> Data {
        let from = range.startIndex + Int(c.offset - rangeStart)
        let stored = range.subdata(in: from..<from + c.stored)
        let bytes = c.stored < c.length ? try Pieces.decompress(stored, length: c.length) : stored
        guard Pieces.hash(bytes) == c.hash else { throw FP82Error.corrupt("A downloaded piece is corrupt. Try again.") }
        return bytes
    }

    static func retryable(_ e: Error) -> Bool { e is URLError || (e as? FP82Error).map { if case .corrupt = $0 { return true } else { return false } } ?? false }

    /// Downloads one byte range of an asset and checks every wanted piece in it.
    func fetchRange(_ m: Manifest, _ a: AssetRef, _ start: Int64, _ length: Int, _ pieces: [Need]) async throws -> Data {
        var attempt = 1
        while true {
            do {
                let data = try await source.read(m, a, offset: start, length: length)
                for p in pieces { _ = try piece(data, start, p.chunk) }
                return data
            } catch where attempt < Self.attempts && Self.retryable(error) {
                try await Task.sleep(nanoseconds: UInt64(2 * attempt) * 1_000_000_000)
                attempt += 1
            }
        }
    }

    /// Downloads a whole asset in 16 MB ranges, resuming a partial file, and verifies its hash.
    public func download(_ m: Manifest, _ a: AssetRef, to part: URL, onBytes: (Int64) -> Void) async throws {
        try fm.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        var attempt = 1
        while true {
            do {
                if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
                var have = attrs(part)?.size ?? 0
                if have > a.size { try? fm.removeItem(at: part); fm.createFile(atPath: part.path, contents: nil); have = 0 }
                let h = try FileHandle(forWritingTo: part)
                defer { try? h.close() }
                try h.seekToEnd()
                while have < a.size {
                    try Task.checkCancellation()
                    let n = Int(min(Self.rangeMax, a.size - have))
                    let d = try await source.read(m, a, offset: have, length: n)
                    try h.write(contentsOf: d)
                    have += Int64(d.count)
                    onBytes(have)
                }
                guard try FileHash.sha256(part) == a.sha256 else {
                    try? fm.removeItem(at: part)
                    throw FP82Error.corrupt("Download of \(a.name) is corrupt. Try again.")
                }
                return
            } catch where attempt < Self.attempts && Self.retryable(error) {
                try await Task.sleep(nanoseconds: UInt64(2 * attempt) * 1_000_000_000)    // resume from the .part file
                attempt += 1
            }
        }
    }

    func pruneEmptyDirs(_ dir: URL) {
        var d = dir.standardizedFileURL
        while d.path.count > root.path.count, let items = try? fm.contentsOfDirectory(atPath: d.path), items.isEmpty {
            try? fm.removeItem(at: d)
            d = d.deletingLastPathComponent()
        }
    }
}
