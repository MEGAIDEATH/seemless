import Foundation
import AVFoundation
import ShazamKit
import SeemlessCore

/// Matches microphone audio against the Shazam catalog. Behind a protocol so the flow is testable
/// without a microphone or the Shazam service.
protocol SongMatcher: AnyObject {
    /// Starts listening; calls `progress` (0…1) and finally `done` once (match, no match or error).
    func start(progress: @escaping (Double) -> Void, done: @escaping (Result<RecognizedMedia?, Error>) -> Void) throws
    func stop()
}

enum MicrophoneAccess { case granted, denied, undetermined }

protocol MicrophonePermission {
    var state: MicrophoneAccess { get }
    func request(_ done: @escaping (Bool) -> Void)
}

struct SystemMicrophonePermission: MicrophonePermission {
    var state: MicrophoneAccess {
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        default: return .undetermined
        }
    }
    func request(_ done: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in DispatchQueue.main.async { done(ok) } }
    }
}

/// ShazamKit catalog matching of a short stream from the microphone (at most `maxSeconds`).
/// Audio goes only to ShazamKit, which turns it into a signature; nothing is recorded or stored.
final class ShazamMatcher: NSObject, SongMatcher, SHSessionDelegate {
    private let engine = AVAudioEngine()
    private var session: SHSession?
    private var done: ((Result<RecognizedMedia?, Error>) -> Void)?
    private var progress: ((Double) -> Void)?
    private var timer: Timer?
    private var started = Date()
    let maxSeconds: TimeInterval = 15

    func start(progress: @escaping (Double) -> Void, done: @escaping (Result<RecognizedMedia?, Error>) -> Void) throws {
        self.done = done; self.progress = progress
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement, options: [])
        try audio.setActive(true)
        let s = SHSession()
        s.delegate = self
        session = s
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecognitionError.noMicrophone }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak s] buffer, time in
            s?.matchStreamingBuffer(buffer, at: time)
        }
        engine.prepare()
        try engine.start()
        started = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            let p = Date().timeIntervalSince(self.started) / self.maxSeconds
            self.progress?(min(1, p))
            if p >= 1 { self.finish(.success(nil)) }
        }
    }

    func stop() { finish(nil) }

    private func finish(_ r: Result<RecognizedMedia?, Error>?) {
        timer?.invalidate(); timer = nil
        if engine.isRunning { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        session?.delegate = nil; session = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        if let r, let d = done { done = nil; DispatchQueue.main.async { d(r) } } else { done = nil }
    }

    func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first else { finish(.success(nil)); return }
        var m = RecognizedMedia(title: item.title ?? "Unknown", artist: item.artist ?? "Unknown Artist", album: nil, genres: item.genres,
                                isrc: item.isrc, appleMusicID: item.appleMusicID, appleMusicURL: item.appleMusicURL?.absoluteString,
                                artworkURL: item.artworkURL?.absoluteString)
        m.explicit = item.explicitContent
        m.matchOffset = item.matchOffset
        m.frequencySkew = Double(item.frequencySkew)
        finish(.success(m))
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
        // ShazamKit reports "no match yet" while listening; only an error ends the attempt early
        if let error { finish(.failure(error)) }
    }
}

enum RecognitionError: LocalizedError {
    case noMicrophone
    var errorDescription: String? { "No microphone input is available." }
}

/// What recognition needs from the player: Seemless's own music is paused while listening.
protocol PlaybackPausing: AnyObject {
    var isPlaying: Bool { get }
    func pause()
    func resume()
}
extension PlayerController: PlaybackPausing {}

/// The Identify Song flow: permission → listening → match → enrichment → linking to the library.
final class RecognitionService: ObservableObject {
    enum Phase: Equatable {
        case idle
        case explainPermission
        case denied
        case listening(Double)
        case enriching(RecognizedMedia)
        case result(UUID)          // RecognitionRecord id
        case noMatch
        case failed(String)
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var reconciled: [UUID: ReconciledMetadata] = [:]
    // strong: the service is owned by the app model alongside these (no cycle), and a test may pass
    // short-lived fakes
    private let library: LibraryModel
    private let player: PlaybackPausing
    private let makeMatcher: () -> SongMatcher
    private let permission: MicrophonePermission
    private let enrich: (RecognizedMedia) async -> ReconciledMetadata?
    private var matcher: SongMatcher?
    private var resumeAfter = false

    init(library: LibraryModel, player: PlaybackPausing, makeMatcher: @escaping () -> SongMatcher = { ShazamMatcher() },
         permission: MicrophonePermission = SystemMicrophonePermission(),
         fetcher: MetadataFetcherService? = nil, enrich: ((RecognizedMedia) async -> ReconciledMetadata?)? = nil) {
        self.library = library; self.player = player; self.makeMatcher = makeMatcher; self.permission = permission
        self.enrich = enrich ?? { [weak library, weak fetcher] m in
            await RecognitionService.onlineEnrichment(m, allowed: library?.settings.onlineMetadata ?? false,
                                                      catalogue: { await fetcher?.confidentSong(title: m.title, artist: m.artist) })
        }
    }

    var records: [RecognitionRecord] { library.store.recognitions }
    func record(_ id: UUID) -> RecognitionRecord? { library.store.recognitions.first { $0.id == id } }

