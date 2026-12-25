import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// ZIP archives written and read through file handles, so backups of any size (audio included) never
/// have to fit in memory. Entries are stored (audio is already compressed); ZIP64 records are used
/// when an entry, the archive or the entry count passes the classic ZIP limits. Readable by Files,
/// macOS Archive Utility, `unzip` and other standard tools.
public enum StreamingZip {
    static let chunk = 1 << 20

    public struct Entry: Equatable, Sendable {
        public let name: String
        public let size: UInt64
        public let crc32: UInt32
        public let method: UInt16
        let localHeaderOffset: UInt64
    }

    /// Incremental CRC-32 and SHA-256 of a byte stream.
    public struct Digest {
        private var crc: UInt32 = 0xFFFF_FFFF
        #if canImport(CryptoKit)
        private var sha = CryptoKit.SHA256()
        #else
        private var sha = SHA256.Hasher()
        #endif
        public init() {}
        public mutating func update(_ d: Data) {
            d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                var c = crc
                for b in p { c = CRC32.table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
                crc = c
            }
            #if canImport(CryptoKit)
            sha.update(data: d)
            #else
            sha.update([UInt8](d))
            #endif
        }
        public var crc32: UInt32 { crc ^ 0xFFFF_FFFF }
        public mutating func sha256Hex() -> String {
            #if canImport(CryptoKit)
            return sha.finalize().map { String(format: "%02x", $0) }.joined()
            #else
            return sha.finalize().map { String(format: "%02x", $0) }.joined()
            #endif
        }
    }

    // MARK: writing

    public final class Writer {
        private let handle: FileHandle
        private var offset: UInt64 = 0
        private var central = Data()
        private var count = 0
        public private(set) var written: [String: (size: UInt64, sha256: String)] = [:]

        public init(url: URL) throws {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
        }

        private func write(_ d: Data) { handle.write(d); offset += UInt64(d.count) }

        /// Adds a file's bytes; `progress` gets the bytes copied so far. Returns the SHA-256 (hex).
        @discardableResult
        public func add(_ name: String, file: URL, isCancelled: () -> Bool = { false }, progress: (UInt64) -> Void = { _ in }) throws -> String {
            let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value ?? 0
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            return try add(name, size: size, isCancelled: isCancelled, progress: progress) { input.readData(ofLength: StreamingZip.chunk) }
        }

        @discardableResult
        public func add(_ name: String, data: Data) throws -> String {
            var sent = false
            return try add(name, size: UInt64(data.count)) { if sent { return Data() }; sent = true; return data }
        }

        private func add(_ name: String, size: UInt64, isCancelled: () -> Bool = { false }, progress: (UInt64) -> Void = { _ in }, next: () -> Data) throws -> String {
            let nameBytes = Data(name.utf8)
            let zip64 = size >= 0xFFFF_FFFF
            let local = offset
            var h = Data()
            h.le32(0x0403_4B50); h.le16(zip64 ? 45 : 20); h.le16(0x0808) // data descriptor + UTF-8 names
            h.le16(0); h.le16(0); h.le16(0x21)                              // stored, time 00:00:00, date 1980-01-01
            h.le32(0); h.le32(zip64 ? 0xFFFF_FFFF : 0); h.le32(zip64 ? 0xFFFF_FFFF : 0)
            h.le16(UInt16(nameBytes.count)); h.le16(zip64 ? 20 : 0)
            h.append(nameBytes)
            if zip64 { h.le16(1); h.le16(16); h.le64(0); h.le64(0) }
            write(h)
            var digest = Digest(), copied: UInt64 = 0
            while true {
                if isCancelled() { throw CocoaError(.userCancelled) }
                let d = next()
                if d.isEmpty { break }
                digest.update(d); write(d); copied += UInt64(d.count)
                progress(copied)
            }
            guard copied == size else { throw ZipError.corrupt("\(name) changed while it was being backed up") }
            let crc = digest.crc32
            var dd = Data()
            dd.le32(0x0807_4B50); dd.le32(crc)
            if zip64 { dd.le64(size); dd.le64(size) } else { dd.le32(UInt32(size)); dd.le32(UInt32(size)) }
            write(dd)
            // central directory record
            let needOffset64 = local >= 0xFFFF_FFFF
            var extra = Data()
            if zip64 || needOffset64 {
                var body = Data()
                if zip64 { body.le64(size); body.le64(size) }
                if needOffset64 { body.le64(local) }
                extra.le16(1); extra.le16(UInt16(body.count)); extra.append(body)
            }
            var c = Data()
            c.le32(0x0201_4B50); c.le16(0x031E); c.le16(zip64 || needOffset64 ? 45 : 20); c.le16(0x0808)
            c.le16(0); c.le16(0); c.le16(0x21); c.le32(crc)
            c.le32(zip64 ? 0xFFFF_FFFF : UInt32(size)); c.le32(zip64 ? 0xFFFF_FFFF : UInt32(size))
            c.le16(UInt16(nameBytes.count)); c.le16(UInt16(extra.count)); c.le16(0); c.le16(0); c.le16(0)
            c.le32(0o100644 << 16); c.le32(needOffset64 ? 0xFFFF_FFFF : UInt32(local))
            c.append(nameBytes); c.append(extra)
            central.append(c); count += 1
            let hex = digest.sha256Hex()
            written[name] = (size, hex)
            return hex
        }

