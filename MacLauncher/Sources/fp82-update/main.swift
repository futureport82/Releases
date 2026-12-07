import FP82Kit
import Foundation

// Command-line updater, mainly for testing the launcher's update logic.
//   fp82-update --install <dir> (--dir <builder output> --tag <tag> | [--repo owner/name] [--tag <release tag>]) [--key movie.key] [--repair] [--plan]
//   fp82-update selftest --key movie.key --file <any file>     (encrypt/decrypt round trip, tamper and truncation)

let args = Array(CommandLine.arguments.dropFirst())
func arg(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func loadKey(_ path: String) throws -> Data {
    guard let k = Data(base64Encoded: try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)), k.count == 32
    else { throw FP82Error.message("The movie key must be 32 bytes, base64.") }
    return k
}

do {
    if args.first == "selftest" {
        let key = try loadKey(arg("--key")!), file = URL(fileURLWithPath: arg("--file")!)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp); try? FileManager.default.removeItem(at: tmp.appendingPathExtension("dec")) }
        try AssetCrypto.encrypt(input: file, output: tmp, masterKey: key)
        try AssetCrypto.decrypt(input: tmp, output: tmp.appendingPathExtension("dec"), masterKey: key)
        let ok = try FileHash.sha256(file) == FileHash.sha256(tmp.appendingPathExtension("dec"))
        print("round-trip \(ok ? "OK" : "FAILED")")
        var bytes = try Data(contentsOf: tmp)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: tmp)
        let tamperOK = (try? AssetCrypto.decrypt(input: tmp, output: tmp.appendingPathExtension("dec"), masterKey: key)) == nil
        print(tamperOK ? "tamper test OK (rejected)" : "tamper test FAILED")
        try bytes.prefix(bytes.count - 5).write(to: tmp)
        let truncOK = (try? AssetCrypto.decrypt(input: tmp, output: tmp.appendingPathExtension("dec"), masterKey: key)) == nil
        print(truncOK ? "truncation test OK (rejected)" : "truncation test FAILED")
        exit(ok && tamperOK && truncOK ? 0 : 1)
    }

    guard let install = arg("--install") else {
        print("usage: fp82-update --install <dir> (--dir <builder output> --tag <tag> | [--repo owner/name] [--tag <release tag>]) [--key movie.key] [--repair] [--plan]")
        exit(2)
    }
    let source: ReleaseSource = arg("--dir").map { DirectorySource(root: URL(fileURLWithPath: $0), tag: arg("--tag")!) }
        ?? GitHubSource(repo: arg("--repo") ?? "futureport82/Releases", tag: arg("--tag"))
    let updater = Updater(installDir: URL(fileURLWithPath: install), source: source, movieKey: try arg("--key").map(loadKey))
    var last = Date.distantPast, lastPhase: UpdatePhase?
    updater.progress = { p in
        guard p.phase != lastPhase || Date().timeIntervalSince(last) > 1 || p.phase == .done else { return }
        last = Date(); lastPhase = p.phase
        let bytes = p.bytesTotal > 0 ? String(format: " %.1f/%.1f MB", Double(p.bytesDone) / 1048576, Double(p.bytesTotal) / 1048576) : ""
        let files = p.filesTotal > 0 ? " [\(p.filesDone + 1)/\(p.filesTotal)]" : ""
        print("\(p.phase)\(files)\(bytes) \(p.message)")
    }
    let started = Date()
    let plan = try await updater.plan(repair: args.contains("--repair"))
    print("Release \(plan.manifest.version): \(plan.toInstall.count) files to install, \(plan.toDelete.count) to delete, "
          + String(format: "%.1f MB to download", Double(plan.downloadBytes) / 1048576) + (plan.fullReinstall ? ", full reinstall" : ""))
    if args.contains("--plan") || (plan.upToDate && updater.installedVersion == plan.manifest.version) { exit(0) }
    try await updater.apply(plan)
    print(String(format: "Done in %.0f s. Installed app: %@", Date().timeIntervalSince(started), updater.installedApp?.path ?? "none"))
} catch {
    FileHandle.standardError.write(Data("ERROR: \(error.localizedDescription)\n".utf8))
    exit(1)
}
