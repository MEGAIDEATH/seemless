import Foundation

// Minimal ZIP support for the loop export: writing uses stored entries (no compression), reading
// accepts stored and DEFLATE entries (what Android's ZipOutputStream writes), with CRC checks.
// Pure Swift so the same code runs on iOS and in the Linux test job.

public enum ZipError: Error, LocalizedError {
    case notZip, unsupported(String), corrupt(String)
    public var errorDescription: String? {
        switch self {
        case .notZip: return "This is not a ZIP file."
        case .unsupported(let s): return "Unsupported ZIP feature: \(s)"
        case .corrupt(let s): return "The ZIP file is damaged (\(s))."
        }
    }
}

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    public static func checksum<C: Collection>(_ bytes: C) -> UInt32 where C.Element == UInt8 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

public enum ZipArchive {
    /// Entries in order; stored, with a central directory.
    public static func write(_ entries: [(name: String, data: Data)]) -> Data {
        var out = Data(), central = Data()
        func le16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8 & 0xFF)) }
        func le32(_ v: UInt32, _ d: inout Data) { for i in 0..<4 { d.append(UInt8(v >> (8 * UInt32(i)) & 0xFF)) } }
        for e in entries {
            let name = Data(e.name.utf8), crc = CRC32.checksum(e.data), offset = UInt32(out.count)
            le32(0x0403_4B50, &out); le16(20, &out); le16(0x0800, &out); le16(0, &out); le16(0, &out); le16(0x21, &out)
            le32(crc, &out); le32(UInt32(e.data.count), &out); le32(UInt32(e.data.count), &out)
            le16(name.count, &out); le16(0, &out); out.append(name); out.append(e.data)
            le32(0x0201_4B50, &central); le16(20, &central); le16(20, &central); le16(0x0800, &central); le16(0, &central); le16(0, &central); le16(0x21, &central)
            le32(crc, &central); le32(UInt32(e.data.count), &central); le32(UInt32(e.data.count), &central)
            le16(name.count, &central); le16(0, &central); le16(0, &central); le16(0, &central); le16(0, &central); le32(0, &central); le32(offset, &central)
            central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        le32(0x0605_4B50, &out); le16(0, &out); le16(0, &out); le16(entries.count, &out); le16(entries.count, &out)
        le32(UInt32(central.count), &out); le32(cdOffset, &out); le16(0, &out)
        return out
    }

    /// Reads entries via the central directory.
    public static func read(_ data: Data) throws -> [String: Data] {
        let b = [UInt8](data)
        func u16(_ p: Int) -> Int { Int(b[p]) | Int(b[p + 1]) << 8 }
        func u32(_ p: Int) -> Int { Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16 | Int(b[p + 3]) << 24 }
        guard b.count >= 22 else { throw ZipError.notZip }
        var eocd = -1
        var p = b.count - 22
        while p >= max(0, b.count - 22 - 65_535) { if u32(p) == 0x0605_4B50 { eocd = p; break }; p -= 1 }
        guard eocd >= 0 else { throw ZipError.notZip }
        let count = u16(eocd + 10)
        var cd = u32(eocd + 16)
        var result: [String: Data] = [:]
        for _ in 0..<count {
            guard cd + 46 <= b.count, u32(cd) == 0x0201_4B50 else { throw ZipError.corrupt("central directory") }
            let flags = u16(cd + 8), method = u16(cd + 10), crc = UInt32(u32(cd + 16)), csize = u32(cd + 20), usize = u32(cd + 24)
            let nlen = u16(cd + 28), xlen = u16(cd + 30), clen = u16(cd + 32), local = u32(cd + 42)
            let name = String(decoding: b[(cd + 46)..<(cd + 46 + nlen)], as: UTF8.self)
            cd += 46 + nlen + xlen + clen
            if flags & 1 != 0 { throw ZipError.unsupported("encryption") }
            guard local + 30 <= b.count, u32(local) == 0x0403_4B50 else { throw ZipError.corrupt("local header") }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + csize <= b.count else { throw ZipError.corrupt("entry size") }
            let raw = Array(b[start..<(start + csize)])
            let content: [UInt8]
            switch method {
            case 0: content = raw
            case 8: content = try Inflate.inflate(raw, expectedSize: usize)
            default: throw ZipError.unsupported("compression method \(method)")
            }
            guard content.count == usize, CRC32.checksum(content) == crc else { throw ZipError.corrupt("checksum of \(name)") }
            result[name] = Data(content)
        }
        return result
    }
}

