import Compression
import CryptoKit
import Foundation

/// Swift copy of FP82.Release.Core/AssetCrypto.cs. Format: "FP82ENC1" | salt[16] | chunkSize u32 LE |
/// { AES-256-GCM(ciphertext) || tag[16] } per chunk. Per-file key = HKDF-SHA256(masterKey, salt, info "FP82ENC1");
/// nonce = 4 zero bytes + chunk index (u64 big-endian); AAD = 1 byte "is final chunk".
public enum AssetCrypto {
    static let magic = Data("FP82ENC1".utf8)
    static let tagSize = 16, saltSize = 16, headerSize = 8 + 16 + 4

    static func fileKey(_ master: Data, _ salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: master), salt: salt, info: magic, outputByteCount: 32)
    }

    static func nonce(_ index: UInt64) throws -> AES.GCM.Nonce {
        var n = [UInt8](repeating: 0, count: 12)
        withUnsafeBytes(of: index.bigEndian) { for i in 0..<8 { n[4 + i] = $0[i] } }
        return try AES.GCM.Nonce(data: n)
    }

    /// Decrypts a file. Throws on a wrong key, tampering or truncation.
    public static func decrypt(input: URL, output: URL, masterKey: Data) throws {
        let inH = try FileHandle(forReadingFrom: input)
        defer { try? inH.close() }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let outH = try FileHandle(forWritingTo: output)
        defer { try? outH.close() }

        let head = [UInt8](try inH.read(upToCount: headerSize) ?? Data())
        guard head.count == headerSize, Data(head[0..<8]) == magic else { throw FP82Error.corrupt("A video file isn't in the expected format.") }
        let salt = Data(head[8..<24])
        let chunkSize = Int(UInt32(head[24]) | UInt32(head[25]) << 8 | UInt32(head[26]) << 16 | UInt32(head[27]) << 24)
        guard chunkSize > 0, chunkSize <= 64 << 20 else { throw FP82Error.corrupt("A video file has a bad header.") }
        let key = fileKey(masterKey, salt)
        let full = chunkSize + tagSize

        var buf = try inH.read(upToCount: full) ?? Data()
        var index: UInt64 = 0
        while true {
            try Task.checkCancellation()
            guard buf.count >= tagSize else { throw FP82Error.corrupt("A video file is incomplete.") }
            let next = buf.count == full ? (try inH.read(upToCount: full) ?? Data()) : Data()
            let final = next.isEmpty
            let bytes = [UInt8](buf), clen = bytes.count - tagSize
            let box = try AES.GCM.SealedBox(nonce: nonce(index), ciphertext: bytes[0..<clen], tag: bytes[clen...])
            try outH.write(contentsOf: AES.GCM.open(box, using: key, authenticating: Data([final ? 1 : 0])))
            index += 1
            if final { break }
            buf = next
        }
    }

    /// Encrypts a file the same way the release builder does (used by fp82-update selftest).
    public static func encrypt(input: URL, output: URL, masterKey: Data, chunkSize: Int = 4 << 20) throws {
        let inH = try FileHandle(forReadingFrom: input)
        defer { try? inH.close() }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let outH = try FileHandle(forWritingTo: output)
        defer { try? outH.close() }
        var salt = Data(count: saltSize)
        salt.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, saltSize, $0.baseAddress!) }
        let cs = UInt32(chunkSize)
        try outH.write(contentsOf: magic + salt + Data([UInt8(cs & 0xFF), UInt8(cs >> 8 & 0xFF), UInt8(cs >> 16 & 0xFF), UInt8(cs >> 24)]))
        let key = fileKey(masterKey, salt)
        var buf = try inH.read(upToCount: chunkSize) ?? Data()
        var index: UInt64 = 0
        while true {
            let next = buf.count == chunkSize ? (try inH.read(upToCount: chunkSize) ?? Data()) : Data()
            let final = next.isEmpty
            let box = try AES.GCM.seal(buf, using: key, nonce: nonce(index), authenticating: Data([final ? 1 : 0]))
            try outH.write(contentsOf: box.ciphertext + box.tag)
            index += 1
            if final { break }
            buf = next
        }
    }
}

public enum Pieces {
    /// Same as Chunker.Hash: the first 16 bytes of SHA-256, lowercase hex.
    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Brotli, as written by the builder (.NET BrotliEncoder).
    public static func decompress(_ data: Data, length: Int) throws -> Data {
        var out = Data(count: length)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, length,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_BROTLI)
            }
        }
        guard n == length else { throw FP82Error.corrupt("A downloaded piece is corrupt.") }
        return out
    }
}

public enum FileHash {
    /// SHA-256 of a file, lowercase hex. Reports bytes read every 16 MB.
    public static func sha256(_ url: URL, onBytes: ((Int64) -> Void)? = nil) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        var at: Int64 = 0, reported: Int64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = try autoreleasepool { try h.read(upToCount: 4 << 20) } ?? Data()
            if chunk.isEmpty { break }
            sha.update(data: chunk)
            at += Int64(chunk.count)
            if let onBytes, at - reported >= 16 << 20 { reported = at; onBytes(at) }
        }
        onBytes?(at)
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
