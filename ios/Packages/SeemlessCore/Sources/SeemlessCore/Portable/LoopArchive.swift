import Foundation

// Port of core/portable/LoopArchive.kt: the cross-platform loop export (format "seemless-loops",
// schema 1) — a ZIP with seemless-loops.json and a README; no audio, no file paths — and the import
// planner that decides, before anything changes, what an import would do for every entry.

public enum LoopSelectionType: String, Codable, Sendable {
    case manual = "MANUAL", autoSelected = "AUTO_SELECTED", autoDefault = "AUTO_DEFAULT"
}

public enum LoopArchive {
    public static let format = "seemless-loops"
    public static let schemaVersion = 1
    public static let entryName = "seemless-loops.json"

    public struct Identity: Codable, Equatable, Sendable {
        public var contentHash: String?
        public var fileSize: Int64
        public var container: String?
        public var codec: String?
        public var sampleRate: Int
        public var channels: Int
        public var bitDepth: Int?
        public var totalFrames: Int64?
        public var durationMs: Int64
        public init(contentHash: String?, fileSize: Int64, container: String?, codec: String?, sampleRate: Int, channels: Int, bitDepth: Int?, totalFrames: Int64?, durationMs: Int64) {
            self.contentHash = contentHash; self.fileSize = fileSize; self.container = container; self.codec = codec; self.sampleRate = sampleRate
            self.channels = channels; self.bitDepth = bitDepth; self.totalFrames = totalFrames; self.durationMs = durationMs
        }
    }
    public struct Metadata: Codable, Equatable, Sendable {
        public var title: String, artist: String?, album: String?, albumArtist: String?, trackNumber: Int?, discNumber: Int?, year: Int?, fileName: String?
        public init(title: String, artist: String?, album: String?, albumArtist: String?, trackNumber: Int?, discNumber: Int?, year: Int?, fileName: String?) {
            self.title = title; self.artist = artist; self.album = album; self.albumArtist = albumArtist; self.trackNumber = trackNumber
            self.discNumber = discNumber; self.year = year; self.fileName = fileName
        }
    }
    public struct Loop: Codable, Equatable, Sendable {
        public var selection: LoopSelectionType
        public var sampleRate: Int
        public var startFrame: Int64
        public var endFrame: Int64
        public var crossfadeMs: Int
        public var correlation: Double
        public var score: Double?
        public var algorithmVersion: Int
        public var signatureA: [Float]?
        public var signatureB: [Float]?
        public init(selection: LoopSelectionType, sampleRate: Int, startFrame: Int64, endFrame: Int64, crossfadeMs: Int, correlation: Double, score: Double?,
                    algorithmVersion: Int, signatureA: [Float]? = nil, signatureB: [Float]? = nil) {
            self.selection = selection; self.sampleRate = sampleRate; self.startFrame = startFrame; self.endFrame = endFrame; self.crossfadeMs = crossfadeMs
            self.correlation = correlation; self.score = score; self.algorithmVersion = algorithmVersion; self.signatureA = signatureA; self.signatureB = signatureB
        }
        public func rescaled(_ rate: Int) -> Loop {
            guard rate != sampleRate else { return self }
            var l = self
            l.startFrame = startFrame * Int64(rate) / Int64(sampleRate); l.endFrame = endFrame * Int64(rate) / Int64(sampleRate); l.sampleRate = rate
            return l
        }
    }
    public struct Normalization: Codable, Equatable, Sendable {
        public var integratedLufs: Double, truePeakDb: Double, version: Int
        public init(integratedLufs: Double, truePeakDb: Double, version: Int) { self.integratedLufs = integratedLufs; self.truePeakDb = truePeakDb; self.version = version }
    }
    public struct Entry: Codable, Equatable, Sendable {
        public var identity: Identity
        public var metadata: Metadata
        public var unloopable: Bool
        public var loop: Loop?
        public var normalization: Normalization?
        public init(identity: Identity, metadata: Metadata, unloopable: Bool, loop: Loop?, normalization: Normalization?) {
            self.identity = identity; self.metadata = metadata; self.unloopable = unloopable; self.loop = loop; self.normalization = normalization
        }
    }
    public struct Scope: Codable, Equatable, Sendable { public var kind: String; public var name: String?; public init(kind: String, name: String?) { self.kind = kind; self.name = name } }
    public struct Archive: Equatable, Sendable {
        public var schemaVersion: Int, exportedAt: Date, appVersion: String, platform: String, scope: Scope, entries: [Entry]
        public init(schemaVersion: Int = LoopArchive.schemaVersion, exportedAt: Date, appVersion: String, platform: String = "iOS", scope: Scope, entries: [Entry]) {
            self.schemaVersion = schemaVersion; self.exportedAt = exportedAt; self.appVersion = appVersion; self.platform = platform; self.scope = scope; self.entries = entries
        }
    }

