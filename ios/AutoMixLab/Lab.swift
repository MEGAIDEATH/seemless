import AVFoundation
import SwiftUI
import SeemlessCore

struct LabSong: Identifiable, Equatable {
    let id = UUID()
    var url: URL
    var title: String
    var artist: String?
    var album: String?
    var genre: String?
    var cover: UIImage?
    static func == (a: LabSong, b: LabSong) -> Bool { a.id == b.id }
}

enum Engine: String, CaseIterable, Identifiable {
    case new, today
    var id: String { rawValue }
    var title: String { self == .new ? "New AutoMix" : "Seemless Today" }
}

/// One finished transition, ready to be played.
struct LabMix {
    var file: URL
    var kind: String
    /// Made on one beat; the picture says so when its beats could not be measured.
    var onOneBeat = false
    var notes: [String]
    var checks: RenderedMix.Checks
    var lanes: [RenderedMix.Lane]
    /// Loudness of the excerpt in 300 steps, 0…1.
    var wave: [Float]
    var seconds: Double
    /// Where in the excerpt the mix begins and ends.
    var mixAt: Double, mixEnd: Double
    /// Where it begins in the ending song and in the next one.
    var outSec: Double, inSec: Double
}

@MainActor final class Lab: ObservableObject {
    static let ending = Color(red: 1, green: 0.47, blue: 0.35), next = Color(red: 0.38, green: 0.75, blue: 1)

    @Published private(set) var songs: [LabSong] = []
    @Published var from: UUID? { didSet { if from != oldValue { clear() } } }
    @Published var to: UUID? { didSet { if to != oldValue { clear() } } }
    /// Mix songs of one album in order as well, and songs that do not go together.
    @Published var always = false { didSet { if always != oldValue { clear() } } }
    @Published private(set) var mixes: [Engine: LabMix] = [:]
    @Published private(set) var working: String?
    @Published var problem: String?
    @Published private(set) var playing: Engine?
    @Published private(set) var position = 0.0

    private var player: AVAudioPlayer?
    private var clock: Timer?
    private var work: Task<Void, Never>?
    private var flag = CancellationFlag()
    private var analyses: [UUID: MixAnalysis] = [:]
    private let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Songs", isDirectory: true)
    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Mixes", isDirectory: true)

    var a: LabSong? { songs.first { $0.id == from } }
    var b: LabSong? { songs.first { $0.id == to } }

