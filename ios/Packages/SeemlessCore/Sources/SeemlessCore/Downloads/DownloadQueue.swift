import Foundation

/// One song on its way into the library.
public struct DownloadItem: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case waiting, downloading, paused, importing, completed, failed }
    /// Also the identifier the song gets in the library, so an import that was cut off can be finished
    /// without adding the song twice.
    public var id: UUID
    public var item: CatalogueItem
    public var candidate: SourceCandidate
    public var state: State = .waiting
    public var addedAt: Date
    public var finishedAt: Date?
    public var received: Int64 = 0
    public var total: Int64?
    /// Whether the server continues a stopped transfer (nil: not known before the first answer).
    public var resumable: Bool?
    /// Automatic attempts since the user last started it.
    public var attempts: Int = 0
    public var retryAt: Date?
    public var failure: DownloadFailure?
    /// Set when complete: the real format of the file and its size.
    public var format: String?
    public var fileSize: Int64?
    /// How often the app ended while this song was checked and added.
    public var cutOff: Int?

    public init(id: UUID = UUID(), item: CatalogueItem, candidate: SourceCandidate, addedAt: Date = Date()) {
        self.id = id; self.item = item; self.candidate = candidate
        self.addedAt = Date(timeIntervalSince1970: addedAt.timeIntervalSince1970.rounded(.down))
        total = candidate.fileSize
    }
    public var fraction: Double? { guard let t = total, t > 0 else { return nil }; return min(1, Double(received) / Double(t)) }
    public var isActive: Bool { state == .downloading || state == .importing }
    mutating func complete(_ format: String, _ size: Int64, at date: Date) {
        state = .completed; failure = nil; retryAt = nil; self.format = format; fileSize = size; received = size; total = size
        finishedAt = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
    public var isPending: Bool { state == .waiting || state == .paused || isActive }
}

/// The download queue as plain data: every rule about order, retries and recovery lives here, apart
/// from any networking.
public struct DownloadQueue: Codable, Equatable, Sendable {
    public private(set) var items: [DownloadItem] = []
    /// "Pause All": nothing starts until the user starts something again. Resuming, retrying or asking for one
    /// song lets that one go; the others stay paused.
    public private(set) var held = false

    public static let maxAttempts = 4
    public init() {}