    public struct FormatError: Error, LocalizedError { public let message: String; public var errorDescription: String? { message } }

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.string(from: d)
    }

    public static func toJson(_ a: Archive) -> Data {
        func n<T>(_ v: T?) -> Any { v.map { $0 as Any } ?? NSNull() }
        let tracks: [[String: Any]] = a.entries.map { e in
            let id = e.identity, md = e.metadata
            var t: [String: Any] = [
                "identity": ["contentHash": n(id.contentHash), "fileSize": id.fileSize, "container": n(id.container), "codec": n(id.codec),
                             "sampleRate": id.sampleRate, "channels": id.channels, "bitDepth": n(id.bitDepth), "totalFrames": n(id.totalFrames), "durationMs": id.durationMs],
                "metadata": ["title": md.title, "artist": n(md.artist), "album": n(md.album), "albumArtist": n(md.albumArtist), "trackNumber": n(md.trackNumber),
                             "discNumber": n(md.discNumber), "year": n(md.year), "fileName": n(md.fileName)],
                "unloopable": e.unloopable,
            ]
            t["loop"] = e.loop.map { l -> Any in
                ["selection": l.selection.rawValue, "sampleRate": l.sampleRate, "startFrame": l.startFrame, "endFrame": l.endFrame,
                 "startMs": l.startFrame * 1000 / Int64(l.sampleRate), "endMs": l.endFrame * 1000 / Int64(l.sampleRate), "crossfadeMs": l.crossfadeMs,
                 "correlation": l.correlation, "score": n(l.score), "algorithmVersion": l.algorithmVersion,
                 "signatureA": n(l.signatureA?.map { (Double($0) * 10 + 0.5).rounded(.down) / 10 }), "signatureB": n(l.signatureB?.map { (Double($0) * 10 + 0.5).rounded(.down) / 10 })]
            } ?? NSNull()
            t["normalization"] = e.normalization.map { ["integratedLufs": $0.integratedLufs, "truePeakDb": $0.truePeakDb, "version": $0.version] as Any } ?? NSNull()
            return t
        }
        let root: [String: Any] = ["format": format, "schemaVersion": a.schemaVersion, "exportedAt": iso(a.exportedAt),
                                   "app": ["name": "Seemless", "version": a.appVersion, "platform": a.platform],
                                   "scope": ["kind": a.scope.kind, "name": n(a.scope.name)], "tracks": tracks]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    public static func fromJson(_ data: Data) throws -> Archive {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw FormatError(message: "The export is not valid JSON.") }
        guard root["format"] as? String == format else { throw FormatError(message: "This file is not a Seemless loop export.") }
        guard let version = (root["schemaVersion"] as? NSNumber)?.intValue else { throw FormatError(message: "The export has no schema version.") }
        if version > schemaVersion { throw FormatError(message: "This export was made by a newer Seemless (format \(version)). Update Seemless to import it.") }
        func str(_ o: [String: Any], _ k: String) -> String? { o[k] as? String }
        func int(_ o: [String: Any], _ k: String) -> Int? { (o[k] as? NSNumber)?.intValue }
        func long(_ o: [String: Any], _ k: String) -> Int64? { (o[k] as? NSNumber)?.int64Value }
        func dbl(_ o: [String: Any], _ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
        func floats(_ o: [String: Any], _ k: String) -> [Float]? { (o[k] as? [NSNumber])?.map { $0.floatValue } }
        let entries: [Entry] = (root["tracks"] as? [[String: Any]] ?? []).compactMap { t in
            guard let id = t["identity"] as? [String: Any], let md = t["metadata"] as? [String: Any] else { return nil }
            let loop: Loop? = (t["loop"] as? [String: Any]).flatMap { x in
                guard let sel = str(x, "selection").flatMap(LoopSelectionType.init(rawValue:)), let rate = int(x, "sampleRate"), rate > 0,
                      let s = long(x, "startFrame"), let e = long(x, "endFrame") else { return nil }
                return Loop(selection: sel, sampleRate: rate, startFrame: s, endFrame: e, crossfadeMs: int(x, "crossfadeMs") ?? 60, correlation: dbl(x, "correlation") ?? 0,
                            score: dbl(x, "score"), algorithmVersion: int(x, "algorithmVersion") ?? 0, signatureA: floats(x, "signatureA"), signatureB: floats(x, "signatureB"))
            }
            let norm: Normalization? = (t["normalization"] as? [String: Any]).flatMap { x in
                guard let l = dbl(x, "integratedLufs"), let p = dbl(x, "truePeakDb") else { return nil }
                return Normalization(integratedLufs: l, truePeakDb: p, version: int(x, "version") ?? 1)
            }
            return Entry(identity: Identity(contentHash: str(id, "contentHash"), fileSize: long(id, "fileSize") ?? -1, container: str(id, "container"), codec: str(id, "codec"),
                                            sampleRate: int(id, "sampleRate") ?? 0, channels: int(id, "channels") ?? 0, bitDepth: int(id, "bitDepth"),
                                            totalFrames: long(id, "totalFrames"), durationMs: long(id, "durationMs") ?? 0),
                         metadata: Metadata(title: str(md, "title") ?? "", artist: str(md, "artist"), album: str(md, "album"), albumArtist: str(md, "albumArtist"),
                                            trackNumber: int(md, "trackNumber"), discNumber: int(md, "discNumber"), year: int(md, "year"), fileName: str(md, "fileName")),
                         unloopable: t["unloopable"] as? Bool ?? false, loop: loop, normalization: norm)
        }
        let app = root["app"] as? [String: Any] ?? [:], scope = root["scope"] as? [String: Any] ?? [:]
        let f = ISO8601DateFormatter()
        let date = (root["exportedAt"] as? String).flatMap { s -> Date? in
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        } ?? Date(timeIntervalSince1970: 0)
        return Archive(schemaVersion: version, exportedAt: date, appVersion: str(app, "version") ?? "?", platform: str(app, "platform") ?? "?",
                       scope: Scope(kind: str(scope, "kind") ?? "all", name: str(scope, "name")), entries: entries)
    }

    public static func writeZip(_ a: Archive) -> Data {
        ZipArchive.write([(entryName, toJson(a)), ("README.txt", Data(readme.utf8))])
    }

    public static func readZip(_ data: Data) throws -> Archive {
        let entries: [String: Data]
        do { entries = try ZipArchive.read(data) } catch { throw FormatError(message: "This file is not a Seemless loop export (\(error.localizedDescription))") }
        guard let json = entries[entryName] else { throw FormatError(message: "This file is not a Seemless loop export (no \(entryName) inside).") }
        return try fromJson(json)
    }

    public static let readme = """
    Seemless loop export (format "\(format)", schema version \(schemaVersion))

    seemless-loops.json describes, for each track, the section that repeats seamlessly: playback
    reaches the loop end (B) and continues from the loop start (A). It contains no audio.

    tracks[].identity   how the file is recognised on another device: contentHash (SHA-256 of
                        the file size and three 64 KiB samples of the file, first 16 bytes, hex),
                        fileSize, container, codec, sampleRate, channels, bitDepth, totalFrames,
                        durationMs. File paths are never stored.
    tracks[].metadata   title, artist, album, ... used when the file was re-tagged or re-encoded.
    tracks[].unloopable true when the user marked the track to always play to its end.
    tracks[].loop       selection (MANUAL, AUTO_SELECTED or AUTO_DEFAULT), sampleRate,
                        startFrame (A), endFrame (B), the same in milliseconds, crossfadeMs,
                        correlation, score, algorithmVersion, and signatureA/signatureB:
                        loudness envelopes (dB) around A and B, used to check that the audio is
                        the same before a loop is applied.
    tracks[].normalization integrated loudness (LUFS) and true peak (dBTP).

    Frame positions are at the stated sampleRate; a decoder with another rate rescales them.
    """
}

