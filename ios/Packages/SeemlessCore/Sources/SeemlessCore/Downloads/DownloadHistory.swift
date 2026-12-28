import Foundation

/// Every song that was downloaded, newest first. It outlives the queue's Completed list, and the song itself.
public struct DownloadHistory: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        /// The identifier the song got in the library.
        public let id: UUID
        public let item: CatalogueItem
        /// The file it was made from, so that it can be fetched again.
        public let candidate: SourceCandidate
        public let date: Date
        public init(id: UUID, item: CatalogueItem, candidate: SourceCandidate, date: Date) {
            self.id = id; self.item = item; self.candidate = candidate
            self.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        }
    }
    public static let limit = 1000
    public private(set) var entries: [Entry]
    public init(entries: [Entry] = []) { self.entries = entries }

    public mutating func add(_ i: DownloadItem) {
        entries.removeAll { $0.id == i.id }
        entries.insert(Entry(id: i.id, item: i.item, candidate: i.candidate, date: i.finishedAt ?? Date()), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }
    public mutating func clear() { entries = [] }

    public static func load(_ url: URL) -> DownloadHistory {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.seemless.decode(DownloadHistory.self, from: $0) } ?? DownloadHistory()
    }
    public func save(to url: URL) throws { try JSONEncoder.seemless.encode(self).write(to: url, options: .atomic) }
}