    enum CodingKeys: String, CodingKey { case items, held }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        // one entry a newer or older version cannot read must not cost the whole queue
        struct Lenient: Decodable { let value: DownloadItem?; init(from d: Decoder) throws { value = try? DownloadItem(from: d) } }
        items = (try c.decodeIfPresent([Lenient].self, forKey: .items) ?? []).compactMap(\.value)
        held = try c.decodeIfPresent(Bool.self, forKey: .held) ?? false
    }

    // MARK: reading
    public subscript(id: UUID) -> DownloadItem? { items.first { $0.id == id } }
    public var active: [DownloadItem] { items.filter { $0.isActive || ($0.state == .paused && $0.received > 0) } }
    public var upcoming: [DownloadItem] { items.filter { $0.state == .waiting || ($0.state == .paused && $0.received == 0) } }
    public var completed: [DownloadItem] { items.filter { $0.state == .completed }.sorted { ($0.finishedAt ?? $0.addedAt) > ($1.finishedAt ?? $1.addedAt) } }
    public var failed: [DownloadItem] { items.filter { $0.state == .failed } }
    /// How far an album of several songs has come.
    public struct AlbumProgress: Equatable, Sendable, Identifiable {
        public let id: String
        public let album: CatalogueItem
        public let total: Int
        public let completed: Int
        public let failed: Int
    }
    /// Albums that are not finished yet, in the order they were asked for.
    public var albums: [AlbumProgress] {
        var order: [String] = [], by: [String: [DownloadItem]] = [:]
        for i in items {
            guard let k = i.item.albumId.map(String.init) ?? i.item.album.map(TextKey.fold) else { continue }
            if by[k] == nil { order.append(k) }
            by[k, default: []].append(i)
        }
        return order.compactMap { k in
            guard let l = by[k], l.count > 1, l.contains(where: \.isPending) else { return nil }
            return AlbumProgress(id: k, album: l[0].item, total: l.count, completed: l.filter { $0.state == .completed }.count, failed: l.filter { $0.state == .failed }.count)
        }
    }
    public var pendingCount: Int { items.filter(\.isPending).count }
    /// Songs that are being fetched (a finished or failed one may be asked for again).
    var songs: OwnedSongs { var o = OwnedSongs(); for i in items where i.isPending { o.insert(id: i.id, i.item) }; return o }

    /// Waiting downloads to start now, in order, so that at most `limit` run at once.
    public func next(limit: Int, now: Date = Date()) -> [DownloadItem] {
        guard !held else { return [] }
        let free = limit - items.filter { $0.state == .downloading }.count
        guard free > 0 else { return [] }
        return Array(items.filter { $0.state == .waiting && ($0.retryAt ?? .distantPast) <= now }.prefix(free))
    }
    /// When the next automatic retry falls due. One that is due already waits for a free place, not for the clock.
    public func nextRetry(after now: Date = Date()) -> Date? { held ? nil : items.filter { $0.state == .waiting }.compactMap(\.retryAt).filter { $0 > now }.min() }

    // MARK: the user's changes
    /// Adds the available songs of a plan that are not in the queue yet; a failed entry for the same song is replaced.
    @discardableResult public mutating func add(_ entries: [DownloadPlan.Entry], at date: Date = Date()) -> [UUID] {
        var have = songs, ids: [UUID] = []
        for e in entries {
            guard let c = e.candidate, have.find(e.item) == nil else { continue }
            items.removeAll { $0.state == .failed && $0.item.id == e.item.id }
            let i = DownloadItem(item: e.item, candidate: c, addedAt: date)
            items.append(i); have.insert(id: i.id, e.item); ids.append(i.id)
        }
        if !ids.isEmpty { held = false }
        return ids
    }
    public mutating func pause(_ id: UUID) { change(id) { if $0.state == .waiting || $0.state == .downloading { $0.state = .paused; $0.retryAt = nil } } }
    public mutating func resume(_ id: UUID) {
        guard self[id]?.state == .paused else { return }
        held = false
        change(id) { $0.state = .waiting; $0.attempts = 0; $0.retryAt = nil }
    }
    public mutating func retry(_ id: UUID) {
        guard self[id]?.state == .failed else { return }
        held = false
        change(id) { $0.state = .waiting; $0.failure = nil; $0.attempts = 0; $0.retryAt = nil; $0.received = 0; $0.finishedAt = nil; $0.cutOff = nil }
    }
    public mutating func pauseAll() { held = true; for i in items { pause(i.id) } }
    public mutating func resumeAll() { held = false; for i in items { resume(i.id) } }
    /// Takes an entry out of the queue. Songs already in the library stay there.
    public mutating func remove(_ id: UUID) { items.removeAll { $0.id == id } }
    public mutating func clearCompleted() { items.removeAll { $0.state == .completed } }
    public mutating func clearFailed() { items.removeAll { $0.state == .failed } }
    /// Moves entries within the list of upcoming downloads.
    public mutating func moveUpcoming(from source: IndexSet, to destination: Int) {
        var list = upcoming
        let moved = source.filter { list.indices.contains($0) }.map { list[$0] }
        guard !moved.isEmpty, (0...list.count).contains(destination) else { return }
        let at = destination - source.filter { $0 < destination }.count
        for i in source.sorted(by: >) where list.indices.contains(i) { list.remove(at: i) }
        list.insert(contentsOf: moved, at: at)
        // the places the upcoming entries hold in the queue are kept, only who stands there changes
        let set = Set(list.map(\.id))
        var n = 0
        for i in items.indices where set.contains(items[i].id) { items[i] = list[n]; n += 1 }
    }

    // MARK: what the transfers report
    public mutating func started(_ id: UUID) { change(id) { $0.state = .downloading; $0.failure = nil; $0.retryAt = nil } }
    public mutating func progress(_ id: UUID, received: Int64, total: Int64?, resumable: Bool? = nil) {
        change(id) { guard $0.state == .downloading else { return }; $0.received = received; if let total, total > 0 { $0.total = total }; if let resumable { $0.resumable = resumable } }
    }
    /// What is left of a transfer that was paused: the bytes it can go on from, 0 when the server
    /// does not continue transfers and the song will be fetched from the beginning.
    public mutating func paused(_ id: UUID, kept: Int64) { change(id) { $0.received = kept; $0.resumable = kept > 0 } }
    /// The stopped transfer could not be continued: it begins again without counting as a failure.
    public mutating func startOver(_ id: UUID) { change(id) { if $0.isActive { $0.state = .waiting; $0.received = 0; $0.retryAt = nil } } }
    public mutating func retryAll() { for i in items where i.state == .failed { retry(i.id) } }
    public mutating func importing(_ id: UUID) { change(id) { if $0.state != .completed { $0.state = .importing; if let t = $0.total { $0.received = t } } } }
    public mutating func completed(_ id: UUID, format: String, fileSize: Int64, at date: Date = Date()) {
        change(id) { $0.complete(format, fileSize, at: date) }
    }
    /// A passing problem is tried again by itself after 5 s, 30 s and 2 min; anything else ends the download.
    public mutating func failed(_ id: UUID, _ f: DownloadFailure, keepsData: Bool = false, now: Date = Date()) {
        change(id) {
            guard $0.isActive else { return }
            $0.attempts += 1
            if !keepsData { $0.received = 0 }
            if f.passing && $0.attempts < Self.maxAttempts {
                $0.state = .waiting; $0.failure = f
                $0.retryAt = now.addingTimeInterval([5, 30, 120][min($0.attempts, 3) - 1])
            } else {
                $0.state = .failed; $0.failure = f; $0.retryAt = nil
                $0.finishedAt = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            }
        }
    }

    /// After a launch: transfers iOS still runs go on, the others start again. Whatever is in the library
    /// already counts as done, even when the app ended before the queue could say so.
    public mutating func recover(running: Set<UUID>, imported: (UUID) -> (format: String, fileSize: Int64)?) {
        for i in items.indices where items[i].state != .completed {
            let id = items[i].id
            if let t = imported(id) { items[i].complete(t.format, t.fileSize, at: items[i].addedAt); continue }
            guard items[i].state != .failed, items[i].state != .paused else { continue }
            if items[i].state == .importing {
                // a file that brings the app down must not do so at every start
                items[i].cutOff = (items[i].cutOff ?? 0) + 1
                if items[i].cutOff! > 1 { items[i].state = .failed; items[i].failure = .importFailed("Seemless was closed twice while it was checked."); continue }
            }
            items[i].state = running.contains(id) ? .downloading : .waiting
            items[i].retryAt = nil
        }
    }

    private mutating func change(_ id: UUID, _ f: (inout DownloadItem) -> Void) { if let i = items.firstIndex(where: { $0.id == id }) { f(&items[i]) } }
}