public struct LocalTrackInfo: Sendable {
    public var id: UUID, contentHash: String?, fileSize: Int64, sampleRate: Int, totalFrames: Int64?, durationMs: Int64
    public var title: String, artist: String?, album: String?, unloopable: Bool, selection: LoopSelectionType?, loop: LoopArchive.Loop?
    public init(id: UUID, contentHash: String?, fileSize: Int64, sampleRate: Int, totalFrames: Int64?, durationMs: Int64, title: String, artist: String?,
                album: String?, unloopable: Bool, selection: LoopSelectionType?, loop: LoopArchive.Loop?) {
        self.id = id; self.contentHash = contentHash; self.fileSize = fileSize; self.sampleRate = sampleRate; self.totalFrames = totalFrames
        self.durationMs = durationMs; self.title = title; self.artist = artist; self.album = album; self.unloopable = unloopable; self.selection = selection; self.loop = loop
    }
}

public enum ImportMatch: Sendable { case exact, metadata }
public enum ImportAction: Sendable { case apply, alreadyPresent, conflictManual, unmatched, invalid }

public struct ImportItem: Sendable {
    public let entry: LoopArchive.Entry
    public let local: LocalTrackInfo?
    public let match: ImportMatch?
    public let action: ImportAction
    public let note: String
    public let loop: LoopArchive.Loop?
    public let needsAudioCheck: Bool
}

