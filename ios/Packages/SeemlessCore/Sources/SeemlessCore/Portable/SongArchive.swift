import Foundation

/// A ZIP file with songs, as people get and make them: an album from a shop, a folder packed on a PC, whatever a
/// friend sent. Works out what is in it; nothing is unpacked here.
public struct SongArchive {
    /// What a ZIP is for Seemless.
    public enum Kind: Equatable, Sendable { case songs, backup, loops, shared, nothing }

    public struct Song: Sendable {
        public let entry: StreamingZip.Entry
        /// The file's own name, without folders.
        public let fileName: String
        /// A picture lying beside the song ("cover.jpg"), for songs without artwork of their own.
        public let cover: StreamingZip.Entry?
        /// Lyrics lying beside the song (the same name, ".lrc").
        public let lyrics: StreamingZip.Entry?
        public var fileExtension: String { SongArchive.ending(fileName) }
    }

    public let kind: Kind
    /// By folder and name, numbers in their order.
    public let songs: [Song]
    /// Audio Seemless cannot play (WMA, Opus…), by file name.
    public let unplayable: [String]
    /// ZIP files inside this one, by file name. They are not opened.
    public let innerArchives: [String]
    /// Songs are there, but behind a password.
    public var isLocked: Bool { songs.contains { $0.entry.encrypted } }

    /// The endings Seemless plays (the app's decoders read the same ones).
    public static let songExtensions: Set<String> = ["wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "m4a", "mp4", "aac", "adts", "mp3", "ogg", "oga", "alac"]
    static let otherAudio: Set<String> = ["wma", "opus", "ape", "m4p", "m4b", "wv", "mka", "dsf", "dff", "mpc", "tta", "tak", "ac3", "dts", "ra", "amr", "mid", "midi", "webm"]
    static let pictures: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "gif"]
    static let coverNames = ["cover", "folder", "front", "album", "artwork", "albumart"]

    public init(_ zip: StreamingZip.Reader) {
        var found: [(path: [String], entry: StreamingZip.Entry)] = [], bad: [String] = [], inner: [String] = []
        var images: [String: [(name: String, entry: StreamingZip.Entry)]] = [:], lyrics: [String: StreamingZip.Entry] = [:]
        for name in zip.order {
            guard let e = zip.entries[name], let path = Self.path(name), let file = path.last else { continue }
            let folder = path.dropLast().joined(separator: "/").lowercased(), ext = Self.ending(file)
            if Self.songExtensions.contains(ext) { if e.size > 0 { found.append((path, e)) } }
            else if Self.otherAudio.contains(ext) { bad.append(file) }
            else if ext == "zip" { inner.append(file) }
            else if Self.pictures.contains(ext) { images[folder, default: []].append((Self.stem(file).lowercased(), e)) }
            else if ext == "lrc" { lyrics[folder + "/" + Self.stem(file).lowercased()] = e }
        }
        // a picture counts as the cover by its name, or when it is the folder's only one
        var covers: [String: StreamingZip.Entry] = [:]
        for (folder, list) in images {
            covers[folder] = Self.coverNames.lazy.compactMap { n in list.first { $0.name == n } }.first?.entry ?? (list.count == 1 ? list[0].entry : nil)
        }
        songs = found.sorted { a, b in
            let c = a.path.joined(separator: "/").compare(b.path.joined(separator: "/"), options: [.caseInsensitive, .numeric])
            return c != .orderedSame ? c == .orderedAscending : a.entry.name < b.entry.name
        }.map { path, e in
            let file = path[path.count - 1], folders = path.dropLast()
            let folder = folders.joined(separator: "/").lowercased()
            // "Album/CD 1/song" finds "Album/cover.jpg"
            let above = folders.isEmpty ? nil : covers[folders.dropLast().joined(separator: "/").lowercased()]
            return Song(entry: e, fileName: file, cover: covers[folder] ?? above, lyrics: lyrics[folder + "/" + Self.stem(file).lowercased()])
        }
        unplayable = bad; innerArchives = inner

        struct Head: Decodable { let format: String? }
        if zip.entries[LoopArchive.entryName] != nil { kind = .loops }
        else if zip.entries[SharePackage.manifestName] != nil || zip.entries["playlist.json"] != nil && songs.isEmpty { kind = .shared }
        else if let d = try? zip.data("manifest.json", limit: 16 << 20), (try? JSONDecoder().decode(Head.self, from: d))?.format == LibraryBackup.format { kind = .backup }
        else { kind = songs.isEmpty ? .nothing : .songs }
    }

    /// Folders and name; nil for folders themselves and for what macOS and Windows leave in archives.
    private static func path(_ name: String) -> [String]? {
        // some older Windows programs write backslashes
        let s = name.contains("/") ? name : name.replacingOccurrences(of: "\\", with: "/")
        guard !s.hasSuffix("/") else { return nil }
        let p = s.split(separator: "/").map(String.init)
        guard let last = p.last, !last.hasPrefix("."), p.first != "__MACOSX", !p.contains("..") else { return nil }
        return p
    }
    static func ending(_ file: String) -> String { (file as NSString).pathExtension.lowercased() }
    private static func stem(_ file: String) -> String { (file as NSString).deletingPathExtension }

    /// Why there is nothing to import, for the user.
    public var nothingReason: String {
        if !innerArchives.isEmpty { return "There are only other ZIP files inside. Unpack it and open those one by one." }
        if !unplayable.isEmpty { return "The songs inside are in a format Seemless cannot play (\(Self.formats(unplayable)))." }
        return "There are no songs inside."
    }
    /// "OPUS, WMA"
    public static func formats(_ files: [String]) -> String { Set(files.map { ending($0).uppercased() }).sorted().joined(separator: ", ") }
}
