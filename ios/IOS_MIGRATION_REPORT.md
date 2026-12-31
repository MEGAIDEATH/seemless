# Seemless: Android → iOS migration report

Branch `ios/main`, folder `ios/`. The Android, desktop and Kotlin code is unchanged.
Feature-by-feature status: [FEATURE_PARITY.md](FEATURE_PARITY.md). Build and install: [BUILD.md](BUILD.md).

This report covers two milestones: the first iOS port (loop engine, library, player) and the
**full-parity milestone** (everything else the Android app does that iOS allows: AutoMix,
normalisation, equalizer, visualizer, gapless, queue/shuffle/repeat, history, recaps, statistics,
achievements, playlists, smart playlists, duplicates, tag editing, lyrics, scrobbling, themes, loop
export/import, online artwork and lyrics, data migration).

## 1. Original Android architecture (from the code)

| Area | Implementation |
|---|---|
| Language / UI | Kotlin 2.0, Jetpack Compose (minSdk 26, targetSdk 35) |
| Modules | `loopengine` (pure Kotlin/JVM: detector, renderer, DSP, container parsers), `core` (shared logic: tags, recaps, smart playlists), `app` (Android), `desktop` (Compose Desktop) |
| Playback | `SeemlessAudioEngine`: an `AudioTrack` fed by `LoopRenderer` (two MediaCodec decoders, correlation-adaptive crossfade), inside a Media3 `MediaSessionService` for background playback and Android Auto |
| Loop detection | `LoopAnalyzer` (algorithm version 4 = the 1.0 section-loop detector): decimation, FFT features (32 log bands, chroma, flux), beat tracking (autocorrelation + dynamic programming), exhaustive time-lag search, refinement, beat snapping, penalties, waveform cross-correlation at the seam, diversity selection of the top 3 |
| Manual loops | Waveform editor, loops stored with seam fingerprints |
| Storage | Room (SQLite): tracks, analyses, candidates, selections, history, favourites, playlists |
| Codecs | MediaCodec (FLAC, MP3, AAC, ALAC via own MP4 parser, Vorbis/Opus via own Ogg parser), raw WAV/AIFF |
| Extras | Lyrics (embedded, .lrc, optional online), achievements/recaps/statistics, AutoMix, ReplayGain, equalizer, metadata editor, scrobbling, themes, visualizer |
| Permissions | READ_MEDIA_AUDIO, foreground service (media playback), notifications, wake lock, internet |

**70 % rule:** not part of the current version. 1.2.0 briefly required loops to cover 70 % of the
song; 1.2.1 went back to the 1.0 detector at the user's request. The iOS port uses the 1.2.1
behaviour and thresholds unchanged (loops ≥ 8 s, score ≥ 55 %, at most 3 diverse candidates).

## 2. iOS architecture

| Layer | Implementation |
|---|---|
| `SeemlessCore` (Swift package, Foundation only, also builds and is tested on Linux) | Ports of `loopengine` (`Features`, `BeatTracker`, `LoopAnalyzer`, `Crossfade`, `LoopRenderer`, `AutoMix`, `AutoMixRender`, `Wsola`, `Loudness`, `Equalizer`, `Spectrum`) and `core` (`ListenTracker`, `Recaps`, `ListeningCalendar`, `Achievements`, `MedalArt`, `ListeningStats` patterns, `TextKey`, `Lyrics`, `ShuffleEngine`, `RepeatPolicy`, `SmartPlaylists`, `Duplicates`, `TagWriter`, `Scrobbling`, `LoopArchive`, `FileIdentity`); `PlaybackChain` (the render logic of the Android engine: gapless hand-over, AutoMix, gain glide, EQ); lock-free SPSC ring buffer; WAV and Ogg Vorbis sources; FLAC/Vorbis-comment tags; ZIP/DEFLATE, SHA-256, MD5, CRC-32 in pure Swift; JSON library store (schema 2) with migration; history store |
| App (SwiftUI, iOS 16+) | `PlaybackEngine` (AVAudioEngine; producer thread runs `PlaybackChain`, render callback copies from the ring and feeds the visualizer), `AudioSessionController`, `PlayerController` (queue, shuffle, repeat, gapless/AutoMix offers, normalisation, EQ, queue restore), `ListeningService`, `SoundAnalysisService`, `ScrobbleController` (Keychain), `AnalysisService`, `LibraryImporter`, `OnlineLyrics` (LRCLIB) and `OnlineArtwork` (MusicBrainz), both opt-in; screens: Library home, Songs/Albums/Artists/Genres, Playlists/Smart Playlists, Search, Now Playing (queue, lyrics, visualizer, AutoMix notice), Loop Candidates, Loop Editor, Saved Loops, Recap/Statistics/Achievements, Tag Editor, Song Info, Settings, Equalizer, Duplicates, Scrobbling, Loop import review |
| Persistence | `library.json` (tracks, loops, analyses, settings, playlists, smart playlists, achievements, queue), `history.json` (listens), `history-recent.json` (listens since `history.json` was last written; merged at launch and when the app is left), `open-listen.json` (crash recovery), `scrobble-queue.json`, all written atomically in Application Support. Credentials only in the Keychain. |
| Build | XcodeGen spec (`project.yml`), deployment target iOS 16.0, Swift 5 language mode, no third-party Swift dependencies |

## 3. Reused algorithms (ported, not redesigned)

The detector and renderer were translated line by line. Kotlin semantics were reproduced where they
affect results: `roundToInt` (floor(x + 0.5)), truncating `toInt`, Float vs Double arithmetic at the
same places, and stable sorting (TimSort). Result: on the four test recordings the Swift detector
returns **the same loop frames, scores, tempo and waveform** as the Kotlin detector (`goldens.json`,
generated by running `loopengine` itself, see `scripts/kotlin_goldens`). The same holds when the
audio comes through iOS's FLAC decoder.

## 4. Rewritten components

- **Playback engine.** Android writes to an `AudioTrack`; iOS uses `AVAudioEngine` with an
  `AVAudioSourceNode`. The ported `LoopRenderer` runs on a producer thread and fills a 0.375 s lock-free
  ring; the render callback only copies from the ring (no decoding, locks or allocation on the real-time
  thread). Loop transitions are part of the rendered stream, so they are sample-accurate and never depend
  on timers or seeks. Seeks flush the ring; a position map converts frames heard into file positions
  across loop jumps.
