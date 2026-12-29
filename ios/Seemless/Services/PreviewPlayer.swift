import AVFoundation
import Combine
import SeemlessCore

/// Apple's 30-second previews of songs the user does not have: played when tapped, streamed from Apple and never
/// kept. The user's own music pauses for a preview and goes on after it.
@MainActor final class PreviewPlayer: ObservableObject {
    static let shared = PreviewPlayer()
    /// The song whose preview is loading or playing (`CatalogueItem.id`).
    @Published private(set) var current: String?
    @Published private(set) var loading = false
    /// 0…1.
    @Published private(set) var progress = 0.0
    @Published var problem: String?
    weak var player: PlayerController? { didSet { watch() } }

    private var av: AVPlayer?
    private var task: Task<Void, Never>?
    private var clock: Any?
    private var bag: Set<AnyCancellable> = [], items: Set<AnyCancellable> = []
    private var resumeAfter = false

    /// The song that starts playing in Seemless ends a preview.
    private func watch() {
        bag = []
        player?.$isPlaying.removeDuplicates().sink { [weak self] on in if on { self?.end(resume: false) } }.store(in: &bag)
    }

    func toggle(_ item: CatalogueItem) {
        if current == item.id { end(resume: true); return }
        let goOn = resumeAfter || player?.isPlaying == true
        end(resume: false)
        current = item.id; loading = true; resumeAfter = goOn
        task = Task { [weak self] in
            do {
                let u = try await Previews.address(item)
                guard let self, !Task.isCancelled else { return }
                if self.player?.isPlaying == true { self.player?.pause() }
                self.start(u)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.problem = error.localizedDescription
                self.end(resume: true)
            }
        }
    }

    private func start(_ u: URL) {
        KeepRunning.shared.stop(playing: true)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: u), p = AVPlayer(playerItem: item)
        av = p
        item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self] s in
            if s == .readyToPlay { self?.loading = false }
            if s == .failed { self?.problem = "The preview could not be played."; self?.end(resume: true) }
        }.store(in: &items)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.end(resume: true) }.store(in: &items)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.end(resume: false) }.store(in: &items)
        clock = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            let at = t.seconds, whole = item.duration.seconds
            Task { @MainActor [weak self] in if self?.av != nil { self?.progress = whole.isFinite && whole > 0 ? min(1, at / whole) : 0 } }
        }
        p.play()
    }

    func end(resume: Bool) {
        task?.cancel(); task = nil
        if let clock { av?.removeTimeObserver(clock) }
        clock = nil; items = []
        av?.pause(); av = nil
        if current != nil { current = nil }
        if loading { loading = false }
        if progress != 0 { progress = 0 }
        let go = resume && resumeAfter
        resumeAfter = false
        if go { player?.resume() }
    }
}

/// Where a song's preview is, and the tempo measured from it.
enum Previews {
    struct Missing: LocalizedError { var errorDescription: String? { "Apple has no preview of this song." } }

    static func address(_ item: CatalogueItem) async throws -> URL {
        if BatterySaver.isOn { throw BatterySaver.Offline() }
        var s = item.previewURL
        if s == nil { s = try await Catalogue.shared.tracks.complete(item)?.previewURL }
        guard let u = s.flatMap(URL.init(string:)), u.scheme == "https" else { throw Missing() }
        return u
    }

    /// Reads the preview once, over Wi-Fi only, measures its tempo and removes it again. 0: no steady beat, or no preview.
    static func tempo(_ item: CatalogueItem) async throws -> Double {
        let u: URL
        do { u = try await address(item) } catch is Missing { return 0 }
        var r = URLRequest(url: u, timeoutInterval: 30)
        r.allowsExpensiveNetworkAccess = false; r.allowsConstrainedNetworkAccess = false
        let (got, answer) = try await URLSession.shared.download(for: r)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: got); try? FileManager.default.removeItem(at: file) }
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { return 0 }
        try FileManager.default.moveItem(at: got, to: file)
        return await Task.detached(priority: .utility) { (try? MixAnalyzer.analyze(Decoders.factory(file)))?.bpm ?? 0 }.value
    }
}