public struct ImportPlan: Sendable {
    public let items: [ImportItem]
    public func count(_ a: ImportAction) -> Int { items.filter { $0.action == a }.count }
}

public enum ImportPlanner {
    public static let maxDurationDiffMs: Int64 = 50
    public static let minLoopMs: Int64 = 1000

    public static func plan(_ archive: LoopArchive.Archive, library: [LocalTrackInfo], replaceManual: Bool = false) -> ImportPlan {
        var byHash: [String: [LocalTrackInfo]] = [:], byMeta: [String: [LocalTrackInfo]] = [:]
        for t in library {
            if let h = t.contentHash { byHash["\(h)/\(t.fileSize)", default: []].append(t) }
            byMeta[TextKey.track(t.artist, t.title), default: []].append(t)
        }
        let items: [ImportItem] = archive.entries.map { e in
            let exact = e.identity.contentHash.flatMap { byHash["\($0)/\(e.identity.fileSize)"]?.first }
            var meta: LocalTrackInfo?
            if exact == nil {
                meta = byMeta[TextKey.track(e.metadata.artist, e.metadata.title)]?
                    .filter { abs($0.durationMs - e.identity.durationMs) <= maxDurationDiffMs }
                    .min { abs($0.durationMs - e.identity.durationMs) < abs($1.durationMs - e.identity.durationMs) }
            }
            guard let local = exact ?? meta else { return ImportItem(entry: e, local: nil, match: nil, action: .unmatched, note: "No matching track in this library", loop: nil, needsAudioCheck: false) }
            let match: ImportMatch = exact != nil ? .exact : .metadata
            guard let l = e.loop else {
                let same = local.unloopable == e.unloopable
                return ImportItem(entry: e, local: local, match: match, action: same ? .alreadyPresent : .apply, note: e.unloopable ? "Marked as unloopable" : "No loop saved", loop: nil, needsAudioCheck: false)
            }
            let localRate = local.sampleRate > 0 ? local.sampleRate : l.sampleRate
            let rescaled = l.rescaled(localRate)
            let totalFrames = local.totalFrames ?? local.durationMs * Int64(localRate) / 1000
            if let p = problem(rescaled, totalFrames: totalFrames) { return ImportItem(entry: e, local: local, match: match, action: .invalid, note: p, loop: nil, needsAudioCheck: false) }
            let existing = local.loop?.rescaled(localRate)
            let action: ImportAction
            if let ex = existing, sameLoop(ex, rescaled) { action = .alreadyPresent }
            else if local.selection == .manual && !replaceManual { action = .conflictManual }
            else { action = .apply }
            let note: String
            switch action {
            case .conflictManual: note = "Has its own manual loop"
            case .alreadyPresent: note = "Already saved"
            default: note = match == .metadata ? "Matched by title, artist and length; the audio will be checked" : "Same file"
            }
            return ImportItem(entry: e, local: local, match: match, action: action, note: note, loop: rescaled, needsAudioCheck: match == .metadata && l.signatureA != nil)
        }
        return ImportPlan(items: items)
    }

    public static func problem(_ l: LoopArchive.Loop, totalFrames: Int64) -> String? {
        if l.startFrame < 0 || l.endFrame <= l.startFrame { return "The saved positions are not valid" }
        if totalFrames > 0 && l.endFrame > totalFrames + Int64(l.sampleRate / 100) { return "The loop ends after this file ends" }
        if (l.endFrame - l.startFrame) * 1000 / Int64(l.sampleRate) < minLoopMs { return "The loop is shorter than a second" }
        return nil
    }

    public static func sameLoop(_ a: LoopArchive.Loop, _ b: LoopArchive.Loop) -> Bool {
        let tol = Int64(a.sampleRate / 100)
        return a.sampleRate == b.sampleRate && abs(a.startFrame - b.startFrame) <= tol && abs(a.endFrame - b.endFrame) <= tol
    }
}
