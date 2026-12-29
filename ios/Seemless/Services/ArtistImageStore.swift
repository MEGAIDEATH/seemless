import UIKit
import SeemlessCore

/// Artist photographs: only the picture of the artist's own Wikipedia article, and only when it is on
/// Wikimedia Commons (`WikiSummary.imageURL` is nil otherwise), found through the artist's MusicBrainz
/// entry. Downloaded once, scaled to at most 1400 pixels, kept in Caches (the system may clear it; it is
/// fetched again when the page is next opened with Online Information on). Never part of backups.
final class ArtistImageStore: @unchecked Sendable {
    static let shared = ArtistImageStore()
    private let dir: URL
    private let memory = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    init(directory: URL? = nil) {
        dir = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Seemless/ArtistImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        memory.countLimit = 12
    }

    private func file(_ url: String) -> URL { dir.appendingPathComponent(String(format: "%016llx", Self.hash(url)) + ".jpg") }
    private static func hash(_ s: String) -> UInt64 { var h: UInt64 = 0xcbf2_9ce4_8422_2325; for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }; return h }

    /// The cached picture without any download.
    func cached(_ url: String) -> UIImage? {
        if let m = memory.object(forKey: url as NSString) { return m }
        guard let img = ArtworkStore.decode(file(url), maxPixel: 1400) else { return nil }
        memory.setObject(img, forKey: url as NSString)
        return img
    }

    /// The picture, downloading it when `allowDownload` (Online Information on) and it is not cached.
    func image(_ url: String, allowDownload: Bool) async -> UIImage? {
        if let c = cached(url) { return c }
        guard allowDownload, !BatterySaver.isOn, let remote = URL(string: url), remote.host?.hasSuffix("wikimedia.org") == true else { return nil }
        let target = file(url)
        let task: Task<UIImage?, Never> = lock.withLock {
            if let t = inFlight[url] { return t }
            let t = Task.detached(priority: .utility) { () -> UIImage? in
                var req = URLRequest(url: remote, timeoutInterval: 20)
                req.setValue(SeemlessClient.userAgent(version: OnlineSources.version), forHTTPHeaderField: "User-Agent")
                do {
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200, data.count < 25_000_000 else { return nil }
                    let tmp = target.appendingPathExtension("part")
                    try data.write(to: tmp)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    guard let img = ArtworkStore.decode(tmp, maxPixel: 1400), let jpg = img.jpegData(compressionQuality: 0.85) else { return nil }
                    try jpg.write(to: target, options: .atomic)
                    return img
                } catch {
                    Diagnostics.shared.log.record(.network, "artist picture could not be downloaded", error: error)
                    return nil
                }
            }
            inFlight[url] = t
            return t
        }
        let img = await task.value
        lock.withLock { inFlight[url] = nil }
        if let img { memory.setObject(img, forKey: url as NSString) }
        return img
    }
}

/// The picture at the top of both artist pages: the artist's own from Apple Music, else the free photograph of
/// their Wikipedia article.
enum ArtistPhoto {
    static func load(apple: URL?, wikipedia: String?, allowDownload: Bool) async -> UIImage? {
        if let apple, let i = await RemoteImages.shared.image(apple, maxPixel: 1400) { return i }
        guard let wikipedia else { return nil }
        return await ArtistImageStore.shared.image(wikipedia, allowDownload: allowDownload)
    }
}
