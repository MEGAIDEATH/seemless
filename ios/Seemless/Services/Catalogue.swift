import Foundation
import SeemlessCore

/// Apple's public catalogue, shared by the charts, the search and the Apple Music links.
enum Catalogue {
    static let shared: AppleMusicCatalogService = {
        if UITestCatalogue.isActive { return AppleMusicCatalogService(http: UITestCatalogue.http, cache: nil, country: "US") }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/Catalogue", isDirectory: true)
        let cache = ResponseCache(directory: dir)
        DispatchQueue.global(qos: .utility).async { cache.trim(maxBytes: 30_000_000) }
        return AppleMusicCatalogService(http: URLSessionFetcher(), cache: cache, country: Locale.current.region?.identifier ?? "US")
    }()
}

/// Earlier versions had a download manager. Its queue and unfinished transfers are of no use any more; the songs it
/// had finished are in the library and stay there.
enum OldDownloads {
    static func clear(library: URL) {
        let folder = library.appendingPathComponent("Downloads", isDirectory: true), fm = FileManager.default
        let own = ["queue.json", "history.json", "Incoming", "Paused"].map { folder.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
        guard !own.isEmpty else { return }
        // transfers that iOS still carries on for the app
        URLSession(configuration: .background(withIdentifier: "io.github.megaideath.seemless.downloads")).invalidateAndCancel()
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for u in own + [caches.appendingPathComponent("Seemless/Downloads"), caches.appendingPathComponent("Seemless/FreeMusic")] { try? fm.removeItem(at: u) }
        if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
    }
}
