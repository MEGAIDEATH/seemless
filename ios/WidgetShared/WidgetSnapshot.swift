import Foundation

// Compiled into both the app and the widget extension. Plain Codable values only (no SeemlessCore),
// so the extension stays small. The app writes; widgets only read.

struct WidgetItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var subtitle: String?
    /// Extra figure shown by some widgets ("12 songs", "34 passes").
    var detail: String?
    /// seemless:// link opened when the item is tapped.
    var url: String
    /// File name of a small artwork thumbnail in the shared container.
    var artwork: String?
}

struct WidgetNowPlaying: Codable, Equatable {
    var trackId: String
    var title: String
    var artist: String?
    var album: String?
    var isPlaying: Bool
    var positionMs: Int64
    var durationMs: Int64
    /// When position was captured: widgets draw progress from it with a system timer, not by refreshing.
    var capturedAt: Date
    var looping: Bool
    var loopLabel: String?
    var artwork: String?
    var favorite: Bool
    /// Dark background colour made from the artwork ("RRGGBB").
    var tint: String? = nil
}

struct WidgetLoopStats: Codable, Equatable {
    var savedLoops: Int = 0
    var songsWithLoops: Int = 0
    var passesThisWeek: Int = 0
    var minutesLoopedThisWeek: Int = 0
    var topLoop: WidgetItem?
}

struct WidgetDiscovery: Codable, Equatable {
    var lastRecognized: WidgetItem?
    var recognitionsThisWeek: Int = 0
    var newArtists: [String] = []
}

struct WidgetListening: Codable, Equatable {
    var minutesToday: Int = 0
    var minutesThisWeek: Int = 0
    var topArtistThisWeek: String?
    var topSongThisWeek: WidgetItem?
    /// Minutes per day for the last 7 days, oldest first.
    var lastSevenDays: [Int] = []
}

struct WidgetSnapshot: Codable, Equatable {
    var version = 1
    var generatedAt: Date
    var nowPlaying: WidgetNowPlaying?
    var recentlyPlayed: [WidgetItem] = []
    var favoritePlaylists: [WidgetItem] = []
    var favoriteSongs: [WidgetItem] = []
    var smartMix: WidgetItem?
    var loopFeaturesEnabled = true
    var loopStats = WidgetLoopStats()
    var discovery = WidgetDiscovery()
    var listening = WidgetListening()

    static let empty = WidgetSnapshot(generatedAt: Date(timeIntervalSince1970: 0))
}

/// The files the app and its widgets share, in the App Group's folder.
enum WidgetStore {
    static let fileName = "widgets.json"
    /// Written by the extension when it reads the snapshot, so the app can tell whether widgets reach it.
    static let readMarker = "last-read.txt"

    /// nil when the App Group is not available (unsigned simulator builds, or a signer that dropped it).
    static var container: URL? {
        guard let u = AppGroup.resolve()?.url else { return nil }
        let dir = u.appendingPathComponent("Widgets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func load(from dir: URL? = container) -> WidgetSnapshot? {
        guard let dir, let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return try? d.decode(WidgetSnapshot.self, from: data)
    }

    @discardableResult
    static func save(_ s: WidgetSnapshot, to dir: URL? = container) -> Bool {
        guard let dir else { return false }
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = [.sortedKeys]
        guard let data = try? e.encode(s) else { return false }
        return write(data, to: dir.appendingPathComponent(fileName))
    }

    /// Readable while the iPhone is locked, or Lock Screen widgets could not show anything.
    static func write(_ data: Data, to url: URL) -> Bool {
        (try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
    }

    static func markRead(in dir: URL?, now: Date = Date()) {
        guard let dir else { return }
        _ = write(Data("\(Int(now.timeIntervalSince1970))".utf8), to: dir.appendingPathComponent(readMarker))
    }
    static func lastRead(in dir: URL? = container) -> Date? {
        guard let dir, let t = try? String(contentsOf: dir.appendingPathComponent(readMarker), encoding: .utf8), let s = Double(t) else { return nil }
        return Date(timeIntervalSince1970: s)
    }

    static func artworkURL(_ name: String, in dir: URL? = container) -> URL? { dir?.appendingPathComponent(name) }
}

enum WidgetKinds {
    static let nowPlaying = "SeemlessNowPlaying"
    static let recentlyPlayed = "SeemlessRecentlyPlayed"
    static let favoritePlaylists = "SeemlessFavoritePlaylists"
    static let favoriteSongs = "SeemlessFavoriteSongs"
    static let smartMix = "SeemlessSmartMix"
    static let loop = "SeemlessLoop"
    static let loopStats = "SeemlessLoopStatistics"
    static let discovery = "SeemlessDiscovery"
    static let listening = "SeemlessListeningStatistics"
    static let identify = "SeemlessIdentify"
    static let artwork = "SeemlessArtwork"
}
