import SwiftUI
import AVFoundation

/// A saved moving cover over the still one: silent, in a loop, and only while it can be seen. With Reduce Motion, Low Power
/// Mode, Battery Saver or a hot iPhone nothing is shown, and the still picture under it remains.
struct MotionVideo: View {
    @ObservedObject private var motion = MotionEnvironment.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = true
    let url: URL?
    var playing = true

    var body: some View {
        Group {
            if let url, visible, motion.policy(reduceMotion: reduceMotion, visible: true).allowsContinuous {
                MotionPlayer(url: url, playing: playing).accessibilityHidden(true).allowsHitTesting(false)
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

private struct MotionPlayer: UIViewRepresentable {
    let url: URL
    let playing: Bool

    func makeUIView(context: Context) -> LoopingVideoView { LoopingVideoView() }
    func updateUIView(_ v: LoopingVideoView, context: Context) { v.show(url); v.wants = playing }
    static func dismantleUIView(_ v: LoopingVideoView, coordinator: ()) { v.show(nil) }
}

final class LoopingVideoView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    private var video: AVPlayerLayer { layer as! AVPlayerLayer }
    private var looper: AVPlayerLooper?
    private var ready: NSKeyValueObservation?
    private(set) var url: URL?
    var wants = false { didSet { if wants != oldValue { go() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true; alpha = 0
        video.videoGravity = .resizeAspectFill
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        // the still cover shows until the first picture of the clip is there
        ready = video.observe(\.isReadyForDisplay) { [weak self] l, _ in
            let r = l.isReadyForDisplay
            DispatchQueue.main.async { UIView.animate(withDuration: 0.35) { self?.alpha = r ? 1 : 0 } }
        }
    }
    required init?(coder: NSCoder) { nil }

    func show(_ u: URL?) {
        guard u != url else { return }
        url = u
        video.player?.pause(); looper?.disableLooping(); looper = nil; video.player = nil
        guard let u else { return }
        let p = AVQueuePlayer()
        // it has no sound and must never touch the music
        p.isMuted = true; p.allowsExternalPlayback = false; p.preventsDisplaySleepDuringVideoPlayback = false
        looper = AVPlayerLooper(player: p, templateItem: AVPlayerItem(url: u))
        video.player = p
        go()
    }
    override func didMoveToWindow() { super.didMoveToWindow(); go() }
    private func go() { if wants, window != nil { video.player?.play() } else { video.player?.pause() } }
}
