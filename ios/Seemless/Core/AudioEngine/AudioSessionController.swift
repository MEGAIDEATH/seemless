import AVFoundation
import MediaPlayer
import UIKit

/// Audio session, interruptions, route changes and the lock screen / Control Center. Main thread only.
final class AudioSessionController {
    struct Handlers {
        var play: () -> Void
        var pause: () -> Void
        var togglePlayPause: () -> Void
        var next: () -> Void
        var previous: () -> Void
        var seekMs: (Int64) -> Void
        /// Lock screen / accessory "like": toggles the current song's favourite. Returns the new state.
        var toggleFavorite: () -> Bool?
        /// A phone call or another app took the audio: playback was stopped by the system.
        var interrupted: () -> Void
        /// The interruption ended and iOS says playback may resume.
        var resumeAfterInterruption: () -> Void
        /// Headphones (or another output) were disconnected: pause, as iOS apps are expected to.
        var outputLost: () -> Void
        /// The audio engine's configuration changed (its object comes with the notification).
        var engineNeedsRestart: (AnyObject?) -> Void
        /// iOS restarted its media services: the engine has to be built again.
        var mediaServicesReset: () -> Void
    }

    private var observers: [NSObjectProtocol] = []
    private let handlers: Handlers

    init(handlers: Handlers) {
        self.handlers = handlers
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            if type == .began { self?.handlers.interrupted() }
            else if options.contains(.shouldResume) { self?.handlers.resumeAfterInterruption() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            if reason == .oldDeviceUnavailable { self?.handlers.outputLost() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            self?.handlers.mediaServicesReset()
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            self?.handlers.engineNeedsRestart(note.object as AnyObject?)
        })
        setUpRemoteCommands()
    }

    func activate() { KeepRunning.shared.stop(playing: true); try? AVAudioSession.sharedInstance().setActive(true) }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.handlers.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.handlers.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.handlers.togglePlayPause(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.handlers.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.handlers.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.handlers.seekMs(Int64(e.positionTime * 1000)); return .success
        }
        // Favourite from outside the app. iOS decides where (and whether) this appears — since iOS 16
        // the lock screen of an iPhone generally does not show it, while CarPlay, some accessories and
        // other system surfaces may. Seemless registers it properly and keeps its state in sync;
        // the heart in the app is always available.
        c.likeCommand.isEnabled = true
        c.likeCommand.localizedTitle = "Favourite"
        c.likeCommand.localizedShortTitle = "Favourite"
        c.likeCommand.addTarget { [weak self] _ in
            guard let self, let on = self.handlers.toggleFavorite() else { return .noActionableNowPlayingItem }
            self.setFavoriteState(on); return .success
        }
        for cmd in [c.skipForwardCommand, c.skipBackwardCommand, c.seekForwardCommand, c.seekBackwardCommand, c.changeRepeatModeCommand, c.changeShuffleModeCommand] {
            cmd.isEnabled = false
        }
    }

    /// Reflects the current song's favourite state in the like command (filled heart where shown).
    func setFavoriteState(_ on: Bool) {
        let c = MPRemoteCommandCenter.shared().likeCommand
        c.isActive = on
        c.localizedTitle = on ? "Remove from Favourites" : "Favourite"
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// Updates the lock screen and Control Center. iOS moves the time forward by itself between updates.
    func updateNowPlaying(title: String, artist: String?, album: String?, artwork: MPMediaItemArtwork?, durationMs: Int64, positionMs: Int64, playing: Bool, looping: Bool, favorite: Bool) {
        setFavoriteState(favorite)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artist { info[MPMediaItemPropertyArtist] = looping ? "\(artist) · Looping" : artist }
        else if looping { info[MPMediaItemPropertyArtist] = "Looping" }
        if let album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
    }

    func clearNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