- **Decoding.** MediaCodec → `AVAudioFile` (FLAC, ALAC, WAV, AIFF, CAF, AAC, MP3). Ogg Vorbis, which iOS
  cannot decode, uses stb_vorbis 1.25 (single C file, MIT / public domain, maintained; last commit
  2026-12-11), wrapped in a small C module.
- **Library.** Android scans MediaStore. iOS apps cannot list the device's music files, so songs are
  imported with the document picker (or "Open in Seemless" from Files) and **copied** into the app's
  storage, which keeps saved loops valid when the original is moved or deleted.
- **Tags.** AVFoundation for MP3/M4A/AIFF/WAV; Seemless's own reader for FLAC and Ogg Vorbis comments
  and pictures (AVFoundation does not expose them reliably).
- **Persistence.** Room → JSON store (see above).
- **Lock screen, interruptions, routes.** Media3 session → `MPNowPlayingInfoCenter`,
  `MPRemoteCommandCenter`, `AVAudioSession` interruption / route-change / media-services-reset
  notifications, `AVAudioEngineConfigurationChange`.

- **Playback chain.** The Android engine's render logic (`SeemlessAudioEngine.renderChunk`) became
  `PlaybackChain` in the core package so it can be tested on Linux: the next song is opened ahead and
  starts at the exact last sample of the current one; an AutoMix plan is rendered from its mix-out
  sample; the incoming song becomes current at the middle of the overlap; loudness gain glides over
  0.75 s (a straight glide; Android recomputes the slope per buffer, which makes its glide slightly
  exponential — inaudible either way); the equalizer keeps its filter state across buffers, loop jumps
  and transitions. Events (hand-over, loop pass, mix start/end, end) are tagged with the output frame
  and delivered to the UI only when that audio is actually heard.
- **Visualizer.** The render callback appends the samples being played to a lock-free ring; the view
  analyses the newest 2048 samples 30 times a second, so the bars show what is heard, not what was
  rendered 0.37 s earlier.
- **Listening history.** Room tables → `HistoryStore` (JSON), with the same listen records, day
  summaries computed from them, insert-only achievement unlocks, and crash recovery of the open listen.
- **Tag writing.** The Kotlin writer was ported byte for byte (the tests compare MD5s of the written
  files). Files are rewritten into a complete copy that replaces the original only when it is done; the
  original tag values are kept on the track so an edit can be reverted. Formats the writer does not
  handle (M4A, Ogg, WAV — Android cannot write them either) are edited in the library only, and the
  editor says so.
- **Scrobbling credentials.** Android can embed a Last.fm key at build time; iOS never does — the user
  enters their own API key and secret (stored in the Keychain), as the prompt requires.
- **ZIP.** iOS has no public ZIP API, so the loop export uses a small pure-Swift ZIP writer (stored
  entries) and reader (stored and DEFLATE, CRC-checked), tested against a real Kotlin-written export.

## 5. Audio decisions and trade-offs

- **No timer-based looping.** The seam is rendered from two independent decoders, exactly as on Android.
- **Crossfade.** The detector recommends a length per seam (25 ms for well-matched waveforms, up to
  200 ms for textures) with a correlation-adaptive constant-power curve: no level dip and no +3 dB bump.
  Settings can override it (0 ms = sample-exact cut, 10–200 ms). Crossfading alters the audio slightly
  across the seam; a 0 ms cut keeps the original samples but can click if the waveforms do not match,
  which is why automatic is the default. The editor offers zero-crossing snapping for hand-set loops.
- **Resampling.** Audio is decoded at the file's rate; AVAudioEngine's mixer converts to the output rate.
- **Latency of loop changes.** Changes apply to audio not yet rendered (≤ 0.375 s ahead), seeks are immediate.
- **Multichannel files** play their first two channels.
- **Normalisation never clips.** One fixed gain per track (or album), capped so the true peak stays at
  −1 dBTP; no limiter or compressor. ReplayGain tags are used when present, otherwise the track is
  measured once (EBU R128 / BS.1770-4) the first time it plays.
- **EQ headroom.** With clipping protection (default) the level drops by the largest boost.
- **AutoMix never touches a looping song.** A song whose seamless loop is on never ends, so it never
  hands over (Android behaves the same); the next track of the same album plays gaplessly.

## 6. Codec support

| Format | Decoder | Verified |
|---|---|---|
| FLAC, ALAC (M4A), WAV, AIFF | Core Audio | bit-exact against the WAV, sample-exact seeking |
| MP3, AAC (M4A) | Core Audio | length within encoder padding, seeks consistent with sequential decoding (r > 0.999) |
| Ogg Vorbis | stb_vorbis | full decode, sample-exact seeking; detector finds the same loop as on the WAV (±30 ms) |
| Ogg Opus, FLAC-in-Ogg, APE, WMA, DSD | — | rejected at import with a message |
| Apple Music / iTunes purchases with DRM | — | cannot be read by any third-party app |

## 7. Platform limitations

- **Music library access.** iOS apps cannot scan the device's music files the way Android's MediaStore
  allows. Songs are imported from Files, or read from music folders the user picks (security-scoped
  bookmarks; access must be granted again after a restore or on another device). Apple Music songs are
  DRM-protected and cannot be decoded.
- **Lock-screen favourite.** Seemless registers `likeCommand` and keeps its state current, but iOS
  decides where it appears; on iPhone lock screens it is generally not shown since iOS 16.
- **CarPlay** needs Apple's `com.apple.developer.carplay-audio` entitlement (paid developer account,
  granted on request); a SideStore install cannot carry it.
