import Foundation

/// The kinds of audio file Seemless can download and play.
public enum AudioKind: String, Codable, Sendable, CaseIterable {
    case flac, wav, aiff, m4a, ogg, mp3, aac, caf
    public var fileExtension: String { self == .aiff ? "aif" : rawValue }
    /// Nil: the container holds either (M4A and CAF carry AAC as well as Apple Lossless).
    public var lossless: Bool? {
        switch self { case .flac, .wav, .aiff: return true; case .ogg, .mp3, .aac: return false; case .m4a, .caf: return nil }
    }
    /// For choosing between files of the same recording (FLAC before WAV: the same sound, half the size).
    public var quality: Int {
        switch self { case .flac: return 8; case .aiff: return 7; case .wav: return 6; case .caf: return 5; case .m4a: return 4; case .ogg: return 3; case .aac: return 2; case .mp3: return 1 }
    }
    public var label: String {
        switch self { case .m4a: return "M4A"; case .ogg: return "Ogg"; default: return rawValue.uppercased() }
    }
    public init?(fileName: String) {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "flac": self = .flac
        case "wav", "wave": self = .wav
        case "aif", "aiff", "aifc": self = .aiff
        case "m4a", "mp4", "alac": self = .m4a
        case "ogg", "oga": self = .ogg
        case "mp3": self = .mp3
        case "aac", "adts": self = .aac
        case "caf": self = .caf
        default: return nil
        }
    }
}

/// Looks at the first bytes of a file: its name and the server's word are not trusted.
public enum AudioSniffer {
    public enum Result: Equatable, Sendable {
        case audio(AudioKind)
        /// Audio, but nothing Seemless can play (with its name).
        case unsupported(String)
        case protected
        /// A web page, an error message, an empty file…
        case notAudio
    }

    public static func examine(_ url: URL) -> Result {
        guard let h = try? FileHandle(forReadingFrom: url) else { return .notAudio }
        defer { try? h.close() }
        guard var d = try? h.read(upToCount: 4096), !d.isEmpty else { return .notAudio }
        // an ID3 tag can stand before MP3, AAC and (wrongly) FLAC data
        if d.count >= 10, d.starts(with: Array("ID3".utf8)) {
            let b = [UInt8](d.prefix(10))
            let size = Int(b[6] & 0x7F) << 21 | Int(b[7] & 0x7F) << 14 | Int(b[8] & 0x7F) << 7 | Int(b[9] & 0x7F)
            let after = 10 + size + (b[5] & 0x10 != 0 ? 10 : 0)
            guard (try? h.seek(toOffset: UInt64(after))) != nil, let rest = try? h.read(upToCount: 4096), !rest.isEmpty else { return .notAudio }
            d = rest
            // padding may follow the tag
            let r = examine(bytes: [UInt8](d))
            return r == .notAudio && d.prefix(64).allSatisfy({ $0 == 0 }) ? .audio(.mp3) : r
        }
        return examine(bytes: [UInt8](d))
    }

    static func examine(bytes b: [UInt8]) -> Result {
        func at(_ o: Int, _ s: String) -> Bool { let u = Array(s.utf8); return b.count >= o + u.count && Array(b[o..<o + u.count]) == u }
        func has(_ s: String) -> Bool {
            let u = Array(s.utf8), end = min(b.count, 512) - u.count
            guard end >= 0 else { return false }
            return (0...end).contains { Array(b[$0..<$0 + u.count]) == u }
        }
        if at(0, "fLaC") { return .audio(.flac) }
        if at(0, "RIFF"), at(8, "WAVE") { return .audio(.wav) }
        if at(0, "FORM"), at(8, "AIFF") || at(8, "AIFC") { return .audio(.aiff) }
        if at(0, "caff") { return .audio(.caf) }
        if at(0, "OggS") {
            if has("\u{1}vorbis") { return .audio(.ogg) }
            return .unsupported(has("OpusHead") ? "Opus" : has("FLAC") ? "FLAC in Ogg" : "Ogg")
        }
        if at(4, "ftyp") { return at(8, "M4P") ? .protected : .audio(.m4a) }
        if at(0, "MAC ") { return .unsupported("Monkey's Audio") }
        if at(0, "wvpk") { return .unsupported("WavPack") }
        if b.count >= 2, b[0] == 0xFF, b[1] & 0xF6 == 0xF0 { return .audio(.aac) }
        if b.count >= 4, b[0] == 0xFF, b[1] & 0xE0 == 0xE0, b[1] & 0x18 != 0x08, b[1] & 0x06 != 0, b[2] & 0xF0 != 0xF0, b[2] & 0x0C != 0x0C { return .audio(.mp3) }
        return .notAudio
    }
}