/// The queue on disk, beside the library.
public enum DownloadQueueFile {
    public static func load(_ url: URL) -> DownloadQueue {
        guard let d = try? Data(contentsOf: url) else { return DownloadQueue() }
        return (try? JSONDecoder.seemless.decode(DownloadQueue.self, from: d)) ?? DownloadQueue()
    }
    public static func save(_ q: DownloadQueue, to url: URL) throws { try JSONEncoder.seemless.encode(q).write(to: url, options: .atomic) }
}

/// Where a downloaded song came from, kept with the song.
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
    public init(_ c: SourceCandidate, at date: Date = Date()) {
        source = c.sourceName; itemId = c.itemId; pageURL = c.pageURL; license = c.license; licenseURL = c.licenseURL; isrc = c.isrc
        downloadedAt = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

extension Track {
    static let catalogueName = "Apple iTunes catalogue"

    /// Gives a freshly downloaded song the catalogue's title, artist, album and numbers, and the credits found
    /// for it. What the file itself said is kept in `originalTags`, and `provenance` names where each value came from.
    public mutating func applyDownload(_ i: CatalogueItem, from c: SourceCandidate, credits: SongCredits? = nil, at date: Date = Date()) {
        let file = tagSnapshot
        // a song found at the source itself (`FreeMusicService`) is described by the source, not by the catalogue
        let from = i.trackId == nil && i.albumId == nil ? c.sourceName : Track.catalogueName
        func set<T: Equatable>(_ field: String, _ path: WritableKeyPath<Track, T?>, _ value: T?) {
            if let value { self[keyPath: path] = value; provenance[field] = from } else if self[keyPath: path] != nil { provenance[field] = "File" }
        }
        title = i.name; provenance["title"] = from
        set("artist", \.artist, i.artist)
        set("album", \.album, i.album)
        set("albumArtist", \.albumArtist, i.albumArtist ?? (i.album == nil ? nil : i.artist.map { PrimaryArtist.withoutFeaturing($0) }))
        set("track", \.trackNumber, i.trackNumber)
        set("disc", \.discNumber, i.discNumber)
        if let g = i.genre { setGenres([g]); provenance["genre"] = from } else if genre != nil { provenance["genre"] = "File" }
        // the numbers belong together: "3 of 12" of another edition would be wrong
        trackTotal = i.trackCount ?? trackTotal; discTotal = i.discCount ?? discTotal
        let edition = SongDates.normalize(i.albumReleaseDate ?? i.releaseDate)
        if let edition { dates.release = edition; provenance["releaseDate"] = from }
        set("year", \.year, SongDates.year(edition))
        // an original release is one before this edition: from the credits, else the song's own date in the catalogue
        func original(_ d: String?, _ origin: String) -> Bool {
            guard let d, let y = SongDates.year(d), y <= SongDates.year(edition) ?? 9999 else { return false }
            dates.original = d; provenance["originalDate"] = origin
            return true
        }
        if !original(credits?.originalDate, credits?.source ?? ""), let own = SongDates.normalize(i.releaseDate), let edition, own.prefix(4) < edition.prefix(4) { _ = original(own, from) }
        if let k = credits {
            if composer == nil, !k.composers.isEmpty { composer = k.composers.joined(separator: ", "); provenance["composer"] = k.source }
            if let l = k.label, !l.isEmpty { provenance["label"] = k.source }
        }
        if composer != nil, provenance["composer"] == nil { provenance["composer"] = "File" }
        if tagSnapshot != file { originalTags = file }
        catalogue = CatalogueInfo(i, source: from, savedAt: date)
        catalogue?.credits = credits
        download = DownloadOrigin(c, at: date)
    }
}
