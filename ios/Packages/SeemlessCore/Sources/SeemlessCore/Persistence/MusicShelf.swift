import Foundation

/// Where a song's file belongs in Files: `Artist/Album/01 Title.m4a`, inside the Music folder of Seemless.
public enum MusicShelf {
    public struct Place: Equatable, Sendable {
        public let artist: String, album: String
        /// The file's name without its ending.
        public let stem: String
        var folder: String { artist + "/" + album }
    }

    public static func place(for t: Track) -> Place {
        func text(_ s: String?) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        let artist = text(t.primaryArtist) ?? text(t.albumArtist) ?? text(t.artist).map { PrimaryArtist.ordered(PrimaryArtist.withoutFeaturing($0))[0] }
        var stem = safe(t.title, or: "Untitled")
        if let n = t.trackNumber, n > 0 {
            let disc = (t.discNumber ?? 1) > 1 || (t.discTotal ?? 1) > 1 ? "\(max(t.discNumber ?? 1, 1))-" : ""
            stem = disc + (n < 10 ? "0\(n)" : "\(n)") + " " + stem
        }
        return Place(artist: safe(artist, or: "Unknown Artist"), album: safe(t.album, or: "Unknown Album"), stem: stem)
    }

    /// A name that iPhone, Mac and Windows all accept for one file or folder.
    static func safe(_ s: String?, or fallback: String) -> String {
        var out = String.UnicodeScalarView()
        for u in (s ?? "").precomposedStringWithCanonicalMapping.unicodeScalars {
            switch u {
            case "/", "\\", "|", ":": out.append("-")
            case "\"": out.append("'")
            case "*", "?", "<", ">": break
            default: out.append(CharacterSet.controlCharacters.contains(u) ? " " : u)
            }
        }
        var x = String(out).split(separator: " ").joined(separator: " ")
        // file systems count bytes; this leaves room for a number, an ending and Seemless's working copies
        while x.utf8.count > 180 { x.removeLast() }
        while let c = x.last, c == "." || c == " " { x.removeLast() }     // Windows drops these
        while let c = x.first, c == "." || c == " " { x.removeFirst() }   // a leading dot hides the file
        return x.isEmpty ? fallback : x
    }

    /// Whether `path` is already where `p` says, also as "Title (2)".
    static func isInPlace(_ path: String, _ p: Place) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0].lowercased() == p.artist.lowercased(), parts[1].lowercased() == p.album.lowercased() else { return false }
        let stem = (parts[2] as NSString).deletingPathExtension
        guard stem != p.stem else { return true }
        guard stem.hasPrefix(p.stem + " ("), stem.hasSuffix(")") else { return false }
        return Int(stem.dropFirst(p.stem.count + 2).dropLast()) != nil
    }

    /// `Artist` when a folder `ARTIST` is there already: both are one folder on a computer.
    static func existing(_ name: String, in folder: URL) -> String {
        // read from the folder itself: asking for a name finds other spellings too on some file systems
        let there = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return there.contains(name) ? name : there.first { $0.lowercased() == name.lowercased() } ?? name
    }
}

/// Where the library's own music files are. `Track.fileName` with a folder in it is a path in `files`, the folder the user
/// sees in Files; a bare name is in `inbox`, where new files arrive until they are put in their place.
public struct MusicPlaces: Sendable {
    public let inbox: URL
    public let files: URL?
    public init(inbox: URL, files: URL?) { self.inbox = inbox; self.files = files }
    public func url(_ fileName: String) -> URL {
        guard let files, fileName.contains("/") else { return inbox.appendingPathComponent(fileName) }
        return files.appendingPathComponent(fileName)
    }
}