/// Raw DEFLATE decoder (RFC 1951), after zlib's `puff`.
enum Inflate {
    private struct Huffman { var count = [Int](repeating: 0, count: 16); var symbol: [Int] }
    private struct State {
        let input: [UInt8]; var pos = 0; var bitBuf = 0; var bitCnt = 0; var out: [UInt8] = []
        mutating func bits(_ need: Int) throws -> Int {
            var val = bitBuf
            while bitCnt < need {
                guard pos < input.count else { throw ZipError.corrupt("deflate data ends early") }
                val |= Int(input[pos]) << bitCnt; pos += 1; bitCnt += 8
            }
            bitBuf = val >> need; bitCnt -= need
            return val & ((1 << need) - 1)
        }
    }
    private static let lbase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lext = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let dbase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let dext = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    static func inflate(_ data: [UInt8], expectedSize: Int) throws -> [UInt8] {
        var s = State(input: data)
        s.out.reserveCapacity(expectedSize)
        var last = 0
        repeat {
            last = try s.bits(1)
            switch try s.bits(2) {
            case 0:
                s.bitBuf = 0; s.bitCnt = 0
                guard s.pos + 4 <= data.count else { throw ZipError.corrupt("stored block") }
                let len = Int(data[s.pos]) | Int(data[s.pos + 1]) << 8
                s.pos += 4
                guard s.pos + len <= data.count else { throw ZipError.corrupt("stored block") }
                s.out += data[s.pos..<(s.pos + len)]; s.pos += len
            case 1:
                var l = [Int](repeating: 8, count: 288)
                for i in 144..<256 { l[i] = 9 }
                for i in 256..<280 { l[i] = 7 }
                try codes(&s, construct(l), construct([Int](repeating: 5, count: 30)))
            case 2:
                let nlen = try s.bits(5) + 257, ndist = try s.bits(5) + 1, ncode = try s.bits(4) + 4
                let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                var lengths = [Int](repeating: 0, count: 320)
                for i in 0..<ncode { lengths[order[i]] = try s.bits(3) }
                let lencode = construct(Array(lengths[0..<19]))
                var index = 0
                while index < nlen + ndist {
                    var sym = try decode(&s, lencode)
                    if sym < 16 { lengths[index] = sym; index += 1; continue }
                    var len = 0
                    if sym == 16 { guard index > 0 else { throw ZipError.corrupt("repeat") }; len = lengths[index - 1]; sym = 3 + (try s.bits(2)) }
                    else if sym == 17 { sym = 3 + (try s.bits(3)) } else { sym = 11 + (try s.bits(7)) }
                    guard index + sym <= nlen + ndist else { throw ZipError.corrupt("lengths") }
                    for _ in 0..<sym { lengths[index] = len; index += 1 }
                }
                try codes(&s, construct(Array(lengths[0..<nlen])), construct(Array(lengths[nlen..<(nlen + ndist)])))
            default: throw ZipError.corrupt("block type")
            }
        } while last == 0
        return s.out
    }

    private static func construct(_ length: [Int]) -> Huffman {
        var h = Huffman(symbol: [Int](repeating: 0, count: length.count))
        for l in length { h.count[l] += 1 }
        var offs = [Int](repeating: 0, count: 16)
        for len in 1..<15 { offs[len + 1] = offs[len] + h.count[len] }
        for (sym, l) in length.enumerated() where l != 0 { h.symbol[offs[l]] = sym; offs[l] += 1 }
        return h
    }

