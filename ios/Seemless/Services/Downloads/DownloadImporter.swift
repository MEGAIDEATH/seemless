import Foundation
import UIKit
import SeemlessCore

/// Checks a finished transfer and turns it into a song of the library. Everything happens in a working
/// folder; only a file that passed every check is moved beside the user's music, under the download's own
/// identifier, so nothing that exists is ever overwritten.
enum DownloadImporter {
    struct Places {
        var music: URL
        var artwork: URL
    }

    /// Runs off the main thread. `recent`: songs added to the library since the download was asked for.
    static func run(_ item: DownloadItem, transferred: URL, recent: [Track], places: Places, image: (URL) -> Data?) -> Result<Track, DownloadFailureError> {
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
        let name = "\(item.id.uuidString).\(kind.fileExtension)"
        let file = work.appendingPathComponent(name)
        defer { try? fm.removeItem(at: work) }
        do {
            try? fm.removeItem(at: work)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try fm.moveItem(at: transferred, to: file)
        } catch { return fail(.importFailed(error.localizedDescription)) }

        guard case .success(var track) = LibraryImporter.describe(file, originalName: file, id: item.id, fileName: name, artworkDirectory: work) else { return fail(.damaged) }
        if let f = DownloadCheck.length(wantedMs: item.item.durationMs, gotMs: track.durationMs) { return fail(f) }
        guard playsThrough(file) else { return fail(.damaged) }

        track.applyDownload(item.item, from: item.candidate)
        let art = work.appendingPathComponent("\(item.id.uuidString).img")
        if !track.hasArtwork, let u = item.candidate.artworkURL.flatMap(URL.init(string:)), let d = image(u), UIImage(data: d) != nil {
            track.hasArtwork = (try? d.write(to: art)) != nil
        }
        do {
            // leftovers of an import that was cut off carry this identifier and belong to no song
            func place(_ from: URL, _ to: URL) throws { try? fm.removeItem(at: to); try fm.moveItem(at: from, to: to) }
            try fm.createDirectory(at: places.music, withIntermediateDirectories: true)
            try fm.createDirectory(at: places.artwork, withIntermediateDirectories: true)
            if track.hasArtwork { try place(art, places.artwork.appendingPathComponent(art.lastPathComponent)) }
            try place(file, places.music.appendingPathComponent(name))
        } catch { return fail(.importFailed(error.localizedDescription)) }
        return .success(track)
    }

    /// The transferred file out of the working folder of an import that was cut off.
    static func takeBack(_ work: URL, to transferred: URL) -> Bool {
        let fm = FileManager.default
        guard let name = (try? fm.contentsOfDirectory(atPath: work.path))?.first(where: { !$0.hasSuffix(".img") }) else { return false }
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
