import Foundation
import CStbVorbis

/// PCM WAV reader (8/16/24/32-bit integer, 32/64-bit float, WAVE_FORMAT_EXTENSIBLE).
/// The app decodes WAV through AVAudioFile; this reader exists so the core and its tests are
/// platform-independent (Linux CI) and so test fixtures can be read without AVFoundation.
public final class WavSource: PcmSource {
    public let sampleRate: Int
    public let channels: Int
    public let totalFrames: Int64
    public private(set) var position: Int64 = 0
    public var decodedFormat: String { "WAV, \(bits)-bit \(isFloat ? "float" : "PCM"), \(sampleRate) Hz" }

    private let handle: FileHandle
    private let dataOffset: UInt64
    private let bits: Int
    private let isFloat: Bool
    private let blockAlign: Int
    private var scratch = Data()

    public init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        let head = try handle.read(upToCount: 1 << 16) ?? Data()
        func u32(_ o: Int) -> UInt32 { head.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian } }
        func u16(_ o: Int) -> UInt16 { head.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt16.self).littleEndian } }
        guard head.count >= 12, head.prefix(4) == Data("RIFF".utf8), head[8..<12] == Data("WAVE".utf8) else {
            throw PcmError.unsupported("Not a WAV file")
        }
        var off = 12
        var fmt: (format: UInt16, ch: Int, rate: Int, bits: Int, align: Int)?
        var data: (offset: Int, size: UInt32)?
        while off + 8 <= head.count {
            let id = String(decoding: head[off..<off + 4], as: UTF8.self)
            let size = u32(off + 4)
            if id == "fmt " {
                var format = u16(off + 8)
                if format == 0xFFFE && size >= 40 { format = u16(off + 8 + 24) }
                fmt = (format, Int(u16(off + 10)), Int(u32(off + 12)), Int(u16(off + 22)), Int(u16(off + 20)))
            } else if id == "data" {
                data = (off + 8, size)
                break
            }
            off += 8 + Int(size) + Int(size & 1)
        }
        guard let f = fmt, let d = data, f.ch > 0, f.rate > 0 else { throw PcmError.unsupported("Unsupported WAV layout") }
        guard (f.format == 1 && [8, 16, 24, 32].contains(f.bits)) || (f.format == 3 && [32, 64].contains(f.bits)) else {
            throw PcmError.unsupported("Unsupported WAV encoding (format \(f.format), \(f.bits)-bit)")
        }
        sampleRate = f.rate; channels = f.ch; bits = f.bits; isFloat = f.format == 3
        blockAlign = f.align > 0 ? f.align : f.ch * f.bits / 8
        dataOffset = UInt64(d.offset)
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let dataBytes = min(UInt64(d.size == 0xFFFFFFFF ? UInt32.max : d.size), fileSize - dataOffset)
        totalFrames = Int64(dataBytes) / Int64(blockAlign)
        try handle.seek(toOffset: dataOffset)
    }

    public func seek(to frame: Int64) throws {
        position = min(max(frame, 0), totalFrames)
        try handle.seek(toOffset: dataOffset + UInt64(position) * UInt64(blockAlign))
    }

    public func read(into dst: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
        let n = Int(min(Int64(maxFrames), totalFrames - position))
        if n <= 0 { return 0 }
        guard let bytes = try handle.read(upToCount: n * blockAlign), !bytes.isEmpty else { return 0 }
        let frames = bytes.count / blockAlign
        let bps = bits / 8
        bytes.withUnsafeBytes { raw in
            for f in 0..<frames {
                for c in 0..<channels {
                    let o = f * blockAlign + c * bps
                    let v: Float
                    switch (isFloat, bits) {
                    case (true, 32): v = Float(bitPattern: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian)
                    case (true, _): v = Float(Double(bitPattern: raw.loadUnaligned(fromByteOffset: o, as: UInt64.self).littleEndian))
                    case (false, 8): v = (Float(raw[o]) - 128) / 128
                    case (false, 16): v = Float(Int16(bitPattern: raw.loadUnaligned(fromByteOffset: o, as: UInt16.self).littleEndian)) / 32768
                    case (false, 24):
                        let x = Int32(raw[o]) | Int32(raw[o + 1]) << 8 | Int32(Int8(bitPattern: raw[o + 2])) << 16
                        v = Float(x) / 8_388_608
                    default: v = Float(Int32(bitPattern: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian)) / 2_147_483_648
                    }
                    dst[f * channels + c] = v
                }
            }
        }
        position += Int64(frames)
        return frames
    }

    public func close() { try? handle.close() }
}

/// Ogg Vorbis decoder (stb_vorbis, sample-accurate seeking). iOS has no system Vorbis decoder.
public final class VorbisSource: PcmSource {
    private var file: OpaquePointer?
    public let sampleRate: Int
    public let channels: Int
    public let totalFrames: Int64
    public private(set) var position: Int64 = 0
    private var atEnd = false
    public var decodedFormat: String { "Ogg Vorbis (stb_vorbis), \(sampleRate) Hz" }

    public init(url: URL) throws {
        var err: Int32 = 0
        guard let f = sv_open(url.path, &err) else {
            throw PcmError.unsupported("This Ogg file could not be decoded as Vorbis (error \(err)). Ogg Opus and FLAC-in-Ogg are not supported.")
        }
        file = f
        sampleRate = Int(sv_sample_rate(f))
        channels = Int(sv_channels(f))
        let len = sv_length(f)
        totalFrames = len > 0 ? Int64(len) : -1
    }

    deinit { close() }

    public func seek(to frame: Int64) throws {
        guard let f = file else { return }
        let target = max(0, frame)
        if totalFrames > 0 && target >= totalFrames {
            position = totalFrames; atEnd = true; return
        }
        guard sv_seek(f, target) != 0 else { throw PcmError.unreadable("Seek failed in Ogg Vorbis file") }
        position = target
        atEnd = false
    }

    public func read(into dst: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
        guard let f = file, maxFrames > 0, !atEnd else { return 0 }
        let n = Int(sv_read(f, dst, Int32(maxFrames)))
        position += Int64(n)
        return n
    }

    /// Vorbis comments (`KEY=value`).
    public var comments: [String] {
        guard let f = file else { return [] }
        return (0..<sv_comment_count(f)).map { String(cString: sv_comment(f, $0)) }
    }

    public func close() {
        if let f = file { sv_close(f); file = nil }
    }
}