- **Background library scans** (Android's WorkManager) would need `BGProcessingTask`; the iOS scan runs
  while the app is open (and continues briefly in the background with audio playing).
- **Scrobbling and online lookups** depend on Last.fm, ListenBrainz, LRCLIB, MusicBrainz and the Cover
  Art Archive. They are opt-in and were not exercised against the live services in CI.
- **SideStore with a free account:** apps must be refreshed every 7 days.

## 8. Tests (CI, `.github/workflows/ios.yml`; final run on commit `d7bdb8f`)

| Suite | Where | Result |
|---|---|---|
| SeemlessCore: 119 tests | Linux (Swift 5.10) | 119 / 119 passed |
| SeemlessCore: 119 tests | macOS (Xcode 26.6 toolchain) | 119 / 119 passed |
| App: 17 tests | iOS Simulator (iPhone 17, iOS 26.5) | 17 / 17 passed |
| UI: 9 tests on a seeded test library | iOS Simulator (iPhone 17, iOS 26.5) | 9 / 9 passed |
| Android reference: `loopengine` 54 tests, `core` 71 tests | JVM (unchanged Kotlin code, run for 1.2.1) | 125 / 125 passed |

New in 1.2.1+: `LibraryIndexTests` (album/artist identity incl. same title by different artists,
missing artwork, spelling variants and unknown albums; the fourth album resolves to itself; sorting with
missing values and stable ties; sort preferences per section; search ranking, grouping and
cancellation; 5,000 songs indexed in 0.35 s, sorted in 0.15 s, searched in 0.009 s on the Linux CI
machine in a debug build), `BackupTests` (300 songs with audio, artwork, loops, playlists, history and
settings exported, restored into an empty library and compared field by field and byte by byte; merge
with duplicate detection and remapped loops/history; replace; damaged, foreign and newer archives
refused; no credentials or device bookmarks; ZIP64 with 65,600 entries; size estimate),
`LoopStatisticsTests`, `testSchema3DecodesOlderData`, `testAudioVerificationDetectsChanges`.
UI tests: each album opens itself (all seven positions), same-title albums stay separate, even album
grid, theme and accent changes keep the tab and the navigation of other tabs, theme persists across
launches, the mini-player never overlaps a tab button (default and Accessibility XXXL text, with the
keyboard up) and every tab stays reachable, Search opens on a few albums.

What the core tests compare with the **Kotlin reference** (goldens produced by running the Kotlin code
on the same input — `scripts/kotlin_goldens/*.kt`, `scripts/make_history_goldens.sh`):

- Loop detector: same loop frames, scores, tempo and waveform on 4 recordings.
- History: a generated 2,746-listen history (time-zone changes, skips, placeholders, accents) —
  first-heard counts, every day summary, 6 week/month/year recaps (tops, uniques, monthly, milestones,
  comparison), the calendar levels, and the progress and unlock date of all 54 achievements; text keys.
- Loudness: integrated LUFS, true peak, sample peak and playback gain of 4 recordings (within 1e-6).
- Equalizer: response and output samples of all 12 presets. Spectrum levels for a 1 kHz tone.
- AutoMix: the analysis of 4 recordings, 4 transition plans (including explanations), and a rendered
  beat-matched transition with tempo stretch and bass swap (energy and a weighted checksum).
- Tag writer: MD5 of the files written for 4 edits (FLAC and ID3v2.3, with and without a picture) are
  identical to the Kotlin writer's.
- Loop export: a ZIP written by the Kotlin `LoopArchive` (DEFLATE) is read; the file fingerprint of
  two fixtures equals Kotlin's `FileIdentity.quickHash`.

Other core tests: listen tracking (pauses, loop passes, skip rule, crash recovery, no double counting),
gapless hand-over (sample-exact), AutoMix start/hand-over/fallback in the chain, gain glide, EQ state
across buffers, loop-pass events, shuffle (permutation, skip bias, recency, diversity), repeat policy,
smart playlists (rules, built-ins, Kotlin-compatible JSON), duplicates, LRC/SYLT/RTL, scrobbling
(MD5 signature, Last.fm error mapping and encoding, ListenBrainz payload, de-duplicated retry queue
with back-off), SHA-256/CRC-32 vectors, ZIP round trip, import planner, migration of a real schema-1
library (backup kept, nothing lost), unreadable files kept aside, history persistence and recovery.

App tests on the Simulator: codecs through Core Audio (bit-exact lossless, sample-exact seeking), import,
restart and missing files, the real engine rendered offline (3 minutes of looping: 10 repetitions,
0 dropouts, largest step near seams 0.35 vs 0.49 in the music; loop off; seek; pause), **gapless
hand-over through the engine, an AutoMix transition through the engine (start → hand-over → end), the
equalizer with clipping protection (peak ≤ 1.0) and the visualizer reading real audio**, listens counted
once from playback events, tag editing (FLAC rewritten and read back, revert, M4A edited in the library),
playlists/smart playlists persistence, and loop export → import into a second library.

**Not tested:** anything on a physical iPhone (audio through real outputs, background playback,
lock-screen and AirPods controls, whether iOS shows the lock-screen favourite control, calls,
Bluetooth, long sessions, battery, SideStore installation, the Files app and real music folders on
iCloud Drive or external drives); Last.fm, ListenBrainz, LRCLIB and MusicBrainz were not called live.
Only the simulator was used.

## 9. Known issues and remaining gaps

See FEATURE_PARITY.md for the full list. Not implemented: song identification (MusicBrainz
suggestions), shareable recap card, launch-page setting, per-output EQ, weekday habit sections,
background (BGProcessingTask) library scans, the audio-signature check for loop imports matched by
metadata, reading SYLT lyrics from MP3 at import, Opus/APE/WMA. Blocked or entitlement-bound:
scanning the device's music, Apple Music songs, CarPlay. Multichannel files play their first two
channels. Online lookups are rate-limited by the services (MusicBrainz: 1 request/s).

## 9a. The 1.2.1+ overhaul (UI, library, data)

See UI_IMPROVEMENT_REPORT.md for each bug (cause, fix, test) and DATA_BACKUP_FORMAT.md for backups.
In short: theme and accent changes apply in place (the root view no longer changes identity); album
identity is a stable key instead of a list position and album/artist pages open by it; the Library
home, album and artist pages are scrolling pages with one control per tile; a song and album editor
(composer, lyrics, artwork) that writes FLAC/MP3 only after checking the rewritten copy carries
byte-identical audio and otherwise labels the edit as library-only; favourites with dates, the
lock-screen like command (shown where iOS chooses), album and artist favourite filters; one sort menu
for every section; Search over a background index; full backup/restore with a streaming ZIP64 writer,
manifest and checksums, merge or replace, staged and rolled back on failure; music folders through
security-scoped bookmarks; Seemless's folder in Files; Loop Insights from recorded listens. Library
schema 3 adds the new fields; older libraries and backups decode with defaults.

## 9b. iOS 1.2.2 — the personalised music experience

What changed, why, and how it was checked. Details: `FEATURE_PARITY.md` (1.2.2 table),
`RECOGNITION_AND_METADATA.md`, `WIDGETS.md`, `DATA_BACKUP_FORMAT.md`, `PRODUCT_ROADMAP.md`.

**Critical fixes.**
- *Mini-player over the last row.* Cause: the mini-player was added with a SwiftUI `safeAreaInset`
  on each tab (and with `tabViewBottomAccessory` on iOS 26.1); UI tests showed lists inside a
  `NavigationStack` did not inherit that inset, so the last row ended under the mini-player (measured:
  last row ends at y=791, mini-player starts at y=727). Fix: one architecture on every iOS version —
  the tab bar controller's child view controllers get `additionalSafeAreaInsets.bottom` equal to the
  measured mini-player height, and the mini-player is drawn in that space directly above the tab bar
  (hidden while the keyboard is up). Every UIKit/SwiftUI scroll view, pushed screens included, then
  ends above it.
- *Artwork not following automatic track changes.* Cause: a completed load compared the track id with
  a copy of itself, so a slow load of the previous song could land last and stay. Fix:
  `ArtworkLoader` gives every request a generation and drops stale completions; the image is cleared
  while a new song loads; the artwork's accessibility label names the song, which the UI test reads.

**Data.** Library schema 4 (playlist favourites, recognitions, For You choices, primary artist,
provenance, appearance settings), each field with a default; migration 3→4; backups carry the new data
and `data/artist-info.json`; older backups restore; no credentials in backups.

**Verification, separated by kind** (CI run on commit `961fd4a`):

| Kind | Result |
|---|---|
| Core unit tests, Linux (Swift 5.10) | 147 / 147 passed |
| Core unit tests, macOS (Xcode 26.6) | 147 / 147 passed |
| App tests, iOS Simulator (iPhone 17, iOS 26.5) | 36 / 36 passed |
| UI tests, iOS Simulator (iPhone 17) | 13 run, 10 passed, 3 failed — all three at the same step: the test could not identify the rows of the Playlists page (screenshots show the last playlist row above the mini-player). Songs, albums, artwork-following and every other UI test passed. A fix to the test (commit 7156c48) is pushed but its macOS job was repeatedly cancelled for lack of runners and has not run. |
| UI reachability tests on a small and a large simulator | Songs and albums passed on both; the Playlists step failed the same way as above |
| Release build for iPhone + IPA verification (widget extension embedded, entitlements) | Built and verified: `Seemless-iOS-1.2.2-unsigned.ipa`, 5,182,145 bytes, SHA-256 `95c376af487d474c70b5bc3210e9aa8fb222e964f04f6877870652610ab14fae`; arm64, iOS 16.0, App Group entitlement, widget extension (iOS 17.0), Live Activities |
| **Physical device (iPhone 12 Pro Max, the primary target)** | **Not done.** Nothing in 1.2.2 has been run on a physical iPhone. |

**Outstanding physical-device checks** (must be done before calling these features working):
1. Mini-player and last rows on the iPhone 12 Pro Max in every section, playing and paused, with the
   keyboard, at the largest text size, in several themes.
2. Artwork during gapless/AutoMix transitions and rapid skipping with real music.
3. Identify Song with a build signed with the ShazamKit App Service (and the expected failure message
   under SideStore).
4. Online information against the live MusicBrainz, iTunes Search and Wikipedia services.
5. Widgets on the Home and Lock Screen; App Group under SideStore (Settings › Widgets › Widget data);
   interactive buttons; Live Activity and Dynamic Island behaviour; Control Center controls (iOS 18+);
   Shortcuts/Siri phrases.
6. Battery and heat with Animated Gradient / Nebula / Audio Reactive / Cosmic backgrounds and the
   starfield; Low Power Mode and Reduce Motion fallbacks.
7. Animated GIF/WebP artwork from real files.
8. Upgrade from an installed 1.2.1 library and restore of a 1.2.1 backup on the device.

## 9c. Playback stability (first stage of the overhaul, after 1.2.2)

Found by reading the code; none of it has been measured on an iPhone.

| Cause | Change |
|---|---|
| Analysis of skipped songs went on, several files were decoded at once, loudness and AutoMix analysis could repeat | One queue, one job at a time, cancelled on song changes, once per file, 2 s after a song starts |
| The position redrew every screen ten times a second | Only the progress bar, synced lyrics and the loop editor's playhead follow it |
| The audio producer thread woke 200 times a second, also when paused | About 11 times a second while playing, asleep when paused |
| The whole library and history were encoded and written on the main thread after every song | Background queue; new listens in a small file, the library at most every 20 s |
| The next song was opened on the main thread, again after every small change | Background queue; not repeated when nothing changed |
| For You, widgets, achievements and the album index were computed for every listen | Off the main thread, limited in frequency, postponed while the device is hot |
| Long animated artwork could use hundreds of MB | At most 40 MB per animation; caches are emptied on memory warnings |
| Effects ran at full rate on a hot device | Half the rate at "serious", stopped at "critical", with background analysis; music is never interrupted |
| Audio stayed silent after iOS reset its media services | The engine is rebuilt at the same position |
| A damaged file could be retried endlessly | It is skipped; playback stops when nothing in the queue can be read |
| One full listen counted as two plays, and opening the app counted one | Counted once, when heard. Existing counts are not changed |

Tests: `PlaybackStabilityTests` (core) and `PlaybackStabilityAppTests` (simulator).

## 9d. Diagnostics and artwork (second stage of the overhaul)

**Diagnostics** (Settings › About › Diagnostics). `DiagnosticLog` (core) appends technical events to a file as
they happen, at most 400 kept, and stores the app's latest state (on every song change, pause and change of
foreground, and every 30 s). After a relaunch the previous run is classified: ended normally, removed in the
background, or gone without notice while on screen or playing. `Diagnostics` (app) also keeps the crash, hang,
processor and disk reports that iOS delivers through MetricKit (the newest ten of each kind).
- Never recorded: titles, artists, lyrics, searches, recordings, file paths, passwords, error message texts.
  Songs appear as library ids, servers by host name.
