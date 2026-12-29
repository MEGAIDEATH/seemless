import AVFoundation
import SeemlessCore

/// Copies a user-chosen audio file into Seemless's own storage, checks that it decodes, and reads its
/// tags and artwork. Files are copied (not referenced) so saved loops keep working after the original
/// is moved or deleted in Files.
enum LibraryImporter {
    enum ImportError: LocalizedError {
        case unsupportedType(String)
        case copyFailed(String)
        case undecodable(String)
        var errorDescription: String? {
            switch self {
            case .unsupportedType(let ext): return "“.\(ext)” files are not supported. Seemless plays FLAC, WAV, AIFF, ALAC, AAC/M4A, MP3 and Ogg Vorbis."
            case .copyFailed(let s): return "The file could not be copied: \(s)"
            case .undecodable(let s): return "The file could not be decoded: \(s)"
            }
        }
    }

    static func importFile(_ url: URL, musicDirectory: URL, artworkDirectory: URL) -> Result<Track, Error> {
        let ext = url.pathExtension.lowercased()
        guard Decoders.supportedExtensions.contains(ext) else { return .failure(ImportError.unsupportedType(ext.isEmpty ? "?" : ext)) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let id = UUID()
        let fileName = "\(id.uuidString).\(ext)"
        let dest = musicDirectory.appendingPathComponent(fileName)
        do {
            var coordError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { readURL in
                do { try FileManager.default.copyItem(at: readURL, to: dest) } catch { copyError = error }
            }
            if let e = coordError ?? copyError { throw e }
        } catch {
            return .failure(ImportError.copyFailed(error.localizedDescription))
        }

        switch describe(dest, originalName: url, id: id, fileName: fileName, artworkDirectory: artworkDirectory) {
        case .success(let t): return .success(t)
        case .failure(let e): try? FileManager.default.removeItem(at: dest); return .failure(e)
        }
    }

    /// Moves a file Seemless unpacked or received into its own storage (nothing is copied, so it needs no room twice).
    /// `named`: what the file was called, for its ending and for songs without a title.
    static func adopt(_ file: URL, named: String, musicDirectory: URL, artworkDirectory: URL) -> Result<Track, Error> {
        let original = URL(fileURLWithPath: "/").appendingPathComponent(named), ext = original.pathExtension.lowercased()
        guard Decoders.supportedExtensions.contains(ext) else { return .failure(ImportError.unsupportedType(ext.isEmpty ? "?" : ext)) }
        let id = UUID(), fileName = "\(id.uuidString).\(ext)", dest = musicDirectory.appendingPathComponent(fileName)
        do { try FileManager.default.moveItem(at: file, to: dest) } catch { return .failure(ImportError.copyFailed(error.localizedDescription)) }
        let r = describe(dest, originalName: original, id: id, fileName: fileName, artworkDirectory: artworkDirectory)
        if case .failure = r { try? FileManager.default.removeItem(at: dest) }
        return r
    }

    /// A song played where it is, from one of the user's music folders (not copied). `url` must be
    /// accessible (its folder's security scope started).
    static func describeInPlace(_ url: URL, folderId: UUID, relativePath: String, artworkDirectory: URL) -> Result<Track, Error> {
        let ext = url.pathExtension.lowercased()
        guard Decoders.supportedExtensions.contains(ext) else { return .failure(ImportError.unsupportedType(ext.isEmpty ? "?" : ext)) }
        let id = UUID()
        return describe(url, originalName: url, id: id, fileName: "folder-\(id.uuidString).\(ext)", artworkDirectory: artworkDirectory).map { t in
            var x = t; x.folderId = folderId; x.relativePath = relativePath; return x
        }
    }

    /// The tags Seemless reads itself (see `FileTags`).
    static func tags(of url: URL) -> TrackTags? {
        guard ["ogg", "oga"].contains(url.pathExtension.lowercased()) else { return TagRefresh.read(url) }
        guard let v = try? VorbisSource(url: url) else { return nil }
        defer { v.close() }
        var t = TrackTags(); t.apply(vorbisComments: v.comments)
        return t
    }

    /// Checks that a file decodes and reads its tags and artwork.
    static func describe(_ dest: URL, originalName url: URL, id: UUID, fileName: String, artworkDirectory: URL) -> Result<Track, Error> {
        let ext = dest.pathExtension.lowercased()
        let probe: (sampleRate: Int, channels: Int, frames: Int64, format: String)
        do { probe = try Decoders.probe(dest) } catch {
            return .failure(ImportError.undecodable((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
        }

        var tags = self.tags(of: dest) ?? TrackTags()
        var bitDepth: Int?
        if ext == "flac" { bitDepth = FlacTags.read(url: dest)?.1?.bitsPerSample }
        // artwork and lyrics of MP3 and M4A files, and whatever Seemless's own reader did not find
        else if ext != "ogg", ext != "oga" { tags.fill(from: AssetTags.read(dest)) }
        if ext == "wav" || ext == "aif" || ext == "aiff" { bitDepth = (try? AVAudioFile(forReading: dest))?.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int }

        var hasArt = false
        if let art = tags.artwork, !art.isEmpty {
            hasArt = (try? art.write(to: artworkDirectory.appendingPathComponent("\(id.uuidString).img"))) != nil
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
        let codec = probe.format.components(separatedBy: ",").first ?? ext.uppercased()
        let title = tags.title ?? url.deletingPathExtension().lastPathComponent
        let track = Track(id: id, fileName: fileName, title: title, artist: tags.artist, album: tags.album, albumArtist: tags.albumArtist,
                          genre: tags.genre, trackNumber: tags.trackNumber, discNumber: tags.discNumber, year: tags.year,
                          durationMs: probe.frames * 1000 / Int64(max(probe.sampleRate, 1)), format: codec,
                          sampleRate: probe.sampleRate, channels: probe.channels, bitDepth: bitDepth, fileSize: size, hasArtwork: hasArt)
        var withLyrics = track
        withLyrics.take(tags)
        withLyrics.lyrics = tags.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        // ReplayGain tags are used instead of measuring, as on Android (ReplayGain 2 refers to -18 LUFS)
        if let g = tags.replayGainTrack { withLyrics.loudness = LoudnessNormalization.fromReplayGain(gainDb: g, peakLinear: tags.replayGainTrackPeak) }
        return .success(withLyrics)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Tags for files Core Audio reads (MP3/ID3, M4A/iTunes, AIFF, WAV) via AVFoundation.
enum AssetTags {
    private final class Box { var tags = TrackTags() }

    static func read(_ url: URL) -> TrackTags {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let asset = AVURLAsset(url: url)
            if let items = try? await asset.load(.commonMetadata) {
                for item in items {
                    guard let key = item.commonKey else { continue }
                    switch key {
                    case .commonKeyTitle: box.tags.title = try? await item.load(.stringValue)
                    case .commonKeyArtist: box.tags.artist = try? await item.load(.stringValue)
                    case .commonKeyAlbumName: box.tags.album = try? await item.load(.stringValue)
                    case .commonKeyType: if let g = try? await item.load(.stringValue) { box.tags.genres = Genres.split(g); box.tags.genre = box.tags.genres.first }
                    case .commonKeyCreationDate:
                        if let s = try? await item.load(.stringValue) { box.tags.year = Int(s.prefix(4)); box.tags.dates.release = SongDates.normalize(s) }
                    case .commonKeyArtwork: box.tags.artwork = try? await item.load(.dataValue)
                    default: break
                    }
                }
            }
            if let l = try? await asset.load(.lyrics) { box.tags.lyrics = l }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 10)
        return box.tags
    }
}
