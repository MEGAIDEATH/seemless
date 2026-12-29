import Foundation

/// The folder iPhones exchange their documents in:
///
///     Seemless Sync/devices/<device>/songs.json, profile.json, artists.json, listens-2026-12.json …
///     Seemless Sync/pictures/<digest>.img
///
/// A device writes only in its own folder; pictures are named after their content, so writing one twice
/// changes nothing. Reading and writing are passed in, because on an iPhone both must be coordinated with
/// iCloud Drive.
public struct SyncFolder {
    public static let name = "Seemless Sync"
    public let root: URL
    let read: (URL) throws -> Data
    let write: (Data, URL) throws -> Void

    public init(root: URL, read: @escaping (URL) throws -> Data = { try Data(contentsOf: $0) }, write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.root = root; self.read = read; self.write = write
    }

    /// The folder to use for the one the user chose: that folder when it is a sync folder already, else one
    /// inside it, so Seemless never writes among the user's own files.
    public static func root(for chosen: URL) -> URL {
        let fm = FileManager.default
        if chosen.lastPathComponent == name || fm.fileExists(atPath: chosen.appendingPathComponent("devices").path) { return chosen }
        return chosen.appendingPathComponent(name, isDirectory: true)
    }

    private var devices: URL { root.appendingPathComponent("devices", isDirectory: true) }
    private var pictures: URL { root.appendingPathComponent("pictures", isDirectory: true) }

    /// Names in a folder; files iCloud has not downloaded yet are listed as ".name.icloud".
    private func names(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).compactMap { n in
            if n.hasPrefix("."), n.hasSuffix(".icloud") { return String(n.dropFirst().dropLast(7)) }
            return n.hasPrefix(".") ? nil : n
        }.sorted()
    }

    public struct Others { public var documents: [SyncDocument] = []; public var names: [String] = []; public var problems: [String] = []
        /// The pictures the other devices' documents name.
        public var pictures: Set<String> { SyncFolder.pictures(in: documents) } }

    /// What the other devices published. A device with a file that cannot be read is left out as a whole
    /// (half of its documents could look like deletions of the rest) and reported.
    public func others(than device: String) -> Others {
        var out = Others()
        for d in names(devices) where d != device {
            let files = names(devices.appendingPathComponent(d)).filter { $0.hasSuffix(".json") }
            guard !files.isEmpty else { continue }
            do {
                let docs = try files.map { try SyncDocument.decode(try read(devices.appendingPathComponent(d).appendingPathComponent($0))) }
                out.documents += docs
                out.names.append(docs.first?.deviceName ?? d)
            } catch { out.problems.append(error.localizedDescription) }
        }
        return out
    }

    /// Writes this device's documents that differ from what it wrote last. Returns the digests to remember.
    public func publish(_ documents: [String: SyncDocument], device: String, written: [String: String]) throws -> [String: String] {
        let dir = devices.appendingPathComponent(device, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let here = Set(names(dir))
        var out: [String: String] = [:]
        for (n, doc) in documents.sorted(by: { $0.key < $1.key }) {
            let file = n + ".json", data = try doc.encoded()
            var h = StreamingZip.Digest(); h.update(data)
            let digest = h.sha256Hex()
            if written[n] != digest || !here.contains(file) { try write(data, dir.appendingPathComponent(file)) }
            out[n] = digest
        }
        // months without listens any more (the history was cleared)
        for f in here where f.hasSuffix(".json") && documents[String(f.dropLast(5))] == nil {
            try write(try SyncDocument(device: device, deviceName: documents.values.first?.deviceName ?? "", appVersion: documents.values.first?.appVersion ?? "").encoded(), dir.appendingPathComponent(f))
        }
        return out
    }

    public func hasPicture(_ digest: String, in known: Set<String>) -> Bool { known.contains(digest + ".img") }
    public func pictureNames() -> Set<String> { Set(names(pictures)) }
    public func picture(_ digest: String) throws -> Data { try read(pictures.appendingPathComponent(digest + ".img")) }
    public func addPicture(_ digest: String, _ data: Data) throws {
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try write(data, pictures.appendingPathComponent(digest + ".img"))
    }
    /// Removes the pictures no iPhone's documents name any more (songs' pictures of earlier versions, replaced ones).
    /// One that was still wanted is put back by the iPhone that has it. Returns how many went.
    @discardableResult public func removePictures(except used: Set<String>) -> Int {
        var n = 0
        for f in names(pictures) where f.hasSuffix(".img") && !used.contains(String(f.dropLast(4))) {
            for u in [pictures.appendingPathComponent(f), pictures.appendingPathComponent(".\(f).icloud")] where (try? FileManager.default.removeItem(at: u)) != nil { n += 1 }
        }
        return n
    }
    /// The pictures these documents name: the profile's and those chosen for playlists. An older Seemless names songs' too.
    public static func pictures(in documents: [SyncDocument]) -> Set<String> {
        struct Named: Decodable { var picture: String? }
        var out = Set<String>()
        for d in documents { for (k, e) in d.entries {
            if k == "profile/photo" { if let v = SyncValues.value(e.value, String.self) { out.insert(v) } }
            else if k.hasPrefix("playlist/") || k.hasSuffix("/artwork"), let p = SyncValues.value(e.value, Named.self)?.picture { out.insert(p) }
        } }
        return out
    }

    /// Writes this iPhone's readable list of songs beside the documents, when it changed. Returns the digest to remember.
    public func writeSongList(_ data: Data, deviceName: String, last: String?) throws -> String {
        let name = SyncSongList.fileName(deviceName), digest = Self.pictureDigest(data)
        if last != digest || !names(root).contains(name) { try write(data, root.appendingPathComponent(name)) }
        return digest
    }
    public static func pictureDigest(_ data: Data) -> String { var h = StreamingZip.Digest(); h.update(data); return String(h.sha256Hex().prefix(32)) }
}

/// What this iPhone remembers about its synchronization (sync.json beside the library, never in a backup).
public struct SyncMemory: Codable, Equatable, Sendable {
    public var enabled = false
    public var bookmark: Data?
    public var folderName: String?
    public var ledger = SyncLedger()
    public var written: [String: String] = [:]
    public var lastSuccess: Date?
    public var otherDevices: [String] = []
    /// The iPhone this file belongs to: a copy that arrives on another one (an iCloud or Finder restore of the
    /// whole phone) must not write as the same device.
    public var owner: String?
    /// Picture file → its size, date and digest, so a picture is read once.
    public struct Picture: Codable, Equatable, Sendable {
        public var size: Int; public var modified: Double; public var digest: String
        public init(size: Int, modified: Double, digest: String) { self.size = size; self.modified = modified; self.digest = digest }
    }
    public var pictures: [String: Picture] = [:]
    /// The digest of the song list written last.
    public var songList: String?
    /// Whether missing pictures are looked up on the internet; nil = as it comes: yes.
    public var findsPictures: Bool?
    public init() {}
    public static func load(_ url: URL) -> SyncMemory { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.seemless.decode(SyncMemory.self, from: $0) } ?? SyncMemory() }
    public func save(_ url: URL) throws { try JSONEncoder.seemless.encode(self).write(to: url, options: .atomic) }
}