        public func finish() throws {
            let cdStart = offset
            write(central)
            let cdSize = UInt64(central.count)
            let need64 = count >= 0xFFFF || cdStart >= 0xFFFF_FFFF || cdSize >= 0xFFFF_FFFF
            if need64 {
                let eocd64 = offset
                var z = Data()
                z.le32(0x0606_4B50); z.le64(44); z.le16(45); z.le16(45); z.le32(0); z.le32(0)
                z.le64(UInt64(count)); z.le64(UInt64(count)); z.le64(cdSize); z.le64(cdStart)
                z.le32(0x0706_4B50); z.le32(0); z.le64(eocd64); z.le32(1)
                write(z)
            }
            var e = Data()
            e.le32(0x0605_4B50); e.le16(0); e.le16(0)
            e.le16(need64 ? 0xFFFF : UInt16(count)); e.le16(need64 ? 0xFFFF : UInt16(count))
            e.le32(need64 ? 0xFFFF_FFFF : UInt32(cdSize)); e.le32(need64 ? 0xFFFF_FFFF : UInt32(cdStart)); e.le16(0)
            write(e)
            try handle.synchronize()
            try handle.close()
        }
    }

    // MARK: reading

    public final class Reader {
        private let handle: FileHandle
        public let entries: [String: Entry]
        public let order: [String]

        public init(url: URL) throws {
            handle = try FileHandle(forReadingFrom: url)
            let length = try handle.seekToEnd()
            guard length >= 22 else { throw ZipError.corrupt("too short to be a ZIP archive") }
            let tailLen = min(length, 65_557)
            try handle.seek(toOffset: length - tailLen)
            let tail = [UInt8](handle.readData(ofLength: Int(tailLen)))
            guard let e = stride(from: tail.count - 22, through: 0, by: -1).first(where: { tail.u32($0) == 0x0605_4B50 }) else {
                throw ZipError.corrupt("no end-of-archive record")
            }
            var total = UInt64(tail.u16(e + 10)), cdSize = UInt64(tail.u32(e + 12)), cdStart = UInt64(tail.u32(e + 16))
            if e >= 20, tail.u32(e - 20) == 0x0706_4B50 {
                let at = tail.u64(e - 12)
                try handle.seek(toOffset: at)
                let z = [UInt8](handle.readData(ofLength: 56))
                guard z.count == 56, z.u32(0) == 0x0606_4B50 else { throw ZipError.corrupt("bad ZIP64 end record") }
                total = z.u64(32); cdSize = z.u64(40); cdStart = z.u64(48)
            }
            guard cdStart + cdSize <= length, cdSize < 512 << 20 else { throw ZipError.corrupt("central directory out of range") }
            try handle.seek(toOffset: cdStart)
            let cd = [UInt8](handle.readData(ofLength: Int(cdSize)))
            var p = 0, list: [String: Entry] = [:], order: [String] = []
            for _ in 0..<total {
                guard p + 46 <= cd.count, cd.u32(p) == 0x0201_4B50 else { throw ZipError.corrupt("bad central directory") }
                let method = cd.u16(p + 10), crc = cd.u32(p + 16)
                var comp = UInt64(cd.u32(p + 20)), size = UInt64(cd.u32(p + 24))
                let n = Int(cd.u16(p + 28)), x = Int(cd.u16(p + 30)), k = Int(cd.u16(p + 32))
                var local = UInt64(cd.u32(p + 42))
                guard p + 46 + n + x + k <= cd.count else { throw ZipError.corrupt("bad central directory") }
                let name = String(decoding: cd[(p + 46)..<(p + 46 + n)], as: UTF8.self)
                var q = p + 46 + n
                let xEnd = q + x
                while q + 4 <= xEnd {
                    let id = cd.u16(q), len = Int(cd.u16(q + 2))
                    if id == 1 {
                        var r = q + 4
                        if size == 0xFFFF_FFFF { size = cd.u64(r); r += 8 }
                        if comp == 0xFFFF_FFFF { comp = cd.u64(r); r += 8 }
                        if local == 0xFFFF_FFFF { local = cd.u64(r) }
                    }
                    q += 4 + len
                }
                guard name.isEmpty == false, !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else {
                    throw ZipError.corrupt("unsafe entry name \(name)")
                }
                if method == 0, comp != size { throw ZipError.corrupt("\(name): size mismatch") }
                list[name] = Entry(name: name, size: size, crc32: crc, method: method, localHeaderOffset: local)
                order.append(name)
                p += 46 + n + x + k
            }
            entries = list; self.order = order
        }

