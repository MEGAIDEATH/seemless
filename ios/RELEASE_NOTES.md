**Seemless for iOS 1.2.1** — the native iOS version of Seemless (SwiftUI + AVAudioEngine), at feature level with the Android 1.2.1 app wherever iOS allows. Unsigned IPA for **SideStore**; Seemless is **not on the App Store**.

### Install
1. Download `Seemless-iOS-1.2.1-unsigned.ipa` and `SHA256SUMS.txt`, and check: `shasum -a 256 -c SHA256SUMS.txt`
   (SHA-256 `38376d643127a1fbac1f7962d6fa712d082160937e34416f2add307847784997`, 2,907,455 bytes).
2. Put the IPA on your iPhone (AirDrop, Files or Safari).
3. SideStore › My Apps › **+** › choose the IPA. SideStore signs it with your own Apple Account. With a free account, refresh it within 7 days.

No extra entitlements are needed beyond background audio (no Cyanide). To sign it yourself, see `ios/BUILD.md`.

### Supported
- iOS **16.0 or later**, 64-bit (arm64) iPhones. Built for the iPhone 12 Pro Max.
- Audio: FLAC, WAV, AIFF, ALAC, AAC/M4A, MP3, Ogg Vorbis. Not supported: Opus, APE, WMA, DSD, DRM-protected Apple Music songs.

### What's in it
Smart Loop (the 1.0 detector, identical results to Android), sample-accurate seamless loops, the loop editor and saved loops; gapless playback and **AutoMix** (beat-matched mixes, crossfades); **volume normalisation** (EBU R128, never clips; ReplayGain tags), a **10-band equalizer** with presets, and a **visualizer** that follows the real audio; queue, smart shuffle and repeat; listening history, **Recap** (day/week/month/year), statistics, the listening calendar and **all 54 achievements**; playlists and **smart playlists**; duplicates; a **tag editor** (FLAC/MP3 files rewritten safely, other formats edited in the library); **synced lyrics** (embedded, imported .lrc/.txt, or LRCLIB with your permission); **Last.fm and ListenBrainz** scrobbling (your own credentials, kept in the Keychain); 11 themes and accent colours; loop export/import compatible with Android and desktop; online cover art (MusicBrainz, opt-in); the queue comes back at launch. A 1.2.1 iOS library upgrades automatically (the old file is kept as a backup).

Full feature table with the status and tests of each item: `ios/FEATURE_PARITY.md`.

### Known limitations — please read
- **Not tested on a physical iPhone.** Everything was tested automatically: 100 engine tests on Linux and macOS (many compared with values from the Android code), 17 app tests on the iOS Simulator, and the Android reference tests. Background playback, lock-screen/AirPods controls, calls, Bluetooth and the SideStore install itself have not been checked on a device.
- No automated UI tests for the screens.
- Not implemented yet: song identification, the shareable recap card, launch-page setting, per-output EQ, background (screen-off) library scans, the audio-signature check when importing loops matched only by title/artist, SYLT lyrics from MP3 files.
- iOS restrictions: songs are imported from Files (iOS apps cannot scan the device's music like Android); Apple Music songs cannot be played; CarPlay needs an Apple entitlement that SideStore installs cannot have.
- Scrobbling, LRCLIB and MusicBrainz were not tested against the live services.

Built by the iOS workflow from commit `54deeb5` (the tagged commit only adds documentation). Android releases are unchanged.
