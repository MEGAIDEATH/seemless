import Foundation
import UIKit
import ImageIO
import SeemlessCore

/// Checks a finished transfer and turns it into a song of the library: an AAC file with all its tags. Everything happens in a working
/// folder; only a file that passed every check is moved beside the user's music, under the download's own
/// identifier, so nothing that exists is ever overwritten.
enum MusicFileImporter {
    struct Places {
        var music: URL
        var artwork: URL
    }

    /// Runs off the main thread. `recent`: songs added to the library since the download was asked for.
    /// `library`: every song, to recognise the same recording by its ISRC. `credits` may take a few seconds.
    static func run(_ item: DownloadItem, transferred: URL, recent: [Track], library: [Track] = [], places: Places, credits: (CatalogueItem) -> SongCredits? = { _ in nil },
                    image: (URL) -> Data?) -> Result<Track, DownloadFailureError> {
        let fm = FileManager.default
        func fail(_ f: DownloadFailure) -> Result<Track, DownloadFailureError> { .failure(.init(f)) }
        if OwnedSongs(recent).find(item.item) != nil { return fail(.other("This song was added to your library in the meantime.")) }

        let kind: AudioKind
        switch DownloadCheck.file(transferred, expected: item.candidate) {
        case .success(let k): kind = k
        case .failure(let e): return .failure(e)
        }
        // the decoders choose by file name, so the file gets the ending of what it really is
        let work = transferred.deletingLastPathComponent().appendingPathComponent(item.id.uuidString, isDirectory: true)
        let file = work.appendingPathComponent("\(item.id.uuidString).\(kind.fileExtension)")
        let results = work.appendingPathComponent(resultsFolder, isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        do {
            try? fm.removeItem(at: work)
            try fm.createDirectory(at: results, withIntermediateDirectories: true)
            try fm.moveItem(at: transferred, to: file)
        } catch { return fail(.importFailed(error.localizedDescription)) }

        guard case .success(var track) = LibraryImporter.describe(file, originalName: file, id: item.id, fileName: "\(item.id.uuidString).m4a", artworkDirectory: work) else { return fail(.damaged) }
        if let f = DownloadCheck.length(wantedMs: item.item.durationMs, gotMs: track.durationMs) { return fail(f) }
        guard playsThrough(file) else { return fail(.damaged) }

        let known = credits(item.item)
        if let k = known, let c = TrackMatchingService.sameRecording(k.isrcs, length: track.durationMs, in: library), c != item.id {
            return fail(.other("The same recording is in your library already, under another title or album."))
        }

        let made: AACDownloadService.Output
        do { made = try AACDownloadService.prepare(file, codec: track.format, in: results) }
        catch let e as DownloadFailureError { return .failure(e) } catch { return fail(DownloadQueueManager.failure(error).orImport(error)) }

        track.applyDownload(item.item, from: item.candidate, credits: known)
        track.format = "AAC"; track.sampleRate = made.info.sampleRate; track.channels = made.info.channels; track.bitDepth = nil
        track.download?.convertedFrom = made.convertedFrom; track.download?.bitrate = made.info.bitrate
        let art = work.appendingPathComponent("\(item.id.uuidString).img")
        // the file's own picture, the source's cover, then the release's cover in the Cover Art Archive
        let covers = [item.candidate.artworkURL, known?.releaseId.map { "https://coverartarchive.org/release/\($0)/front-1200" }]
        for u in covers.compactMap({ $0.flatMap(URL.init(string:)) }) where !track.hasArtwork {
            if let d = image(u), UIImage(data: d) != nil { track.hasArtwork = (try? d.write(to: art)) != nil }
        }

        // the finished file: tagged, then opened again as any song of the library would be
        let done = results.appendingPathComponent(track.fileName)
        do {
            var tags = MP4Tags(track, artwork: track.hasArtwork ? embeddable(art) : nil)
            tags.text("\u{A9}lyr", track.lyrics)   // only what the file itself brought along
            try MP4TagWriter.write(tags, from: made.file, to: done)
            let i = try AACDownloadService.verify(done), p = try Decoders.probe(done)
            guard i == made.info else { return fail(.importFailed("The finished file does not hold what was put into it.")) }
            track.durationMs = p.frames * 1000 / Int64(max(p.sampleRate, 1))
            track.fileSize = ((try fm.attributesOfItem(atPath: done.path))[.size] as? NSNumber)?.int64Value ?? 0
        } catch let e as DownloadFailureError { return .failure(e) } catch { return fail(DownloadQueueManager.failure(error).orImport(error)) }
        if let f = DownloadCheck.length(wantedMs: item.item.durationMs, gotMs: track.durationMs) { return fail(f) }
        guard playsThrough(done) else { return fail(.importFailed("The finished file cannot be played to the end.")) }

        do {
            // leftovers of an import that was cut off carry this identifier and belong to no song
            func place(_ from: URL, _ to: URL) throws { try? fm.removeItem(at: to); try fm.moveItem(at: from, to: to) }
            try fm.createDirectory(at: places.music, withIntermediateDirectories: true)
            try fm.createDirectory(at: places.artwork, withIntermediateDirectories: true)
            if track.hasArtwork { try place(art, places.artwork.appendingPathComponent(art.lastPathComponent)) }
            try place(done, places.music.appendingPathComponent(track.fileName))
        } catch { return fail(.importFailed(error.localizedDescription)) }
        return .success(track)
    }

    private static let resultsFolder = "Results"

    /// JPEG or PNG of a sensible size: pictures of other kinds or many megabytes are made into a JPEG.
    private static func embeddable(_ art: URL) -> Data? {
        guard let d = try? Data(contentsOf: art) else { return nil }
        if d.count < 2_000_000, d.starts(with: [0xFF, 0xD8, 0xFF]) || d.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return d }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1400, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: i).jpegData(compressionQuality: 0.9)
    }

    /// The transferred file out of the working folder of an import that was cut off.
    static func takeBack(_ work: URL, to transferred: URL) -> Bool {
        let fm = FileManager.default
        guard let name = (try? fm.contentsOfDirectory(atPath: work.path))?.first(where: { !$0.hasSuffix(".img") && $0 != resultsFolder }) else { return false }
        return (try? fm.moveItem(at: work.appendingPathComponent(name), to: transferred)) != nil
    }

    /// Decodes a little in the middle and just before the end: a cut-off file opens fine but has no sound there.
    static func playsThrough(_ url: URL) -> Bool {
        guard let src = try? Decoders.open(url) else { return false }
        defer { src.close() }
        let total = src.totalFrames, rate = Int64(max(src.sampleRate, 1))
        guard total > 0 else { return true }   // counted by decoding all of it already
        var buffer = [Float](repeating: 0, count: 1024 * max(src.channels, 1))
        for at in [total / 2, max(0, total - rate * 2)] {
            guard (try? src.seek(to: at)) != nil,
                  let n = try? buffer.withUnsafeMutableBufferPointer({ try src.read(into: $0.baseAddress!, maxFrames: 1024) }), n > 0 else { return false }
        }
        return true
    }

    /// A cover from the download's source (a few megabytes at most). Not on the main thread.
    static func fetchImage(_ url: URL) -> Data? {
        let done = DispatchSemaphore(value: 0)
        var out: Data?
        let task = URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 20)) { d, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200, let d, d.count < 15_000_000 { out = d }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + 25) == .timedOut { task.cancel(); return nil }
        return out
    }
}

private extension DownloadFailure {
    /// A full device is named as such; any other problem of the conversion is a failed import.
    func orImport(_ e: Error) -> DownloadFailure {
        if case .storage = self { return self }
        return .importFailed((e as? LocalizedError)?.errorDescription ?? e.localizedDescription)
    }
}