        deinit { try? handle.close() }

        private func dataStart(_ e: Entry) throws -> UInt64 {
            try handle.seek(toOffset: e.localHeaderOffset)
            let h = [UInt8](handle.readData(ofLength: 30))
            guard h.count == 30, h.u32(0) == 0x0403_4B50 else { throw ZipError.corrupt("\(e.name): bad local header") }
            return e.localHeaderOffset + 30 + UInt64(h.u16(26)) + UInt64(h.u16(28))
        }

        /// Copies an entry to `dest`, checking its CRC-32. Returns its SHA-256 (hex).
        @discardableResult
        public func extract(_ name: String, to dest: URL, isCancelled: () -> Bool = { false }, progress: (UInt64) -> Void = { _ in }) throws -> String {
            guard let e = entries[name] else { throw ZipError.corrupt("\(name) is missing") }
            guard e.method == 0 else { throw ZipError.corrupt("\(name) uses a compression method Seemless backups do not use") }
            try handle.seek(toOffset: try dataStart(e))
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let out = try FileHandle(forWritingTo: dest)
            defer { try? out.close() }
            var left = e.size, digest = Digest()
            while left > 0 {
                if isCancelled() { throw CocoaError(.userCancelled) }
                let d = handle.readData(ofLength: Int(min(UInt64(StreamingZip.chunk), left)))
                guard !d.isEmpty else { throw ZipError.corrupt("\(name) is truncated") }
                digest.update(d); out.write(d); left -= UInt64(d.count)
                progress(e.size - left)
            }
            guard digest.crc32 == e.crc32 else { throw ZipError.corrupt("\(name) is damaged (CRC mismatch)") }
            return digest.sha256Hex()
        }

        /// A small entry's bytes (manifest, JSON), CRC-checked.
        public func data(_ name: String, limit: UInt64 = 256 << 20) throws -> Data {
            guard let e = entries[name] else { throw ZipError.corrupt("\(name) is missing") }
            guard e.method == 0, e.size <= limit else { throw ZipError.corrupt("\(name) cannot be read") }
            try handle.seek(toOffset: try dataStart(e))
            let d = handle.readData(ofLength: Int(e.size))
            guard UInt64(d.count) == e.size, CRC32.checksum(d) == e.crc32 else { throw ZipError.corrupt("\(name) is damaged") }
            return d
        }

        public func sha256(_ name: String) throws -> String {
            guard let e = entries[name] else { throw ZipError.corrupt("\(name) is missing") }
            try handle.seek(toOffset: try dataStart(e))
            var left = e.size, digest = Digest()
            while left > 0 {
                let d = handle.readData(ofLength: Int(min(UInt64(StreamingZip.chunk), left)))
                guard !d.isEmpty else { throw ZipError.corrupt("\(name) is truncated") }
                digest.update(d); left -= UInt64(d.count)
            }
            return digest.sha256Hex()
        }
    }
}

extension Data {
    mutating func le16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func le32(_ v: UInt32) { for i in 0..<4 { append(UInt8(v >> (8 * UInt32(i)) & 0xFF)) } }
    mutating func le64(_ v: UInt64) { for i in 0..<8 { append(UInt8(v >> (8 * UInt64(i)) & 0xFF)) } }
}

extension Array where Element == UInt8 {
    func u16(_ p: Int) -> UInt16 { UInt16(self[p]) | UInt16(self[p + 1]) << 8 }
    func u32(_ p: Int) -> UInt32 { UInt32(self[p]) | UInt32(self[p + 1]) << 8 | UInt32(self[p + 2]) << 16 | UInt32(self[p + 3]) << 24 }
    func u64(_ p: Int) -> UInt64 { UInt64(u32(p)) | UInt64(u32(p + 4)) << 32 }
}
