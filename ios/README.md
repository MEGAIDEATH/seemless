# Seemless for iOS

A native SwiftUI + AVAudioEngine port of the Android app (version 1.2.1). The loop detector, loop
renderer, AutoMix, loudness, equalizer, recaps, achievements, smart playlists, shuffle, lyrics,
scrobbling, tag writing and loop export are line-by-line Swift ports of the Kotlin `loopengine` and
`core` modules, and the tests compare them with values produced by the Kotlin code.

- [FEATURE_PARITY.md](FEATURE_PARITY.md): every Android feature, its iOS status and its tests.
- [IOS_MIGRATION_REPORT.md](IOS_MIGRATION_REPORT.md): architecture, decisions, limitations, test results.
- [BUILD.md](BUILD.md): building, testing, the unsigned IPA, signing and SideStore.
- [UI_IMPROVEMENT_REPORT.md](UI_IMPROVEMENT_REPORT.md): the 1.2.1+ UI audit — bugs found, causes, fixes and their tests.
- [DATA_BACKUP_FORMAT.md](DATA_BACKUP_FORMAT.md): the full-backup ZIP (manifest, checksums, restore rules).
- [RECOGNITION_AND_METADATA.md](RECOGNITION_AND_METADATA.md): Identify Song (ShazamKit), online information sources, reconciliation, artist profiles.
- [WIDGETS.md](WIDGETS.md): widgets, Live Activity, Control Center controls, Shortcuts — and their limits.
- [DOWNLOADS.md](DOWNLOADS.md): the Download Manager, its sources and their rules.
- [REPLAY.md](REPLAY.md): Replay, Rotation and shared recaps. [MILESTONES.md](MILESTONES.md): goals and how they count.
- [ZIP_IMPORT.md](ZIP_IMPORT.md): songs from ZIP files, Receive from Computer, and where songs are kept in Files.
- [SHARING.md](SHARING.md): sharing songs, albums, artists, playlists and recaps.
- [SYNC.md](SYNC.md): the same library on two iPhones, and why not CloudKit.
- [PROJECT_CONTEXT.md](PROJECT_CONTEXT.md): everything a new session needs to continue (decisions, rules, CI, state, open items).
- [PRODUCT_ROADMAP.md](PRODUCT_ROADMAP.md): who Seemless is for, what 1.2.2 addresses, what comes next.

Since 1.2.1+: theme and accent changes no longer reset navigation; album pages with stable album
identity; song and album information editor; favourites everywhere (and the lock-screen like command
where iOS shows it); sorting in every section; a faster Search; full backup and restore; music folders;
Seemless's folder in the Files app; and Loop Insights.

New in 1.2.2 ("the personalised music experience"): the mini-player never covers the last row of a
list; artwork always follows the playing song; favourite playlists; Identify Song (ShazamKit) and
opt-in online information (MusicBrainz, iTunes Search, Wikipedia) with careful reconciliation; artist
profiles cached offline; local **For You** mixes; loop availability (global switch, "Never Loop This
Song", statuses); collaborations listed under the primary artist; the Cosmic theme, Now Playing
backgrounds and artwork motion (all still with Reduce Motion / Low Power Mode); a simpler Now Playing;
widgets, an optional Live Activity, Control Center controls and Shortcuts. Library schema 4; older
libraries and backups upgrade automatically.

After 1.2.2 (release candidate): the Download Manager; New with a Following page; pages for any artist and release; full
song information; Rotation; monthly and yearly Replays; Milestones; playlist descriptions and pictures; a new Account page;
sharing of songs, albums, artists, playlists and recaps; profile export with password; sync through iCloud Drive.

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
      History/                listen tracking, recaps, calendar, achievements, loop statistics, medal art, text keys
      Library/                library index (stable album/artist ids, search), sorting, smart playlists, duplicates
      Lyrics/                 LRC / SYLT parsing, RTL, source priority
      Metadata/               FLAC / Vorbis-comment tags, tag writer (FLAC, ID3v2)
      Playback/               shuffle engine, repeat policy
      Portable/               loop export/import (ZIP + DEFLATE, SHA-256 fingerprint, import planner),
                              streaming ZIP64, full library backup/restore (manifest, checksums, merge/replace)
      Scrobble/               Last.fm, ListenBrainz, retrying de-duplicated queue
      Persistence/            models (schema 4 + migrations), JSON library store, history store, loop resolution
      Discovery/              MusicBrainz / iTunes / Wikipedia clients (rate limit, cache), artist profiles,
                              recognition records and reconciliation, the local For You mix engine
      Downloads/              matching, sources, queue, file checks
      Sync/                   merging libraries of several iPhones, the sync folder
      Visuals/                artwork palettes, the Cosmic starfield, motion policy (Reduce Motion, Low Power)
    Sources/CStbVorbis/       stb_vorbis 1.25 (MIT / public domain) for Ogg Vorbis
    Tests/                    parity with Kotlin goldens, renderer audio tests, persistence, decoding
  Seemless/                   the app
    Core/AudioEngine/         AVAudioFile source, PlaybackEngine (AVAudioEngine), audio session + lock screen
    Services/                 library import, music folders, backup/restore, Files exports, metadata editing,
                              artwork thumbnails, analysis, player, listening, sound analysis, scrobbling, Keychain,
                              online lyrics (LRCLIB) and artwork (MusicBrainz), both opt-in
    Features/                 Library home, songs/albums/artists/genres, playlists and smart playlists, search,
                              Now Playing (queue, lyrics, visualizer), loop candidates and editor, saved loops,
                              recap/statistics/achievements, tag editor and song info, settings and equalizer
  WidgetShared/               shared by app and widgets: widget snapshot, App Intents, Live Activity attributes
  SeemlessWidgets/            WidgetKit extension (iOS 17+): widgets, Live Activity, Control Center controls
  SeemlessTests/              app tests on the iOS Simulator (codecs, import, real engine rendered offline)
  SeemlessUITests/            UI tests on a seeded test library (album identity, theme, mini-player, search)
  scripts/                    test-audio generator and the Kotlin golden generator
```

## Build, test, install

See [BUILD.md](BUILD.md). In short: `brew install xcodegen && cd ios && xcodegen generate`, then build
in Xcode; `swift test` in `Packages/SeemlessCore` runs the engine tests anywhere Swift runs.

`Seemless-iOS-1.2.2-unsigned.ipa` and `SHA256SUMS.txt` are on the `ci-results-ios` branch (and the
workflow artifact); no GitHub release has been published for iOS (notes in [RELEASE_NOTES.md](RELEASE_NOTES.md)).
Install it with SideStore (it signs the IPA with your own Apple Account). Supported: iOS 16 or later,
64-bit iPhones; written and tested for the iPhone 12 Pro Max on the iOS Simulator — not yet on a device.
