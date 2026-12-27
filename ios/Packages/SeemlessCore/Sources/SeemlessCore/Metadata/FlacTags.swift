import Foundation

/// Tags read from a file. Fields stay nil when the file does not carry them.
public struct TrackTags: Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var albumArtist: String?
    public var genre: String?
    /// Every genre the file names; `genre` is the first.
    public var genres: [String] = []
    public var trackNumber: Int?
    public var trackTotal: Int?
    public var discNumber: Int?
    public var discTotal: Int?
    public var year: Int?
    public var composer: String?
    public var dates = SongDates()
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

    mutating func add(genres g: [String]) {
        genres = Genres.split(Genres.join(genres + g))
        genre = genres.first
    }
    /// "3" or "3/12".
    static func numbers(_ s: String) -> (Int?, Int?) {
        let p = s.split(separator: "/", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil } }
        return (p.first ?? nil, p.count > 1 ? p[1] : nil)
    }

    /// Fields named in words rather than by a standard frame: Vorbis comments, ID3's TXXX and MP4's free-form
    /// atoms share the names taggers use. Returns false for a name it does not know.
    @discardableResult mutating func apply(named key: String, _ value: String) -> Bool {
        switch key.uppercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "") {
        case "ORIGINALDATE", "ORIGINALRELEASEDATE", "ORIGINALYEAR", "ORIGYEAR", "ORIGDATE":
            // the most exact one, whichever comes first
            if let d = SongDates.normalize(value), d.count > (dates.original?.count ?? 0) { dates.original = d }
        case "RELEASEDATE", "RELEASETIME": dates.release = SongDates.normalize(value) ?? dates.release
        case "RECORDINGDATE", "RECORDEDDATE", "DATERECORDED", "RECORDINGTIME": dates.recorded = dates.recorded ?? SongDates.normalize(value)
        case "REISSUEDATE", "REISSUEYEAR", "REMASTERDATE", "REMASTERYEAR", "REMASTEREDDATE": dates.reissue = dates.reissue ?? SongDates.normalize(value)
        case "TRACKTOTAL", "TOTALTRACKS": trackTotal = trackTotal ?? Int(value)
        case "DISCTOTAL", "TOTALDISCS": discTotal = discTotal ?? Int(value)
        case "ALBUMARTIST": albumArtist = albumArtist ?? value
        case "REPLAYGAINTRACKGAIN": replayGainTrack = replayGainTrack ?? Self.decibels(value)
        case "REPLAYGAINTRACKPEAK": replayGainTrackPeak = replayGainTrackPeak ?? Double(value.trimmingCharacters(in: .whitespaces))
        case "REPLAYGAINALBUMGAIN": replayGainAlbum = replayGainAlbum ?? Self.decibels(value)
        case "REPLAYGAINALBUMPEAK": replayGainAlbumPeak = replayGainAlbumPeak ?? Double(value.trimmingCharacters(in: .whitespaces))
        default: return false
        }
        return true
    }

    public mutating func apply(vorbisComments: [String]) {
        var date: String?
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
            case "GENRE": add(genres: Genres.split(value))
            case "TRACKNUMBER": let n = Self.numbers(value); trackNumber = trackNumber ?? n.0; trackTotal = trackTotal ?? n.1
            case "DISCNUMBER": let n = Self.numbers(value); discNumber = discNumber ?? n.0; discTotal = discTotal ?? n.1
            case "DATE", "YEAR":
                year = year ?? Int(value.prefix(4))
                if let d = SongDates.normalize(value), d.count > (date?.count ?? 0) { date = d }
            case "COMPOSER": composer = composer ?? value
            case "LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS": lyrics = lyrics ?? value
            case "METADATA_BLOCK_PICTURE":
                if artwork == nil, let d = Data(base64Encoded: value) { artwork = FlacTags.pictureData(d) }
            default: apply(named: key, value)
            }
        }
        // DATE is the release for nearly every tagger
        dates.release = dates.release ?? date
        year = year ?? SongDates.year(dates.release)
    }

    /// Fills what is missing from another reading of the same file.
    public mutating func fill(from o: TrackTags) {
        title = title ?? o.title; artist = artist ?? o.artist; album = album ?? o.album; albumArtist = albumArtist ?? o.albumArtist
        if genres.isEmpty { genres = o.genres; genre = genre ?? o.genre }
        trackNumber = trackNumber ?? o.trackNumber; trackTotal = trackTotal ?? o.trackTotal; discNumber = discNumber ?? o.discNumber; discTotal = discTotal ?? o.discTotal
        year = year ?? o.year; composer = composer ?? o.composer; artwork = artwork ?? o.artwork; lyrics = lyrics ?? o.lyrics
        dates.original = dates.original ?? o.dates.original; dates.release = dates.release ?? o.dates.release
        dates.recorded = dates.recorded ?? o.dates.recorded; dates.reissue = dates.reissue ?? o.dates.reissue
        replayGainTrack = replayGainTrack ?? o.replayGainTrack; replayGainTrackPeak = replayGainTrackPeak ?? o.replayGainTrackPeak
        replayGainAlbum = replayGainAlbum ?? o.replayGainAlbum; replayGainAlbumPeak = replayGainAlbumPeak ?? o.replayGainAlbumPeak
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
