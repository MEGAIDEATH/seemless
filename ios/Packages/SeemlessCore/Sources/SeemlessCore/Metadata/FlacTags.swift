import Foundation

/// Tags read from a file. Fields stay nil when the file does not carry them.
public struct TrackTags: Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var genre: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var artwork: Data?
    /// Lyrics embedded in the file (plain or LRC text).
    public var lyrics: String?
    /// ReplayGain tags (dB and linear peak), when the file has them.
    public var replayGainTrack: Double?
    public var replayGainTrackPeak: Double?
    public var replayGainAlbum: Double?
    public var replayGainAlbumPeak: Double?
    public init() {}

    /// Applies Vorbis-comment style `KEY=value` entries (FLAC and Ogg Vorbis use the same scheme).
    /// "-6.20 dB" → -6.2
    static func decibels(_ s: String) -> Double? {
        Double(s.uppercased().replacingOccurrences(of: "DB", with: "").trimmingCharacters(in: .whitespaces))
    }

    public mutating func apply(vorbisComments: [String]) {
        for entry in vorbisComments {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let key = entry[..<eq].uppercased()
            let value = String(entry[entry.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            switch key {
            case "TITLE": title = title ?? value
            case "ARTIST": artist = artist ?? value
            case "ALBUM": album = album ?? value
            case "ALBUMARTIST", "ALBUM ARTIST": albumArtist = albumArtist ?? value
            case "GENRE": genre = genre ?? value
            case "TRACKNUMBER": trackNumber = trackNumber ?? Int(value.split(separator: "/").first ?? "")
            case "DISCNUMBER": discNumber = discNumber ?? Int(value.split(separator: "/").first ?? "")
            case "DATE", "YEAR": year = year ?? Int(value.prefix(4))
            case "LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS": lyrics = lyrics ?? value
            case "REPLAYGAIN_TRACK_GAIN": replayGainTrack = replayGainTrack ?? Self.decibels(value)
            case "REPLAYGAIN_TRACK_PEAK": replayGainTrackPeak = replayGainTrackPeak ?? Double(value.trimmingCharacters(in: .whitespaces))
            case "REPLAYGAIN_ALBUM_GAIN": replayGainAlbum = replayGainAlbum ?? Self.decibels(value)
            case "REPLAYGAIN_ALBUM_PEAK": replayGainAlbumPeak = replayGainAlbumPeak ?? Double(value.trimmingCharacters(in: .whitespaces))
            case "METADATA_BLOCK_PICTURE":
                if artwork == nil, let d = Data(base64Encoded: value) { artwork = FlacTags.pictureData(d) }
            default: break
            }
        }
    }
}

/// Reads FLAC metadata blocks: STREAMINFO (exact length), VORBIS_COMMENT and PICTURE.
/// AVFoundation does not reliably expose FLAC tags, so Seemless reads them itself.
public enum FlacTags {
    public struct StreamInfo: Equatable { public let sampleRate: Int; public let channels: Int; public let bitsPerSample: Int; public let totalFrames: Int64 }

    public static func read(url: URL) -> (TrackTags, StreamInfo?)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let magic = try? h.read(upToCount: 4), magic == Data("fLaC".utf8) else { return nil }
        var tags = TrackTags()
        var info: StreamInfo?
        while true {
            guard let header = try? h.read(upToCount: 4), header.count == 4 else { break }
            let last = header[0] & 0x80 != 0
            let type = header[0] & 0x7F
            let len = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            guard len < 64 << 20, let body = try? h.read(upToCount: len), body.count == len else { break }
            switch type {
            case 0 where len >= 18:
                let b = [UInt8](body)
                let rate = Int(b[10]) << 12 | Int(b[11]) << 4 | Int(b[12]) >> 4
                let ch = Int((b[12] >> 1) & 0x07) + 1
                let bps = (Int(b[12] & 1) << 4 | Int(b[13]) >> 4) + 1
                let total = Int64(b[13] & 0x0F) << 32 | Int64(b[14]) << 24 | Int64(b[15]) << 16 | Int64(b[16]) << 8 | Int64(b[17])
                info = StreamInfo(sampleRate: rate, channels: ch, bitsPerSample: bps, totalFrames: total)
            case 4:
                tags.apply(vorbisComments: vorbisComments(body))
            case 6:
                if tags.artwork == nil { tags.artwork = pictureData(body) }
            default: break
            }
            if last { break }
        }
        return (tags, info)
    }

    /// Parses a Vorbis comment block (little-endian lengths) into `KEY=value` strings.
    public static func vorbisComments(_ d: Data) -> [String] {
        let b = [UInt8](d)
        var o = 0
        func u32() -> Int? {
            guard o + 4 <= b.count else { return nil }
            defer { o += 4 }
            return Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
        }
        guard let vendor = u32(), o + vendor <= b.count else { return [] }
        o += vendor
        guard let count = u32() else { return [] }
        var out: [String] = []
        for _ in 0..<min(count, 10_000) {
            guard let n = u32(), o + n <= b.count else { break }
            out.append(String(decoding: b[o..<o + n], as: UTF8.self))
            o += n
        }
        return out
    }

    /// Image bytes from a FLAC PICTURE block (big-endian fields).
    public static func pictureData(_ d: Data) -> Data? {
        let b = [UInt8](d)
        var o = 0
        func u32() -> Int? {
            guard o + 4 <= b.count else { return nil }
            defer { o += 4 }
            return Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
        }
        guard u32() != nil, let mimeLen = u32(), o + mimeLen <= b.count else { return nil }
        o += mimeLen
        guard let descLen = u32(), o + descLen <= b.count else { return nil }
        o += descLen
        o += 16 // width, height, depth, colours
        guard let len = u32(), len > 0, o + len <= b.count else { return nil }
        return Data(b[o..<o + len])
    }
}
