# Seemless for iOS

A native SwiftUI + AVAudioEngine port of the Android app (version 1.2.1). The loop detector, loop
renderer, AutoMix, loudness, equalizer, recaps, achievements, smart playlists, shuffle, lyrics,
scrobbling, tag writing and loop export are line-by-line Swift ports of the Kotlin `loopengine` and
`core` modules, and the tests compare them with values produced by the Kotlin code.

- [FEATURE_PARITY.md](FEATURE_PARITY.md): every Android feature, its iOS status and its tests.
- [IOS_MIGRATION_REPORT.md](IOS_MIGRATION_REPORT.md): architecture, decisions, limitations, test results.
- [BUILD.md](BUILD.md): building, testing, the unsigned IPA, signing and SideStore.

The IPA is unsigned and meant for SideStore (or your own signing). Seemless is not on the App Store.

```
ios/
  project.yml                 XcodeGen spec (the .xcodeproj is generated, not committed)
  Packages/SeemlessCore/      platform-independent Swift package (also tested on Linux)
    Sources/SeemlessCore/
      LoopDetection/          Features (FFT, chroma, bands), BeatTracker, LoopAnalyzer, manual-loop tools
      Audio/                  LoopRenderer, PlaybackChain (gapless, AutoMix, gain, EQ), loudness, equalizer,
                              spectrum, crossfade, lock-free ring buffer, WAV + Ogg Vorbis sources
      AutoMix/                mix analysis, planner, WSOLA time-stretch, transition renderer
      History/                listen tracking, recaps, calendar, achievements, medal art, text keys
      Library/                smart playlists, duplicates
      Lyrics/                 LRC / SYLT parsing, RTL, source priority
      Metadata/               FLAC / Vorbis-comment tags, tag writer (FLAC, ID3v2)
      Playback/               shuffle engine, repeat policy
      Portable/               loop export/import (ZIP + DEFLATE, SHA-256 fingerprint, import planner)
      Scrobble/               Last.fm, ListenBrainz, retrying de-duplicated queue
      Persistence/            models (schema 2 + migration), JSON library store, history store, loop resolution
    Sources/CStbVorbis/       stb_vorbis 1.25 (MIT / public domain) for Ogg Vorbis
    Tests/                    parity with Kotlin goldens, renderer audio tests, persistence, decoding
  Seemless/                   the app
    Core/AudioEngine/         AVAudioFile source, PlaybackEngine (AVAudioEngine), audio session + lock screen
    Services/                 library import, analysis, player, listening, sound analysis, scrobbling, Keychain,
                              online lyrics (LRCLIB) and artwork (MusicBrainz), both opt-in
    Features/                 Library home, songs/albums/artists/genres, playlists and smart playlists, search,
                              Now Playing (queue, lyrics, visualizer), loop candidates and editor, saved loops,
                              recap/statistics/achievements, tag editor and song info, settings and equalizer
  SeemlessTests/              app tests on the iOS Simulator (codecs, import, real engine rendered offline)
  scripts/                    test-audio generator and the Kotlin golden generator
```

## Build, test, install

See [BUILD.md](BUILD.md). In short: `brew install xcodegen && cd ios && xcodegen generate`, then build
in Xcode; `swift test` in `Packages/SeemlessCore` runs the engine tests anywhere Swift runs.

The release `ios-v1.2.1` (notes in [RELEASE_NOTES.md](RELEASE_NOTES.md)) is to carry `Seemless-iOS-1.2.1-unsigned.ipa`
and `SHA256SUMS.txt`; until it is published they are on the `ci-results-ios` branch.
Install it with SideStore (it signs the IPA with your own Apple Account). Supported: iOS 16 or later,
64-bit iPhones; written and tested for the iPhone 12 Pro Max on the iOS Simulator — not yet on a device.