    /// Starts Identify Song. Asks for the microphone first (after explaining why) when needed.
    func identify(confirmedExplanation: Bool = false) {
        switch permission.state {
        case .denied: phase = .denied
        case .undetermined:
            if !confirmedExplanation { phase = .explainPermission; return }
            permission.request { [weak self] ok in
                guard let self else { return }
                if ok { self.listen() } else { self.phase = .denied }
            }
        case .granted: listen()
        }
    }

    func cancel() {
        matcher?.stop(); matcher = nil
        if resumeAfter { player.resume(); resumeAfter = false }
        phase = .idle
    }

    private func listen() {
        // Seemless's own playback would be recognised instead of the music around you
        resumeAfter = player.isPlaying
        if player.isPlaying { player.pause() }
        let m = makeMatcher()
        matcher = m
        phase = .listening(0)
        do {
            try m.start(progress: { [weak self] p in Task { @MainActor in if case .listening = self?.phase { self?.phase = .listening(p) } } },
                        done: { [weak self] r in Task { @MainActor in self?.finished(r) } })
        } catch {
            matcher = nil
            phase = .failed("Listening could not start: \(error.localizedDescription)")
            restorePlayback()
        }
    }

    private func restorePlayback() { if resumeAfter { player.resume(); resumeAfter = false } }

    private func finished(_ r: Result<RecognizedMedia?, Error>) {
        guard case .listening = phase else { return }   // cancelled meanwhile
        matcher = nil
        restorePlayback()
        switch r {
        case .success(nil): phase = .noMatch
        case .failure(let e): phase = .failed(Self.describe(e))
        case .success(let media?):
            // the same song recognised again just now: reuse the record instead of adding a duplicate
            if let recent = library.store.recognitions.first(where: { Date().timeIntervalSince($0.recognizedAt) < 600 && TextKey.title($0.media.title) == TextKey.title(media.title) && PrimaryArtist.key($0.media.artist) == PrimaryArtist.key(media.artist) }) {
                phase = .result(recent.id); return
            }
            let local = RecognitionMatcher.localMatches(title: media.title, artist: media.artist, in: library.tracks)
            let rec = RecognitionRecord(media: media, linkedTrackId: local.count == 1 ? local[0].id : nil)
            library.store.addRecognition(rec); library.scheduleSave()
            phase = .enriching(media)
            Task { @MainActor in
                if let m = await enrich(media) { reconciled[rec.id] = m }
                phase = .result(rec.id)
            }
        }
    }

    /// Readable reasons. ShazamKit's own codes: the catalog service unreachable, or the app not allowed
    /// to use it (a SideStore-signed build has no ShazamKit App Service on its App ID).
    static func describe(_ e: Error) -> String {
        let ns = e as NSError
        if ns.domain == SHErrorDomain {
            switch ns.code {
            case SHError.Code.matchAttemptFailed.rawValue:
                return "Shazam could not be reached or did not accept this app. Recognition needs an internet connection, and a build signed with an Apple ID that has the ShazamKit service enabled (a SideStore build may not). Details: \(ns.localizedDescription)"
            case SHError.Code.signatureDurationInvalid.rawValue: return "Not enough audio was heard. Hold the phone closer to the music and try again."
            default: return "Shazam reported an error: \(ns.localizedDescription)"
            }
        }
        if ns.domain == NSURLErrorDomain { return "No internet connection: recognition needs the Shazam service." }
        return e.localizedDescription
    }

    // MARK: actions on a result

    func link(_ recordId: UUID, to trackId: UUID?) { library.store.updateRecognition(recordId) { $0.linkedTrackId = trackId }; library.scheduleSave(); objectWillChange.send() }
    func delete(_ recordId: UUID) { library.store.deleteRecognition(recordId); library.scheduleSave(); objectWillChange.send() }
    func reset() { if case .listening = phase { return }; phase = .idle }

    /// Looks the recording up on MusicBrainz (by ISRC when known), with the Metadata Fetcher (when it is set
    /// up) and in the iTunes catalog, then reconciles.
    @MainActor func enrichAgain(_ recordId: UUID) async {
        guard let r = record(recordId) else { return }
        if let m = await enrich(r.media) { reconciled[recordId] = m }
    }

    static func onlineEnrichment(_ m: RecognizedMedia, allowed: Bool, catalogue: () async -> CatalogueItem? = { nil }) async -> ReconciledMetadata? {
        guard allowed else { return ReconciledMetadata.reconcile(shazam: m, musicBrainz: [], matchedByISRC: false, iTunes: []) }
        let s = OnlineSources.shared
        var mb: [MBRecording] = [], byISRC = false
        if let isrc = m.isrc, let r = try? await s.musicBrainz.recordings(isrc: isrc), !r.isEmpty { mb = r; byISRC = true }
        if mb.isEmpty { mb = (try? await s.musicBrainz.searchRecordings(title: m.title, artist: m.artist)) ?? [] }
        let it = (try? await s.iTunes.searchSongs(title: m.title, artist: m.artist)) ?? []
        let entry = await catalogue()
        return ReconciledMetadata.reconcile(shazam: m, musicBrainz: mb, matchedByISRC: byISRC, iTunes: it, catalogue: entry)
    }
}

extension Notification.Name {
    /// Opens Identify Song (from the seemless://identify link used by widgets and controls).
    static let seemlessOpenRecognition = Notification.Name("seemless.openRecognition")
    static let seemlessDeepLink = Notification.Name("seemless.deepLink")
    static let seemlessArtistInfoChanged = Notification.Name("seemless.artistInfoChanged")
}