- Nothing is sent; "Share Report…" opens the share sheet.
- Limits: a fatal crash cannot be caught by the app. "Without notice" also covers closing Seemless in the app
  switcher. MetricKit reports arrive on a later launch, when iOS decides to deliver them, or never. Whether they
  are delivered to an app installed with SideStore has not been verified.
- Diagnostics are not part of a backup.

**Artwork.** The mini-player, Now Playing and the lock screen show one picture, `PlayerController.artwork`, which
follows the player instead of each view asking for itself. A load for a skipped song is cancelled, a picture that
could not be read is asked for again when the app returns to the foreground. Artwork views elsewhere used an
`onChange` closure that can see the view's previous song; the new song is now passed on explicitly.

Tests: `DiagnosticLogTests` (core), `CurrentArtworkTests` and `DiagnosticsAppTests` (simulator).

## 9e. Metadata Fetcher and artist information (fourth stage of the overhaul)

Details in RECOGNITION_AND_METADATA.md.

- Core: `Discovery/MetadataFetcher.swift` (catalogue items, client, limits, daily budget, matching, album
  proposals), `PrimaryArtist.sameLead` for comparing credits with guests, `ReconciledMetadata` with a
  catalogue entry, alternatives in proposals, `ArtistProfileStore.known`, `ResponseCache.trim`.
