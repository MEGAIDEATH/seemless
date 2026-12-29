import AVFoundation

/// Keeps Seemless running in the background for a job the user started (Receive from Computer). iOS gives an app that
/// is left about half a minute, except while it plays audio: so silence is played, quietly beside whatever other apps
/// play. Used only while songs can arrive, never by itself, and it ends the moment Seemless plays something real.
final class KeepRunning {
    static let shared = KeepRunning()
    private var silence: AVAudioPlayer?
    private var wanted = false
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            // a call or an alarm is over
            guard let self, self.wanted, (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue else { return }
            self.silence = nil; self.start()
        }
    }

    /// Main thread. Safe to call again and again.
    func start() {
        wanted = true
        guard silence?.isPlaying != true else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
        silence = try? AVAudioPlayer(data: Self.wav)
        silence?.numberOfLoops = -1
        silence?.play()
    }

    /// `playing`: Seemless is about to play, so the audio session stays on.
    func stop(playing: Bool = false) {
        guard wanted else { return }
        wanted = false
        silence?.stop(); silence = nil
        let s = AVAudioSession.sharedInstance()
        // off first: music of another app would stop if the session changed while it is on
        if !playing { try? s.setActive(false, options: .notifyOthersOnDeactivation) }
        try? s.setCategory(.playback, mode: .default, options: [])
    }

    /// Two seconds of nothing: mono, 8 kHz, 16 bit.
    static let wav: Data = {
        let bytes = 32_000
        var d = Data()
        func n(_ v: Int, _ size: Int) { for i in 0..<size { d.append(UInt8((v >> (8 * i)) & 0xFF)) } }
        d.append(contentsOf: Array("RIFF".utf8)); n(36 + bytes, 4); d.append(contentsOf: Array("WAVEfmt ".utf8))
        n(16, 4); n(1, 2); n(1, 2); n(8000, 4); n(16_000, 4); n(2, 2); n(16, 2)
        d.append(contentsOf: Array("data".utf8)); n(bytes, 4); d.append(Data(count: bytes))
        return d
    }()
}