    init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.removeItem(at: scratch)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        Task {
            await reload()
            #if DEBUG
            // the check on the Mac (.github/workflows/ios.yml): mixes the first two songs, plays, and writes down what came out
            if ProcessInfo.processInfo.arguments.contains("-labCheck") {
                mix()
                while mixes[.today] == nil && problem == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                play(.new, from: (mixes[.new]?.mixAt ?? 0) + 2)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                try? "\(report())\nplaying: \(playing != nil), at \(position)\nproblem: \(problem ?? "none")".write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            }
            #endif
        }
    }

    /// Everything in the app's folder, which is also visible in Files.
    func reload() async {
        let urls = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { Decoders.supportedExtensions.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for u in urls where !songs.contains(where: { $0.url.lastPathComponent == u.lastPathComponent }) { songs.append(await Self.read(u)) }
        suggest()
    }

    func add(_ picked: [URL]) {
        Task {
            working = "Adding songs…"
            var bad: [String] = []
            for u in picked {
                let open = u.startAccessingSecurityScopedResource()
                defer { if open { u.stopAccessingSecurityScopedResource() } }
                let to = folder.appendingPathComponent(u.lastPathComponent)
                do {
                    if !FileManager.default.fileExists(atPath: to.path) { try FileManager.default.copyItem(at: u, to: to) }
                    _ = try Decoders.probe(to)
                } catch { bad.append(u.lastPathComponent); try? FileManager.default.removeItem(at: to) }
            }
            working = nil
            if !bad.isEmpty { problem = "These files could not be read: " + bad.joined(separator: ", ") }
            await reload()
        }
    }

    func remove(_ s: LabSong) {
        try? FileManager.default.removeItem(at: s.url)
        songs.removeAll { $0.id == s.id }
        if from == s.id { from = nil }
        if to == s.id { to = nil }
        suggest()
    }

    private func suggest() {
        if a == nil { from = songs.first { $0.id != to }?.id }
        if b == nil { to = songs.first { $0.id != from }?.id }
    }
    func swapSongs() { let x = from; from = to; to = x }
    /// The next song becomes the ending one, and the one after it in the list comes in.
    func nextPair() {
        guard let i = songs.firstIndex(where: { $0.id == to }), songs.count > 1 else { return }
        from = songs[i].id; to = songs[(i + 1) % songs.count].id
    }

    private static func read(_ u: URL) async -> LabSong {
        var s = LabSong(url: u, title: u.deletingPathExtension().lastPathComponent)
        guard let items = try? await AVURLAsset(url: u).load(.metadata) else { return s }
        for i in items {
            let genre = [.id3MetadataContentType, .iTunesMetadataUserGenre, .iTunesMetadataPredefinedGenre].contains(i.identifier)
            guard let key = i.commonKey ?? (genre ? .commonKeyType : nil) else { continue }
            switch key {
            case .commonKeyTitle: if let v = try? await i.load(.stringValue), !v.isEmpty { s.title = v }
            case .commonKeyArtist: s.artist = try? await i.load(.stringValue)
            case .commonKeyAlbumName: s.album = try? await i.load(.stringValue)
            case .commonKeyType: s.genre = try? await i.load(.stringValue)
            case .commonKeyArtwork: if let d = try? await i.load(.dataValue) { s.cover = await UIImage(data: d)?.byPreparingThumbnail(ofSize: CGSize(width: 240, height: 240)) }
            default: break
            }
        }
        return s
    }

    // MARK: mixing

    private func clear() {
        work?.cancel(); flag.cancel(); stop()
        mixes = [:]; working = nil
    }

    func mix() {
        guard let a, let b, a != b else { return }
        clear()
        let flag = CancellationFlag(); self.flag = flag
        let known = (analyses[a.id], analyses[b.id]), context = always ? LiveMixPlanner.Context() :
            LiveMixPlanner.Context(sameAlbumInOrder: a.album != nil && a.album == b.album && a.artist == b.artist, genreA: a.genre, genreB: b.genre)
        let scratch = scratch
        work = Task {
            do {
                working = "Listening to “\(a.title)”…"
                let ma = try await Self.away { try known.0 ?? MixAnalyzer.analyze(Decoders.factory(a.url), cancel: flag) }
                analyses[a.id] = ma
                working = "Listening to “\(b.title)”…"
                let mb = try await Self.away { try known.1 ?? MixAnalyzer.analyze(Decoders.factory(b.url), cancel: flag) }
                analyses[b.id] = mb
                working = "Mixing…"
                let new = try await Self.away { try Self.new(a, b, ma, mb, context, scratch, flag) }
                try Task.checkCancellation()
                mixes[.new] = new
                working = "Mixing the way Seemless does today…"
                let old = try await Self.away { try Self.today(a, b, ma, mb, context.sameAlbumInOrder, scratch) }
                try Task.checkCancellation()
                mixes[.today] = old
                working = nil
            } catch {
                if !Task.isCancelled { working = nil; problem = "This pair could not be mixed. \(error.localizedDescription)" }
            }
        }
    }

    nonisolated private static func away<T: Sendable>(_ job: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result { try job() }) } }
    }

    nonisolated private static func new(_ a: LabSong, _ b: LabSong, _ ma: MixAnalysis, _ mb: MixAnalysis, _ context: LiveMixPlanner.Context, _ folder: URL, _ flag: CancellationFlag) throws -> LabMix {
        let fa = Decoders.factory(a.url), fb = Decoders.factory(b.url)
        let ending = try LiveMix.analyse(fa, ending: true, known: ma, cancel: flag), start = try LiveMix.analyse(fb, ending: false, known: mb, cancel: flag)
        let plan = LiveMixPlanner.plan(ending, start, context)
        let m = try LiveMix.render(plan, a: fa, b: fb, cancel: flag)
        var r = try finish(m, fa, fb, kind: plan.kind.label, notes: plan.notes, folder)
        r.onOneBeat = plan.kind == .matched
        return r
    }

    nonisolated private static func today(_ a: LabSong, _ b: LabSong, _ ma: MixAnalysis, _ mb: MixAnalysis, _ album: Bool, _ folder: URL) throws -> LabMix {
        let fa = Decoders.factory(a.url), fb = Decoders.factory(b.url)
        let plan = TransitionPlanner.plan(ma, mb, sameAlbumInOrder: album)
        let m = try LiveMix.classic(plan, a: fa, b: fb, beatSec: ma.beatSec)
        return try finish(m, fa, fb, kind: plan.style == .beatMatched ? "Beat-matched mix" : plan.style.label, notes: [plan.explanation], folder)
    }

    nonisolated private static func finish(_ m: RenderedMix, _ fa: @escaping PcmSourceFactory, _ fb: @escaping PcmSourceFactory, kind: String, notes: [String], _ folder: URL) throws -> LabMix {
        let e = try LiveMix.excerpt(m, a: fa, b: fb), frames = e.samples.count / 2
        let file = folder.appendingPathComponent(UUID().uuidString + ".caf")
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(m.rate), channels: 2, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1))), let to = buffer.floatChannelData else { throw PcmError.unsupported("The mix could not be written.") }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { to[0][i] = e.samples[2 * i]; to[1][i] = e.samples[2 * i + 1] }
        // 16 bits: AVAudioPlayer reads them everywhere, and it is what most songs have
        let out = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(m.rate), AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false],
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        try out.write(from: buffer)
        let steps = 300, size = max(1, frames / steps)
        var wave = (0..<steps).map { s -> Float in
            var sum: Float = 0; for i in stride(from: s * size, to: min(frames, (s + 1) * size), by: 8) { sum += abs(to[0][i]) + abs(to[1][i]) }
            return sum / Float(size / 8 + 1)
        }
        let top = max(wave.max() ?? 1, 1e-6); wave = wave.map { $0 / top }
        return LabMix(file: file, kind: kind, notes: notes, checks: m.checks, lanes: m.lanes, wave: wave, seconds: Double(frames) / Double(m.rate), mixAt: e.mixAt, mixEnd: e.mixEnd, outSec: m.aUntilSec, inSec: m.bFromSec)
    }

    // MARK: playing

    func toggle(_ e: Engine) { playing == e ? stop() : play(e, from: 0) }

    func play(_ e: Engine, from: Double) {
        guard let m = mixes[e] else { return }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: m.file)
            p.currentTime = min(max(0, from), p.duration - 0.1); p.play()
            player = p; playing = e; position = p.currentTime
            clock = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let p = self.player else { return }
                    if p.isPlaying { self.position = p.currentTime } else { self.stop() }
                }
            }
        } catch { problem = "The mix could not be played. \(error.localizedDescription)" }
    }

    func stop() { clock?.invalidate(); clock = nil; player?.stop(); player = nil; playing = nil; position = 0 }

    /// Everything needed to look into a mix that sounds wrong, as text.
    func report() -> String {
        var l = ["AutoMix Lab: “\(a?.title ?? "")” into “\(b?.title ?? "")”"]
        for (s, m) in [(a, a.flatMap { analyses[$0.id] }), (b, b.flatMap { analyses[$0.id] })] {
            if let s, let m { l.append(String(format: "%@: %.1f BPM, steadiness %.2f, %.0f s, first beat %.2f s, genre %@", s.title, m.bpm, m.tempoStability, m.durationSec, m.firstBeatSec, s.genre ?? "unknown")) }
        }
        for e in Engine.allCases {
            guard let m = mixes[e] else { continue }
            l.append("\(e.title): \(m.kind). " + String(format: "Leaves at %.1f s, next song from %.1f s, mix %.1f s. ", m.outSec, m.inSec, m.mixEnd - m.mixAt) + m.notes.joined(separator: " "))
            if m.onOneBeat, m.checks.beatOffsetMs == nil { l.append("The beats were too unclear to compare by ear.") }
            l.append(m.checks.lines.map { "\($0.name): \($0.value)" }.joined(separator: ", "))
        }
        return l.joined(separator: "\n")
    }
}

extension RenderedMix.Checks {
    /// In words, with whether it is as it should be.
    var lines: [(name: String, value: String, good: Bool)] {
        var l: [(name: String, value: String, good: Bool)] = []
        if let o = beatOffsetMs { l.append(("Beats apart", String(format: "%.0f ms", abs(o)), abs(o) < 12)) }
        l.append(("Deepest dip", String(format: "%.1f dB", dipDb), dipDb > -5))
        l.append(("Highest rise", String(format: "+%.1f dB", riseDb), riseDb < 4))
        l.append(("Biggest step", String(format: "%.1f dB", loudestStepDb), loudestStepDb < 5))
        l.append(("Peak", String(format: "%.1f dB", peakDb), peakDb <= 0))
        return l
    }
}