- App: `MetadataFetcherService` (token, permission), `ArtistInfoService` (moved out of
  `DiscoveryServices.swift`), `MetadataFetcherView`, `CatalogueItemView`, `AlbumMetadataReview`,
  `MetadataFetcherSettingsView`, `ArtistInfoSettingsView`.
- Data: optional `Track.catalogue`, optional artist-profile fields, `artistInfoForNewArtists`. No schema
  change; older libraries and backups open unchanged.
- Verified: 189 core tests on Linux, with results recorded from three real Actor runs. Not verified: any
  request to Apify from the app, and anything on an iPhone.

## 9f. AutoMix version 2 (fifth stage of the overhaul)

Based on the ideas of VertexSelection/automix-engine, reimplemented in Swift (no code, model or data
copied; its licence is LGPL-2.1 and its dependencies Rubber Band and Demucs cannot ship). Full
description and the table of what was and was not ported: `AUTOMIX.md`.

- Analysis version 2: per-bar voice estimate (voice band, centre of the stereo picture, syllable
  movement off the beat), phrase phase with confidence, beat drift at start and end. Old analyses
  are recomputed lazily; plans work without the new fields.
- `TransitionPlanner.plan` (app) chooses where to mix: phrase-aligned, singing over singing avoided,
  the next song's first section arriving as the overlap ends; tempo gaps up to 10 % shared between
  both songs; drifting grids fall back to a crossfade with a reason. `MixPlanner.plan` is unchanged
  (Android parity tests still pass).
- `MixTransition`: gradual tempo change of the ending song before the overlap, gradual return of the
  next song to its own tempo after it, then a sample-exact handover from the stretcher back to the
  source. Positions are anchored during stretched phases. Defaults render bit for bit as before.
- Tests: `TransitionPlannerTests` (11, generated songs: phrase and voice finding, planning, tempo
  meeting and return, seam-free handover, positions in the chain). Not heard on an iPhone.

## 9g. Settings and playlists (sixth stage of the overhaul)

- Settings show names and controls only. The explanations that were footers are in an info view
  (the ⓘ button of each settings page, `SettingsHelp.swift`). Warnings that matter at the moment of
  choosing stay where they are (the "Replace this library" restore warning, the audio-size note of a
  backup, songs without audio after a restore), and every confirmation dialog is unchanged.
- Playlists: a grid by default with four-cover artwork, or a list; the choice is remembered
  (`PlayerSettings.playlistLayout`). A segmented control separates the user's playlists from smart
  playlists (`playlistKind`, remembered). Delete from the grid's menu asks first.
