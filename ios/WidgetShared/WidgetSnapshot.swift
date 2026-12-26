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

/// The shared App Group container. Under a signing service that renames App Groups (SideStore,
/// AltStore), the renamed identifier is read from `ALTAppGroups` in Info.plist when present.
enum WidgetStore {
    static let defaultGroup = "group.io.github.megaideath.seemless"
    static let fileName = "widgets.json"

    static var groupIdentifiers: [String] {
        var ids: [String] = []
        if let alt = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] { ids += alt.filter { $0.hasPrefix(defaultGroup) } }
        ids.append(defaultGroup)
        return ids
    }

    /// nil when the App Group is not available (unsigned simulator builds, or a signer that dropped it).
    static var container: URL? {
        for id in groupIdentifiers {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                let dir = u.appendingPathComponent("Widgets", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                return dir
            }
        }
        return nil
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
        return (try? data.write(to: dir.appendingPathComponent(fileName), options: .atomic)) != nil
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
}
