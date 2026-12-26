**Seemless for iOS 1.2.1** — the native iOS version of Seemless (SwiftUI + AVAudioEngine), at feature level with the Android 1.2.1 app wherever iOS allows. Unsigned IPA for **SideStore**; Seemless is **not on the App Store**.

### Install
1. Download `Seemless-iOS-1.2.1-unsigned.ipa` and `SHA256SUMS.txt`, and check: `shasum -a 256 -c SHA256SUMS.txt`
   (SHA-256 `95161c7d6e92d48526f71e8068bdf4fa2ace212005f29b91c0522be7864786ba`, 3,846,633 bytes).
2. Put the IPA on your iPhone (AirDrop, Files or Safari).
3. SideStore › My Apps › **+** › choose the IPA. SideStore signs it with your own Apple Account. With a free account, refresh it within 7 days.

No extra entitlements are needed beyond background audio (no Cyanide). To sign it yourself, see `ios/BUILD.md`.

### Supported
- iOS **16.0 or later**, 64-bit (arm64) iPhones. Built for the iPhone 12 Pro Max.
- Audio: FLAC, WAV, AIFF, ALAC, AAC/M4A, MP3, Ogg Vorbis. Not supported: Opus, APE, WMA, DSD, DRM-protected Apple Music songs.

### What's in it
Smart Loop (the 1.0 detector, identical results to Android), sample-accurate seamless loops, the loop editor and saved loops; gapless playback and **AutoMix** (beat-matched mixes, crossfades); **volume normalisation** (EBU R128, never clips; ReplayGain tags), a **10-band equalizer** with presets, and a **visualizer** that follows the real audio; queue, smart shuffle and repeat; listening history, **Recap** (day/week/month/year), statistics, the listening calendar and **all 54 achievements**; playlists and **smart playlists**; duplicates; a **tag editor** (FLAC/MP3 files rewritten safely, other formats edited in the library); **synced lyrics** (embedded, imported .lrc/.txt, or LRCLIB with your permission); **Last.fm and ListenBrainz** scrobbling (your own credentials, kept in the Keychain); 11 themes and accent colours; loop export/import compatible with Android and desktop; online cover art (MusicBrainz, opt-in); the queue comes back at launch. A 1.2.1 iOS library upgrades automatically (the old file is kept as a backup).

**Also in this build (the 1.2.1+ overhaul):** changing the theme or accent no longer sends you back to
the first tab (and never interrupts playback); accent from the playing song's or the viewed album's
artwork, contrast-adjusted; album pages (and tapping an album opens that album); an evenly spaced
album grid; artist pages; an editor for song and album information (composer, lyrics, artwork from
Photos or Files; it says whether the file or only Seemless's library was changed); favourites
everywhere, with Favourite Albums / Favourite Artists filters; sorting in every section; a faster
Search that opens on a few random albums; **full backup and restore** (one ZIP in Files, optionally
with audio; merge or replace); **music folders** (play songs where they are in Files); Seemless's own
folder in the Files app with exports; **Loop Insights**; the mini-player no longer covers the tab bar.
Details: `ios/UI_IMPROVEMENT_REPORT.md`, `ios/DATA_BACKUP_FORMAT.md`.

Full feature table with the status and tests of each item: `ios/FEATURE_PARITY.md`.

### Known limitations — please read
- **Not tested on a physical iPhone.** Everything was tested automatically: 119 engine tests on Linux and macOS (many compared with values from the Android code), 17 app tests and 9 UI tests on the iOS Simulator, and the Android reference tests. Background playback, lock-screen/AirPods controls, calls, Bluetooth, the Files app, real music folders and the SideStore install itself have not been checked on a device.
- The lock-screen favourite button is offered to iOS, but iOS decides whether to show it; on iPhone lock screens it usually does not appear (CarPlay and some accessories may show it). The heart in the app always works.
- After restoring a backup, sign in to Last.fm / ListenBrainz again and choose your music folders again (sign-ins and folder access are never stored in backups).
- Not implemented yet: song identification, the shareable recap card, launch-page setting, per-output EQ, background (screen-off) library scans, the audio-signature check when importing loops matched only by title/artist, SYLT lyrics from MP3 files.
- iOS restrictions: songs come from Files — imported, or played from folders you choose (iOS apps cannot scan the whole device like Android); Apple Music songs cannot be played; CarPlay needs an Apple entitlement that SideStore installs cannot have.
- Scrobbling, LRCLIB and MusicBrainz were not tested against the live services.

Built by the iOS workflow from commit `d7bdb8f`. Android releases are unchanged.