- Playlist song rows: track number (from the song's tags), artwork, title and artist; no heart, no
  length. Favourites are untouched.
- Adding: a new Add to Playlist screen (search with clear and cancel, Library / Favourites / Recently
  Played, suggestions, artist, album and song results with add and check marks, a count of songs added,
  Done). Artists and albums open to their songs. A just-made add can be taken back with its check mark.
  Song menus offer Add to Playlist, Add Album to Playlist and Add Artist to Playlist. Adding never puts a
  song in twice and keeps album order (disc, track) and artist order (newest album first). Only local
  songs can be added.
- Data: two optional settings keys; older libraries and backups open with a grid of playlists.
- Tests: `PlaylistAddingTests` (core), `ListeningAppTests.testAddingToAPlaylist…` (app). The UI test
  now finds the last playlist by identifier, because the playlists are a grid by default.

## 9h. Home, Library and Account (seventh stage of the overhaul)

- Tabs: **Home, Library, Loops, Search** (Home first). Recap and Settings are no longer tabs; they live
  in **Account**, opened by the avatar at the top right of Home. A tab saved by an older version opens
  Home. Deep links: `recap` opens Home › Account › Recap, `foryou` opens Home.
- **Home**: Top Picks for You (large cards coloured from their artwork), Recently Played (albums, with a
  link to every recently played song), For You (the existing mixes, with all their functions:
  detail, saving, refreshing, exclusions and preferences are unchanged in `ForYouView`), and the
  time-of-day section. **Library** keeps its rows and Recently Added; Recently Played and For You were
  removed from it.
- **Top Picks** (`SeemlessCore/Discovery/TopPicks.swift`): scored from local listening (decaying over
  30 days, skips count against), favourites and play counts; just-heard items are weakened, loved but
  long-unheard ones raised ("Rediscover"), new albums raised; varied by day through a stable hash
  (FNV-1a with a SplitMix64 finaliser), so the same day shows the same picks and close candidates
  trade places from day to day; at most three of a kind and one per artist. Computed off the main
  thread; recomputed only when the library, history, playlists, mixes or day change.
- **Account**: local profile (name in settings, so it is in backups; the picture is a 512 px JPEG in
  `Profile/photo.jpg` beside the library, not in backups and never uploaded), this week and all-time
  listening, most played artists this month, Listening Recap, All-time Statistics, Achievements,
  Settings and Diagnostics. No online account.
- Tests: `TopPicksTests` (core: ranking, variety, same-day stability and day-to-day change,
  rediscover vs. just heard, a library without history), `testProfilePictureIsScaledSavedAndRemoved`
  (app). The UI tests now reach Settings and Recap through Home › Account and open the Library tab
  first, because Home is the first tab.

## 9i. New (eighth stage of the overhaul)

- A **New** tab (Home, New, Library, Loops, Search) recommends music that is not in the library. It
  stays empty until **Online Discovery** is turned on (on the New tab, or in Settings › Online), and
  then sends only artist names, and Apple's artist identifiers, to Apple's free iTunes Search and
  Lookup API. History, files and lyrics stay on the iPhone. The paid Metadata Fetcher (Apify) is not
  used here, because New makes many lookups and the Actor is billed per run.
- **New Releases** (out in the last 120 days) and **Earlier This Year** (121 to 365 days) are shown
  apart and labelled, so an older album never looks new. Future dates and albums already in the
  library are left out. Each shows artwork, title, artist, release date, Single/EP/Album and genre.
- **Songs You Might Like**: catalogue songs by the strongest artists, with the reason ("Because you
  follow…", "Because you play…"). A detail sheet shows song and album artwork, album, track number,
  release date, genre, length, explicit, **Open in Apple Music** and Follow. Nothing plays from the
  catalogue: Seemless still plays only local files.
- **Follow**: a star on every artist page and a Follow button in each detail sheet; the list is in
  New › Followed Artists. Follows are stored in the library (`followedArtists`, optional, so older
  libraries and backups load unchanged; a backup merge unions them).
- Ranking (`SeemlessCore/Discovery/NewMusic.swift`, documented in RECOGNITION_AND_METADATA.md):
  listening halves every 45 days (skips count against); favourites and play counts add weight; a follow adds +2 and
  multiplies by 1.5; a followed artist who is not in the library still counts. Songs score by the
  artist's weight, the catalogue's own ranking, recency (×1.2 within two years) and genre match (×1.3);
  at most three songs per artist and one per album, with live, remix and other versions of a song
  already in the library or list left out.
- Requests: lookups are batched (ten artists per request), spaced at least three seconds apart,
  cached for three days (artist identifiers for 90 days), and refreshed at most once a day unless
  pulled down. Works with little data: one followed artist or a handful of songs is enough.
- Tests: `NewMusicTests` (core: seeds from listening and follows, new versus earlier versus future,
  owned albums left out, song variety and version dedup, follows in snapshots and backups). The tab
  UI test now includes New.

## 9j. Artist, Album and Search pages (ninth stage of the overhaul)

- **Artist page** (`Features/Artist/ArtistPage.swift`): a 430-point picture under the navigation bar
  with the name set large over it (serif, italic, in the artwork's colour), Shuffle, Play and Follow,
  a card with songs, albums, plays, type, area, active years and genres, Top Songs (five, with a link
  to all), Albums (a shelf, with a link to the grid), Favourite Songs and About.
  The picture is the artist's photograph only when their own Wikipedia article (reached through the
  artist's MusicBrainz entry, and not a loose name match) has a picture on Wikimedia Commons; it is
  downloaded with Online Information on, scaled to 1400 px and kept in Caches, with a credit link to
  its Commons page (author and licence). Otherwise the backdrop is the artwork of the artist's most
  played album, blurred, so it is never presented as a photo of the artist.
- **Album page** (`Features/Album/AlbumPage.swift`): the artwork across the top fading into the page,
  title, artist link, one line of genre, year and quality (Lossless, Hi-Res Lossless, or the codec;
  nothing when the songs differ), Shuffle, Play and Add to Playlist, a two-line description with More
  when one is known, numbered songs (a heart only on favourites; artwork and artist on albums that mix
  artists), then the release date, length, format line (e.g. "FLAC · 24-bit / 96 kHz") and favourites
  below the songs. Descriptions come from Wikipedia through the artist's MusicBrainz release groups:
  only an exact title match (edition words such as "Deluxe Edition" ignored) with a linked article,
  only with Online Information on and the artist's information already downloaded; cached.
- **Genres**: Search lists the library's genres as tiles under its albums, and Library › Genres is the
  same grid. Each tile shows the artwork of a song of that genre (played and favourite songs a little
  more often), chosen with a seed that changes per app launch, so it is stable while the app runs;
  two genres avoid sharing an album; a genre without artwork gets a plain colour tile. Only genres in
  the tags appear.
- **Tab bar**: one appearance on every tab (it was transparent wherever a screen's content ended above
  it, so Search looked different from the other tabs).
- Tests: `GenreTilesTests`, `AlbumFactsTests`, `AlbumInfoTests` (core); UI:
  `testAlbumPageLeadsToArtistPageWithFollow`, `testSearchGenreTilesOpenTheirSongs`.

## 9k. Now Playing, Lyrics, Queue and visuals (tenth stage of the overhaul)

- **Now Playing** is one screen with three views that share the background, the progress bar and the
  controls, so they cannot drift apart: the artwork view (artwork as large as the screen allows, title,
  artist, favourite and More in round buttons, progress, transport), the lyrics view and the queue view.
  The bottom row switches Lyrics and Queue (tap again for the artwork) and has Close. Loop controls,
  the AutoMix notice, the visualiser and the decoded format are below the artwork view by scrolling.
  The Lyrics and Queue sheets are gone; their functions moved into the views.
- **Lyrics** (`LyricsPanel`): small artwork and title at the top; synced lines with the sung line large
  and white, the others dimmer and softly blurred with distance (no blur with Reduce Motion); tap a
  line to seek. The lyrics menu (import .lrc/.txt, LRCLIB only after its own permission, remove) is a
  round button at the bottom right. No lyrics: a plain "No lyrics for this song" with Import / Find
  Online; nothing is fetched without permission and nothing is made up.
- **Queue** (`QueuePanel`): pills for Shuffle, Repeat, loop playback (with loop features on) and
  AutoMix; the upcoming mix with Hear It / Skip; Continue Playing with artwork and artist, drag to
  reorder, swipe to remove, tap to play.
- **Beat Pulse** (artwork animation, stored as `audioReactive`): `BeatPulse` finds beats in the
  levels the visualiser's spectrum analyser already computes (bass spectral flux against its own
  recent average, at least 0.22 s apart): no new audio pipeline and nothing added to the render
  callback. Each beat kicks the artwork up to 6 % larger and it settles within about a third of a
  second; paused, it comes to rest. Drawn at up to 40 frames a second (20 when warm), still with
  Reduce Motion, Low Power Mode or off screen.
- **Aurora Flow** (new background): a deep wash of the artwork's darkest colour with four soft ribbons
  of its other colours drifting on slow sine paths (`AuroraFlow`), swelling slightly with the bass;
  no flashing (opacity at most 0.75), no particles. 20 frames a second, 10 when warm, still with
  Reduce Motion or Low Power Mode, stopped off screen and at critical heat. All earlier backgrounds
  are kept.
- Tests: `BeatPulseTests` (core: a beat on every kick of a 120 BPM pattern without double triggers,
  settled between beats, a held note is not a beat, paused comes to rest, Aurora moves slowly and
  swells without flashing).

## 9l. Playlist sharing between iPhones (eleventh stage of the overhaul)

- **Share Playlist…** (playlist menu and context menu) offers **Playlist Information** (names, order,
  tags, fingerprints, catalogue links and artwork; no audio) or **Playlist with Audio Files** (the same
  plus the unchanged song files). The estimated size is shown before exporting, a warning appears
  from 500 MB, the export shows progress and can be cancelled (the unfinished file is removed), then
  the iOS share sheet opens (AirDrop, Files, …). Packages are written to a temporary folder.
- **Import**: tapping a `.seemlessplaylist` file (or Playlists › + › Import Playlist…) shows the
  playlist, how many songs are on this iPhone and which are missing, before anything changes. From a
  package with audio the missing songs can be added (as new files; nothing replaced or deleted).
  Missing songs keep an Apple Music link when known and an "Import Music for Missing Songs…" button;
  once their music is imported they are placed in the playlist in order. A playlist name already in
  use gets a number.
- Format, matching and version rules: DATA_BACKUP_FORMAT.md › Playlist packages. No online sync.
- Tests: `PlaylistPackageTests` (core: information-only round trip keeps order and holds no audio,
  artwork once per album, audio files carried byte for byte and size estimated, cancelling leaves no
  file and an existing file is never overwritten, matching by fingerprint / file / tags / title with
  missing songs listed, foreign files and newer versions refused); UI:
  `testSharePlaylistShowsSizeAndBothMethods`.

## 9m. Download Manager (first stage of the refinement cycle)

> Removed on 29 December 2026 at the owner's wish, with its open music sources (see DISCOVERY.md, Apple Music links).

- Full design, sources, licences and matching rules: DOWNLOADS.md (in the history before 29 December 2026).
- New: `SeemlessCore/Downloads` (rules), `DownloadQueueManager`, `MusicFileImporter`, `DownloadLookup`, `DownloadSheet`,
  `DownloadsView`; `Track.download` (optional; older versions ignore it); an app delegate only for iOS's
  background-download call; `NSAllowsLocalNetworking` for tests against a server on the same machine.

## 9n. Refinement cycle, stages 2 to 7

- **Now Playing** covers the whole screen; the artist's name offers the artist and the album; loop controls are in More.
- **New**: Discover and Following; `ReleaseView` and `ArtistDetailView` also for releases and artists not in the library.
- **Song information**: track/disc totals, several genres, original date (kept apart from release, recording and reissue
  dates) from ID3, Vorbis comments, MP4 and RIFF, with the source of each field.
- **Rotation, Replay, Milestones**: REPLAY.md, MILESTONES.md. `PersonalCollections` works them out off the main thread after
  the history or library changed, at most every two minutes and never in the background (`PacedWork`).
- **Playlists**: description and picture (`PlaylistEditor`), stored beside the songs' artwork.
- **Sharing**: SHARING.md. **Profile export**: DATA_BACKUP_FORMAT.md. **Sync**: SYNC.md.
- **Account** redesigned: picture, name, Following, Replay, Your Milestones, Listening Statistics, then Sync, Export, Settings,
  Diagnostics.
- Songs without music here ("Not on this iPhone"): importing or rescanning their file gives it to the listed song
  (`LibraryStore.attachAudio`) and adds no second one.

**Verification of the refinement cycle** (28 Dec 2026). The full run 52227681498 tested commit `b6efa2a`; the parts that a GitHub
computer lost or that ran out of time were repeated on later commits, which change only tests and the workflow, not the app.

| Kind | Result |
|---|---|
| Core unit tests, Linux and macOS | 319 on macOS, 0 failures, 4 skipped (they need the internet and run in the next line's job); Linux passed |
| Download sources, live (Audius, Internet Archive) | Passed |
| App tests, iOS Simulator | 90 / 90 |
| Background download in a signed app, iOS Simulator | Passed |
| UI tests, part "rest" (52227681498) | 15 / 15; `testMiniPlayerLeavesEveryTabReachable` only on the second try |
| UI tests, part "screens" (52243867692) | 11 / 11; `testFullScreenPlayer` and `testSongInformation` only on the second try |
| UI tests, part "lists" (52254999096, 52268647330) | 3 / 3; the one at the largest text size after a correction of the test (it took the share button in the navigation bar for the last row) |
| Small (iPhone SE) and large (iPhone 17 Pro Max) Simulator (52254979240) | Passed on the first try |
| Release build and IPA | `Seemless-iOS-1.2.2-unsigned.ipa`, 7,902,001 bytes, SHA-256 `7033a0d6b9431db0ca9e57159e11adcf85122f8cd8388394184f41b08efaf0d9` |
| **Physical iPhone** | **Not done** |

The second round of a UI test runs in a restarted Simulator with Reduce Transparency on. Earlier runs had failed with an app that
did not answer while a menu was open. Measured inside the app (without the loop menu), it was not redrawing endlessly, but its main
thread paused for up to 20 seconds on GitHub's Intel Macs. Since the tests start the app without the debugger the menus have
opened every time; that this was the cause is likely, not proven. Watch the More menu on a real iPhone.

## 9o. Apple Music catalogue and AAC downloads (28 December 2026)

New has Apple Music's charts and a catalogue search; every song, album and artist there has Download. Discographies by
kind of release, choice of releases and tracks, a review before anything starts. Downloads become AAC in M4A with all
tags and the cover inside. Credits (ISRC, writers, producers, label, first release) from MusicBrainz. Details:
DOWNLOADS.md. A song's menu lost Favourite, Play Next, Add to Queue and adding its album or artist to a playlist; the
AutoMix Skip button is gone.

On the user's instruction no UI tests were run for this stage: `[no ui tests]` in a commit message leaves them out.
The changed screens were only read through and compiled.

Run 52327295140 on 8ec1c8e: core tests on Linux and macOS, all 93 app tests and the IPA passed; the background download
test passed again in a signed app. Live: charts, search and discographies answered; Broke For Free 4 of 69 songs,
Chris Zabriskie 46 of 209, mainstream artists 0; two files arrived whole (both MP3, before conversion). Credits depend
on the edition MusicBrainz lists: Broke For Free 13 of 14, Pink Floyd 11 of 11 in one run and 4 in the next, House of
Balloons 0 of 9. Not verified: anything on a physical iPhone, and a real source's file converted on one.

## 9p. Releases, two artist pages, suggestions, Search (28 December 2026)

See `DISCOVERY.md`. Run 52417299452 (commit 633713c): core 376 tests on Linux and on a Mac (6 of them ask live services and run only in the live check), app 104 of 104 in the
Simulator, the signed background download, the live check of the download sources, and the IPA: all passed.
The UI tests compile but were not run, as the owner asked. Nothing was tried on an iPhone.

## 10. Build status

- The final CI run (commit `d7bdb8f`) ran all tests above, built a Release binary for iPhone
  (arm64, minimum iOS 16.0, iOS SDK 26.5) and packaged **`Seemless-iOS-1.2.1-unsigned.ipa`** —
  3,846,633 bytes, SHA-256 `95161c7d6e92d48526f71e8068bdf4fa2ace212005f29b91c0522be7864786ba`. Verified after downloading: the checksum matches; bundle id
  `io.github.megaideath.seemless`, version 1.2.1 (1), minimum iOS 16.0, `UIBackgroundModes = audio`,
  `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` on, arm64 executable, not code-signed
  (SideStore signs it at install).
- The IPA, `SHA256SUMS.txt`, logs and UI-test screenshots are in the CI results (`refs/ci-results/ios`) and in the
  workflow artifact. **The GitHub release `ios-v1.2.1` has not been created**: this session is not
  allowed to create releases. Its notes are ready in `RELEASE_NOTES.md`.

## 11. Producing the IPA yourself

On a Mac with Xcode 16 or later:

```sh
brew install xcodegen
cd ios && xcodegen generate
cd Packages/SeemlessCore && swift test && cd ../..
xcodebuild test -project Seemless.xcodeproj -scheme Seemless -destination 'platform=iOS Simulator,name=iPhone 16'
xcodebuild -project Seemless.xcodeproj -scheme Seemless -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
mkdir -p build/ipa/Payload && cp -R build/dd/Build/Products/Release-iphoneos/Seemless.app build/ipa/Payload/
(cd build/ipa && zip -qry ../Seemless-iOS-1.2.1-unsigned.ipa Payload)
```

Then install it with SideStore (BUILD.md). No Apple credentials, certificates or profiles are stored in
the repository; `DEVELOPMENT_TEAM` is empty and must be set locally only if you sign in Xcode.

## 12. Overhaul: device checks still needed and known issues

Nothing from the overhaul has been tried on a physical iPhone. Simulator tests do not show heat,
battery, memory over hours, real audio timing or SideStore signing. To check on the iPhone 12 Pro Max:

1. An hour or more of playback with Enable Loop Features off, then on: no slowdown at song changes,
   temperature, memory (Account › Diagnostics shows it), no crash. Then with AutoMix on.
2. Rapid skipping and automatic transitions: the mini-player and Now Playing artwork always match.
3. Widgets on the Home and Lock Screen after installing with SideStore: never a blank frame; the
   playing song appears after a song change (as often as iOS refreshes). WIDGETS.md has the App Group
   steps.
4. Metadata Fetcher with your own Apify token: a song, an album and an artist; saving after review.
5. Beat Pulse: the artwork visibly kicks on the beat for songs with a clear beat; settles when paused.
   Aurora Flow: smooth, no flashing, stops in Low Power Mode; note any warmth.
6. Playlist sharing between the two iPhones by AirDrop, once information only and once with audio.
7. New with Online Discovery on; Follow from an artist page.
8. Apple Music links: copy a song's link; an artist's Links page as CSV, sent to a computer by AirDrop.
   A playlist page in light and dark; Share All Music of an artist.

9. Sync: the same iCloud Drive folder on both iPhones; a playlist changed on each while offline; a song only one has; a
   deleted playlist; what the page says in airplane mode.
10. Sharing by AirDrop: an album with music, a recap as a picture; Export My Seemless Profile with a password, imported on
   the other iPhone.

11. Now Playing › More while a song plays, also in the first seconds of a new song: the menu opens at once.

Known issues and limits:
- Recognition (ShazamKit) needs Apple's ShazamKit App Service, which SideStore installs normally lack;
  the app says so and keeps metadata search available.
- Widgets refresh when iOS allows, not continuously.
- Album descriptions and artist photos exist only where MusicBrainz links the album or artist to a
  Wikipedia article (and, for photos, a free picture on Wikimedia Commons).
- Sync runs only while the app is open; iCloud Drive decides when files travel.
- The version number still reads 1.2.2 until the release is approved.
