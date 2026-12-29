import Foundation

/// Where a song came from that an earlier version of Seemless downloaded, kept with the song.
public struct DownloadOrigin: Codable, Equatable, Sendable {
    public var source: String
    public var itemId: String
    public var pageURL: String?
    public var license: String?
    public var licenseURL: String?
    public var isrc: String?
    /// What the source sent ("FLAC", "MP3"), when the song was converted to AAC afterwards.
    public var convertedFrom: String?
    /// Bits per second, measured in the finished file.
    public var bitrate: Int?
    public var downloadedAt: Date
}

extension Track {
    static let catalogueName = "Apple iTunes catalogue"
}
