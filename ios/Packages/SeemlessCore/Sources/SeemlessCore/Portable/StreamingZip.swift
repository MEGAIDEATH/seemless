import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Compression)
import Compression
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
        /// Its bytes in the archive (the same as `size` when it is not compressed).
        public let packedSize: UInt64
        /// Password-protected.
        public let encrypted: Bool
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

        /// `foreign`: an archive any other program may have made. Entries whose names point outside the archive are
        /// left out there; in Seemless's own files they are an error.
        public init(url: URL, foreign: Bool = false) throws {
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
            guard cdStart <= length, cdSize <= length - cdStart, cdSize < 512 << 20 else { throw ZipError.corrupt("central directory out of range") }
            try handle.seek(toOffset: cdStart)
            let cd = [UInt8](handle.readData(ofLength: Int(cdSize)))
            var p = 0, list: [String: Entry] = [:], order: [String] = []
            for _ in 0..<total {
                guard p + 46 <= cd.count, cd.u32(p) == 0x0201_4B50 else { throw ZipError.corrupt("bad central directory") }
                let flags = cd.u16(p + 8), method = cd.u16(p + 10), crc = cd.u32(p + 16)
                var comp = UInt64(cd.u32(p + 20)), size = UInt64(cd.u32(p + 24))
                let n = Int(cd.u16(p + 28)), x = Int(cd.u16(p + 30)), k = Int(cd.u16(p + 32))
                var local = UInt64(cd.u32(p + 42))
                guard p + 46 + n + x + k <= cd.count else { throw ZipError.corrupt("bad central directory") }
                let name = ZipNames.decode(cd[(p + 46)..<(p + 46 + n)], utf8: flags & 0x800 != 0)
                var q = p + 46 + n
                let xEnd = q + x
                while q + 4 <= xEnd {
                    let id = cd.u16(q), len = Int(cd.u16(q + 2))
                    if id == 1 {
                        var r = q + 4
                        let end = min(r + len, xEnd)
                        func next() throws -> UInt64 {
                            guard r + 8 <= end else { throw ZipError.corrupt("bad ZIP64 record") }
                            defer { r += 8 }
                            return cd.u64(r)
                        }
                        if size == 0xFFFF_FFFF { size = try next() }
                        if comp == 0xFFFF_FFFF { comp = try next() }
                        if local == 0xFFFF_FFFF { local = try next() }
                    }
                    q += 4 + len
                }
                guard name.isEmpty == false, !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else {
                    if foreign { p += 46 + n + x + k; continue }
                    throw ZipError.corrupt("unsafe entry name \(name)")
                }
                let encrypted = flags & 1 != 0
                if method == 0, comp != size, !(foreign && encrypted) { throw ZipError.corrupt("\(name): size mismatch") }
                if list.updateValue(Entry(name: name, size: size, crc32: crc, method: method, packedSize: comp, encrypted: encrypted, localHeaderOffset: local), forKey: name) == nil || !foreign { order.append(name) }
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

        /// Copies an entry of an archive made by any program to `dest`: stored or compressed (Windows compresses
        /// music, too), in pieces, never more than the archive says it holds, with its CRC-32 checked.
        public func unpack(_ e: Entry, to dest: URL, isCancelled: () -> Bool = { false }) throws {
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let out = try FileHandle(forWritingTo: dest)
            defer { try? out.close() }
            try unpack(e, isCancelled: isCancelled) { try out.write(contentsOf: $0) }
        }

        /// A small entry of any archive (a cover, a lyrics file).
        public func unpackedData(_ e: Entry, limit: UInt64) throws -> Data {
            guard e.size <= limit else { throw ZipError.unsupported("\(e.name) is too large") }
            var d = Data()
            try unpack(e) { d.append($0) }
            return d
        }

        private func unpack(_ e: Entry, isCancelled: () -> Bool = { false }, emit: (Data) throws -> Void) throws {
            guard !e.encrypted else { throw ZipError.unsupported("a password") }
            try handle.seek(toOffset: try dataStart(e))
            var crc: UInt32 = 0xFFFF_FFFF, made: UInt64 = 0
            func take(_ d: Data) throws {
                if isCancelled() { throw CocoaError(.userCancelled) }
                made += UInt64(d.count)
                guard made <= e.size else { throw ZipError.corrupt("\(e.name) holds more than it says") }
                d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                    CRC32.table.withUnsafeBufferPointer { t in
                        var c = crc
                        for b in p { c = t[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
                        crc = c
                    }
                }
                try emit(d)
            }
            switch e.method {
            case 0:
                var left = e.size
                while left > 0 {
                    try pooled {
                        let d = handle.readData(ofLength: Int(min(UInt64(StreamingZip.chunk), left)))
                        guard !d.isEmpty else { throw ZipError.corrupt("\(e.name) is cut off") }
                        left -= UInt64(d.count)
                        try take(d)
                    }
                }
            case 8: try inflate(e, take)
            default: throw ZipError.unsupported("compression method \(e.method)")
            }
            guard made == e.size, crc ^ 0xFFFF_FFFF == e.crc32 else { throw ZipError.corrupt("\(e.name) does not match its checksum") }
        }

        #if canImport(Compression)
        private func inflate(_ e: Entry, _ take: (Data) throws -> Void) throws {
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw ZipError.unsupported("compression") }
            defer { compression_stream_destroy(stream) }
            let size = 256 << 10
            let source = UnsafeMutablePointer<UInt8>.allocate(capacity: size), target = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            defer { source.deallocate(); target.deallocate() }
            stream.pointee.src_ptr = UnsafePointer(source); stream.pointee.src_size = 0
            var left = e.packedSize, finished = false
            while !finished {
                try pooled {
                    if stream.pointee.src_size == 0, left > 0 {
                        let d = handle.readData(ofLength: Int(min(UInt64(size), left)))
                        guard !d.isEmpty else { throw ZipError.corrupt("\(e.name) is cut off") }
                        d.copyBytes(to: source, count: d.count)
                        left -= UInt64(d.count)
                        stream.pointee.src_ptr = UnsafePointer(source); stream.pointee.src_size = d.count
                    }
                    stream.pointee.dst_ptr = target; stream.pointee.dst_size = size
                    let status = compression_stream_process(stream, left == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    let n = size - stream.pointee.dst_size
                    if n > 0 { try take(Data(bytes: target, count: n)) }
                    switch status {
                    case COMPRESSION_STATUS_END: finished = true
                    case COMPRESSION_STATUS_OK:
                        if n == 0, stream.pointee.src_size == 0, left == 0 { throw ZipError.corrupt("\(e.name) is cut off") }
                    default: throw ZipError.corrupt("\(e.name) cannot be unpacked")
                    }
                }
            }
        }
        #else
        /// Only where Apple's Compression is missing (the Linux tests): all at once, in Swift.
        private func inflate(_ e: Entry, _ take: (Data) throws -> Void) throws {
            guard e.size < 1 << 30, e.packedSize < 1 << 30 else { throw ZipError.unsupported("a compressed entry this large") }
            let packed = handle.readData(ofLength: Int(e.packedSize))
            guard packed.count == Int(e.packedSize) else { throw ZipError.corrupt("\(e.name) is cut off") }
            try take(Data(try Inflate.inflate([UInt8](packed), expectedSize: Int(e.size))))
        }
        #endif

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

/// Frees what Foundation's reads leave behind after every piece, so a large file does not pile up in memory.
private func pooled<T>(_ body: () throws -> T) rethrows -> T {
    #if canImport(ObjectiveC)
    return try autoreleasepool(invoking: body)
    #else
    return try body()
    #endif
}

/// Entry names: UTF-8 where the archive says so or where they are; otherwise the old PC character set, which
/// Windows and many older programs write.
enum ZipNames {
    private static let high = Array("ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{A0}")
    static func decode(_ b: ArraySlice<UInt8>, utf8: Bool) -> String {
        if let s = String(bytes: b, encoding: .utf8) { return s }
        if utf8 { return String(decoding: b, as: UTF8.self) }
        return String(b.map { $0 < 128 ? Character(UnicodeScalar($0)) : high[Int($0) - 128] })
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