    private static func decode(_ s: inout State, _ h: Huffman) throws -> Int {
        var code = 0, first = 0, index = 0
        for len in 1...15 {
            code |= try s.bits(1)
            let count = h.count[len]
            if code - count < first { return h.symbol[index + (code - first)] }
            index += count; first += count; first <<= 1; code <<= 1
        }
        throw ZipError.corrupt("huffman code")
    }

    private static func codes(_ s: inout State, _ lencode: Huffman, _ distcode: Huffman) throws {
        while true {
            var sym = try decode(&s, lencode)
            if sym < 256 { s.out.append(UInt8(sym)); continue }
            if sym == 256 { return }
            sym -= 257
            guard sym < 29 else { throw ZipError.corrupt("length symbol") }
            let len = lbase[sym] + (try s.bits(lext[sym]))
            let dsym = try decode(&s, distcode)
            guard dsym < 30 else { throw ZipError.corrupt("distance symbol") }
            let dist = dbase[dsym] + (try s.bits(dext[dsym]))
            guard dist <= s.out.count else { throw ZipError.corrupt("distance") }
            let start = s.out.count - dist
            for i in 0..<len { s.out.append(s.out[start + i]) }
        }
    }
}

/// SHA-256 (FIPS 180-4), used for the location-independent file fingerprint of the loop export.
public enum SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    public struct Hasher {
        private var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        private var buffer: [UInt8] = []
        private var length: UInt64 = 0
        public init() {}
        public mutating func update<C: Collection>(_ bytes: C) where C.Element == UInt8 {
            buffer += bytes; length += UInt64(bytes.count)
            var off = 0
            while buffer.count - off >= 64 { block(buffer, off); off += 64 }
            if off > 0 { buffer.removeFirst(off) }
        }
        public mutating func finalize() -> [UInt8] {
            var tail = buffer
            tail.append(0x80)
            while tail.count % 64 != 56 { tail.append(0) }
            let bits = length * 8
            for i in (0..<8).reversed() { tail.append(UInt8(bits >> (8 * UInt64(i)) & 0xFF)) }
            var off = 0
            while off < tail.count { block(tail, off); off += 64 }
            return h.flatMap { v in (0..<4).reversed().map { UInt8(v >> (8 * UInt32($0)) & 0xFF) } }
        }
        private mutating func block(_ b: [UInt8], _ o: Int) {
            func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 { w[i] = UInt32(b[o + 4 * i]) << 24 | UInt32(b[o + 4 * i + 1]) << 16 | UInt32(b[o + 4 * i + 2]) << 8 | UInt32(b[o + 4 * i + 3]) }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], bb = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let t1 = hh &+ (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) &+ ((e & f) ^ (~e & g)) &+ SHA256.k[i] &+ w[i]
                let t2 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) &+ ((a & bb) ^ (a & c) ^ (bb & c))
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = bb; bb = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= bb; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
    }

    public static func hash<C: Collection>(_ bytes: C) -> [UInt8] where C.Element == UInt8 { var x = Hasher(); x.update(bytes); return x.finalize() }
}

/// Port of FileIdentity.quickHash: SHA-256 over the size and three 64 KiB samples, first 16 bytes in hex.
public enum FileIdentity {
    public static let sampleBytes = 64 * 1024
    public static func quickHash(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        var md = SHA256.Hasher()
        md.update(Array(String(size).utf8))
        let offsets: [Int64] = size <= Int64(3 * sampleBytes) ? [0] : [0, size / 2 - Int64(sampleBytes / 2), size - Int64(sampleBytes)]
        for o in offsets {
            let len = offsets.count == 1 ? Int(size) : sampleBytes
            try h.seek(toOffset: UInt64(o))
            md.update([UInt8](h.readData(ofLength: len)))
        }
        return md.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