extension LibraryStore {
    /// Moves songs' files to Artist/Album/Title in the folder the user sees and notes where they are. Without `only`: every
    /// song that is not where its information says. A file that cannot be moved stays where it is and plays from there.
    /// Never call it for songs that may be playing. Returns how many were moved; save the library afterwards.
    @discardableResult
    public func shelve(only: Set<UUID>? = nil, problem: (Error) -> Void = { _ in }) -> Int {
        guard let root = places.files else { return 0 }
        let fm = FileManager.default
        var owned: Set<String>?, moved = 0
        for t in tracks where !t.isFromFolder && !t.isPlaceholder && only?.contains(t.id) != false {
            let p = MusicShelf.place(for: t)
            if MusicShelf.isInPlace(t.fileName, p) { continue }
            let from = fileURL(for: t)
            guard fm.fileExists(atPath: from.path) else { continue }
            let ext = from.pathExtension
            do {
                let artist = MusicShelf.existing(p.artist, in: root)
                let album = MusicShelf.existing(p.album, in: root.appendingPathComponent(artist))
                let folder = artist + "/" + album
                try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
                var n = 1, path = ""
                while true {
                    path = folder + "/" + p.stem + (n > 1 ? " (\(n))" : "") + (ext.isEmpty ? "" : "." + ext)
                    let there = root.appendingPathComponent(path)
                    guard fm.fileExists(atPath: there.path) else { break }
                    // left by an import that was cut off: the very same file, and no song has it
                    if owned == nil { owned = Set(tracks.map(\.fileName)) }
                    if !owned!.contains(path), fm.contentsEqual(atPath: there.path, andPath: from.path) { try fm.removeItem(at: there); break }
                    n += 1
                }
                try fm.moveItem(at: from, to: root.appendingPathComponent(path))
                update(t.id) { $0.fileName = path }
                owned?.insert(path)
                prune(t.fileName)
                moved += 1
            } catch { problem(error) }
        }
        return moved
    }

    /// Finds the files of songs that are not where they were: moved or renamed in Files, or moved by Seemless just before it was
    /// ended. Returns how many were found; save the library afterwards.
    @discardableResult
    public func findMoved() -> Int {
        guard let root = places.files else { return 0 }
        let fm = FileManager.default
        let missing = tracks.filter { !$0.isFromFolder && !$0.isPlaceholder && !fm.fileExists(atPath: fileURL(for: $0).path) }
        guard !missing.isEmpty else { return 0 }
        let owned = Set(tracks.map(\.fileName))
        var free: [Int64: [String]] = [:]
        for path in (try? fm.subpathsOfDirectory(atPath: root.path)) ?? [] where !owned.contains(path) && !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            guard let a = try? fm.attributesOfItem(atPath: root.appendingPathComponent(path).path), a[.type] as? FileAttributeType == .typeRegular, let s = (a[.size] as? NSNumber)?.int64Value else { continue }
            free[s, default: []].append(path)
        }
        var found = 0
        for t in missing {
            let ext = (t.fileName as NSString).pathExtension.lowercased()
            let same = (free[t.fileSize] ?? []).filter { ($0 as NSString).pathExtension.lowercased() == ext }
            guard !same.isEmpty else { continue }
            let names = [(t.fileName as NSString).lastPathComponent, MusicShelf.place(for: t).stem + "." + ext]
            let hit = same.first { p in t.contentHash.map { $0 == (try? FileIdentity.quickHash(root.appendingPathComponent(p))) } ?? false }
                ?? same.first { names.contains(($0 as NSString).lastPathComponent) }
            guard let hit else { continue }
            // a file directly in the Music folder has no folder in its name
            update(t.id) { $0.fileName = hit.contains("/") ? hit : "./" + hit }
            free[t.fileSize]?.removeAll { $0 == hit }
            found += 1
        }
        return found
    }

    /// Deletes one of Seemless's own files, and the album's and artist's folder when nothing is left in them.
    public func discard(_ fileName: String) {
        try? FileManager.default.removeItem(at: places.url(fileName))
        prune(fileName)
    }

    private func prune(_ fileName: String) {
        guard let root = places.files else { return }
        var parts = fileName.split(separator: "/").map(String.init).filter { $0 != "." }
        parts = Array(parts.dropLast())
        while !parts.isEmpty {
            let f = root.appendingPathComponent(parts.joined(separator: "/"))
            guard let inside = try? FileManager.default.contentsOfDirectory(atPath: f.path), inside.allSatisfy({ $0 == ".DS_Store" }) else { return }
            try? FileManager.default.removeItem(at: f)
            parts.removeLast()
        }
    }
}
