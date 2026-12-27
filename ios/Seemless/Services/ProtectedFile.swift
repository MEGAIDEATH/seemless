import Foundation
import CryptoKit
import CommonCrypto

/// A profile export protected with a password: AES-256-GCM in chunks (so a library of any size is encrypted
/// without holding it in memory), with the key derived from the password by PBKDF2-HMAC-SHA256.
///
/// Layout: magic (12 bytes) · rounds (UInt32) · salt (16) · then per chunk: length (UInt32) · nonce, ciphertext
/// and tag. Every chunk is bound to the header, its number and whether it is the last one, so chunks cannot be
/// changed, reordered or cut off unnoticed. The password is never stored; without it the file is lost.
enum ProtectedFile {
    static let magic = Data("SEEMLESSENC1".utf8)
    static let fileExtension = "seemlessprofile"
    static let defaultRounds: UInt32 = 600_000
    private static let chunk = 1 << 20

    struct PasswordNeeded: Error {}
    struct Problem: LocalizedError { let errorDescription: String? }
    static let wrong = Problem(errorDescription: "The password is not right, or the file is damaged.")

    static func isProtected(_ u: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: u) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: magic.count)) == magic
    }

    static func protect(_ source: URL, to target: URL, password: String, rounds: UInt32 = defaultRounds, isCancelled: () -> Bool = { false }) throws {
        var salt = Data(count: 16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else { throw Problem(errorDescription: "The file could not be protected.") }
        let header = magic + bytes(rounds) + salt
        let key = try derive(password, salt, rounds)
        let part = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).partial")
        let fm = FileManager.default
        try? fm.removeItem(at: part)
        guard fm.createFile(atPath: part.path, contents: header) else { throw CocoaError(.fileWriteUnknown) }
        var ok = false
        defer { if !ok { try? fm.removeItem(at: part) } }
        let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: part)
        defer { try? input.close(); try? output.close() }
        try output.seekToEnd()
        var next = try input.read(upToCount: chunk) ?? Data(), index: UInt32 = 0, last = false
        repeat {
            if isCancelled() { throw CocoaError(.userCancelled) }
            try autoreleasepool {
                let now = next
                next = try input.read(upToCount: chunk) ?? Data()
                last = next.isEmpty
                guard let sealed = try AES.GCM.seal(now, using: key, authenticating: header + bytes(index) + Data([last ? 1 : 0])).combined else { throw wrong }
                try output.write(contentsOf: bytes(UInt32(sealed.count)) + sealed)
            }
            index += 1
        } while !last
        try output.synchronize()
        try? fm.removeItem(at: target)
        try fm.moveItem(at: part, to: target)
        ok = true
    }

    static func open(_ source: URL, to target: URL, password: String, isCancelled: () -> Bool = { false }) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let head = try input.read(upToCount: magic.count + 20) ?? Data()
        guard head.count == magic.count + 20, head.prefix(magic.count) == magic else { throw wrong }
        let rounds = number(head.dropFirst(magic.count).prefix(4))
        guard (1...10_000_000).contains(rounds) else { throw wrong }
        let key = try derive(password, Data(head.suffix(16)), rounds)
        let fm = FileManager.default
        try? fm.removeItem(at: target)
        guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        var ok = false
        defer { if !ok { try? fm.removeItem(at: target) } }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var index: UInt32 = 0, length = try input.read(upToCount: 4) ?? Data()
        guard length.count == 4 else { throw wrong }
        while length.count == 4 {
            if isCancelled() { throw CocoaError(.userCancelled) }
            try autoreleasepool {
                let n = Int(number(length))
                guard n >= 28, n <= chunk + 28, let sealed = try input.read(upToCount: n), sealed.count == n else { throw wrong }
                length = try input.read(upToCount: 4) ?? Data()
                guard length.isEmpty || length.count == 4 else { throw wrong }
                do {
                    let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key, authenticating: head + bytes(index) + Data([length.isEmpty ? 1 : 0]))
                    try output.write(contentsOf: plain)
                } catch is CryptoKitError { throw wrong }
            }
            index += 1
        }
        ok = true
    }

    private static func bytes(_ n: UInt32) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
    private static func number(_ d: Data) -> UInt32 { d.reversed().reduce(0) { $0 << 8 | UInt32($1) } }
    private static func derive(_ password: String, _ salt: Data, _ rounds: UInt32) throws -> SymmetricKey {
        let pass = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        var out = [UInt8](repeating: 0, count: 32)
        let r = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass, pass.count, Array(salt), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &out, out.count)
        guard r == kCCSuccess else { throw Problem(errorDescription: "The password could not be used.") }
        return SymmetricKey(data: out)
    }
}