public enum DownloadFailure: Codable, Equatable, Sendable {
    case offline
    case server(Int)
    case gone
    case refused
    case notAudio
    case unsupported(String)
    case protected
    case incomplete(expected: Int64, got: Int64)
    case damaged
    case preview
    case wrongRecording(expectedMs: Int64, gotMs: Int64)
    case storage(neededBytes: Int64)
    case importFailed(String)
    case other(String)

    public var message: String {
        switch self {
        case .offline: return "The connection was lost."
        case .server(let c): return "The source is not available right now (HTTP \(c))."
        case .gone: return "The source no longer offers this file."
        case .refused: return "The source does not allow this download any more."
        case .notAudio: return "The source sent something that is not an audio file."
        case .unsupported(let f): return "The file is in a format Seemless cannot play (\(f))."
        case .protected: return "The file is copy-protected, so it was not imported."
        case .incomplete: return "The file arrived incomplete."
        case .damaged: return "The file is damaged and cannot be played to the end."
        case .preview: return "The file is only a preview, not the full song."
        case .wrongRecording(let e, let g): return "The file is a different recording (\(formatTime(g)) instead of \(formatTime(e)))."
        case .storage(let n): return "Not enough free storage. \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)) are needed."
        case .importFailed(let s): return "The song could not be added to the library: \(s)"
        case .other(let s): return s
        }
    }
    /// Worth trying again without being asked.
    public var passing: Bool {
        switch self { case .offline, .incomplete: return true; case .server(let c): return c == 408 || c == 429 || c >= 500; default: return false }
    }
}

/// What is checked before a downloaded file may enter the library, as far as it needs no decoder.
public enum DownloadCheck {
    /// Size, checksum and actual type of a finished transfer.
    public static func file(_ url: URL, expected c: SourceCandidate) -> Result<AudioKind, DownloadFailureError> {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        switch AudioSniffer.examine(url) {
        case .notAudio: return .failure(.init(.notAudio))
        case .protected: return .failure(.init(.protected))
        case .unsupported(let s): return .failure(.init(.unsupported(s)))
        case .audio(let kind):
            if let e = c.fileSize, e != size { return .failure(.init(.incomplete(expected: e, got: size))) }
            if let want = c.crc32 {
                guard let h = try? FileHandle(forReadingFrom: url) else { return .failure(.init(.damaged)) }
                defer { try? h.close() }
                var d = StreamingZip.Digest()
                while let part = try? h.read(upToCount: 1 << 18), !part.isEmpty { d.update(part) }
                if d.crc32 != want { return .failure(.init(.damaged)) }
            }
            return .success(kind)
        }
    }

    /// The decoded length against the catalogue's.
    public static func length(wantedMs: Int64?, gotMs: Int64) -> DownloadFailure? {
        guard let want = wantedMs, want > 0 else { return .other("The catalogue does not say how long the song is, so the file could not be checked.") }
        if abs(want - gotMs) <= TrackMatchingService.toleranceMs { return nil }
        if want > 45_000, gotMs <= 31_000 || (abs(gotMs - 60_000) <= 1_000 && want > 75_000) || (abs(gotMs - 90_000) <= 1_000 && want > 105_000) { return .preview }
        return .wrongRecording(expectedMs: want, gotMs: gotMs)
    }
}

public struct DownloadFailureError: Error, Equatable, LocalizedError {
    public let failure: DownloadFailure
    public init(_ f: DownloadFailure) { failure = f }
    public var errorDescription: String? { failure.message }
}
