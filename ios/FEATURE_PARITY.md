# Feature parity: Seemless for Android (reference) → Seemless for iOS

The Android app on `dev/1.2.0` (the code released as 1.2.1) is the reference. Every feature below was
looked up in the Android source (`app/`, `core/`, `loopengine/`) and compared with the iOS app on
`ios/main`.

**What the test column means.** "Core" is an automated test of the shared Swift package
(`ios/Packages/SeemlessCore`). It runs in CI on Linux (Swift 5.10) and on macOS. "Parity" means the
Swift result is compared with **values produced by the Kotlin reference code** on the same input.
"App (Simulator)" is an XCTest that runs on the iOS Simulator in CI. "UI" means there is no automated
UI test: the screen builds and its logic is tested, but nobody has tapped through it. **Nothing was
tested on a physical iPhone.**

The allowed statuses are: Complete · Partially implemented · Not implemented · Blocked by iOS
restriction · Requires external entitlement or service.

## Smart Loop and playback

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Loop detection (1.0 detector, algorithm v4; loops ≥ 8 s, score ≥ 55 %, top 3) | `loopengine/LoopAnalyzer.kt` | Line-by-line Swift port (`LoopAnalyzer.swift`) | — | Complete | Core parity: same loops and scores as Kotlin on 4 fixtures (`LoopDetectionParityTests`) |
| Thorough search, candidate ranking and explanations | `LoopAnalyzer.kt` | Ported | — | Complete | Core |
| Seamless loop playback (two decoders, adaptive crossfade) | `LoopRenderer.kt`, `SeemlessAudioEngine.kt` | `LoopRenderer.swift` in a producer → lock-free ring → `AVAudioSourceNode` engine | — | Complete | Core (200 repetitions, no drift); App (Simulator): 3 min through the real engine, 0 dropouts |
| Loop editor (waveform, A/B, 1 ms nudge, zero-crossing snap, preview, save/replace/reset) | `ui/loop/LoopEditor.kt` | `LoopEditorView` | — | Complete | Core (seam measure, zero crossing, waveform); UI |
| Saved loops (several per song, names) | `LoopRepository.kt` | `LibraryStore` | — | Complete | Core, App (Simulator) |
| Loop on/off, intro once, crossfade override | Settings + `LoopCoordinator.kt` | Same settings | — | Complete | Core |
| Unloopable songs (always play to the end; never repeat-one) | `RepeatPolicy.kt` | `RepeatPolicy.swift`, "Mark as Unloopable" | — | Complete | Core (`ShuffleRepeatTests`) |
| Library-wide loop scan | `ScanManager.kt`, `LoopScanWorker.kt` (WorkManager, runs in background) | "Find Loops in All Songs" while the app runs | iOS background processing (BGProcessingTask) | Partially implemented | UI |
| Gapless playback (next song at the exact last sample) | `SeemlessAudioEngine.setNext` | `PlaybackChain` + `PlaybackEngine.setNext` | — | Complete | Core (`PlaybackChainTests`, sample-exact); App (Simulator) through the engine |
| AutoMix (beat-matched mix, crossfade, none; reasons; same-album gapless; skip / preview the mix) | `AutoMix.kt`, `AutoMixRender.kt`, `Wsola.kt` | Full port: analysis, planner, WSOLA, transition renderer, engine integration | — | Complete | Core parity (analysis of 4 fixtures, 4 plans, transition checksum); App (Simulator) through the engine |
| Volume normalisation (BS.1770-4, track/album gain, target, true-peak cap, manual gain) | `Loudness.kt`, `LoudnessRepository.kt` | `LoudnessMeter`, `LoudnessNormalization`, ReplayGain tags used when present, 0.75 s gain glide | — | Complete | Core parity (LUFS / true peak / gain of 4 fixtures within 1e-6) |
| Equalizer (10 bands ±12 dB, 12 presets, custom presets, preamp, clipping protection) | `Equalizer.kt`, `EqualizerScreen.kt` | `GraphicEqualizer` in the playback chain, `EqualizerView` with response curve | Per-output EQ profiles (Android option) | Partially implemented | Core parity (response and output of all presets); App (Simulator): runs through the engine, no clipping |
| Visualizer (bars, spectrum, waveform, circular, ambient) | `Spectrum.kt`, Now Playing | `SpectrumAnalyzer` fed from the render callback | — | Complete | Core parity (1 kHz levels); App (Simulator): levels from real audio |
| Queue: play next, add to queue, reorder, remove, jump | `SeemlessPlayer.kt` | `PlayerController`, `QueueView` | — | Complete | UI |
| Shuffle (smart: skips, recency, diversity; standard) | `ShuffleEngine.kt` | `ShuffleEngine.swift`, settings | — | Complete | Core (`ShuffleRepeatTests`) |
| Repeat off / all / one | `SeemlessPlayer.kt`, `RepeatPolicy.kt` | Same rules | — | Complete | Core |
| Restore the queue at launch | `restoreQueue` setting | Restored paused at launch | — | Complete | UI |
| Background playback, lock screen, Control Center, headphones, interruptions | `PlaybackService.kt` (MediaSession) | `AudioSessionController` (AVAudioSession, MPNowPlayingInfoCenter, remote commands) | Device check | Complete | Not testable on the Simulator in CI; not checked on a device |

## Library and metadata

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Getting music in | MediaStore scan of the phone's music folders | Files picker / "Open in" import; files are copied into the app | — | Blocked by iOS restriction | App (Simulator): import of FLAC, MP3, AAC, ALAC, Ogg; bad file rejected |
| Apple Music library songs | n/a | Not playable | DRM | Blocked by iOS restriction | — |
| Library home (Library title, "…" Edit, Playlists/Artists/Albums/Songs rows, Recently Added) | `HomeScreen.kt` | `LibraryView` + `HomeEditor` | — | Complete | UI |
| Songs, albums, artists, genres, favourites | `LibraryScreens.kt` | `SongsView`, `AlbumsView`, `ArtistsView`, `GenresView` | — | Complete | UI |
| Search with filters | `SearchScreen.kt` | `SearchView` (scope, favourites, has-loop, format; accent-insensitive) | — | Complete | UI; folding tested in Core (`TextKey`) |
| Favourites, ratings, dislikes | Room entities | Track fields (schema 2), song menu, heart on Now Playing | — | Complete | App (Simulator) |
| Playlists (create, rename, delete, add, reorder, remove) | `PlaylistScreens.kt` | `PlaylistsView`, `PlaylistDetailView`, `SongPicker` | — | Complete | App (Simulator): persistence and reorder |
| Smart playlists (rules, any/all, sort, limit; 14 built-in) | `SmartPlaylists.kt`, `SmartPlaylistScreens.kt` | Port + editor; JSON uses the Android names | — | Complete | Core (rules, built-ins, Kotlin-compatible JSON); App (Simulator) |
| Duplicates (identical files and same song; best copy marked; nothing deleted automatically) | `Duplicates.kt`, `DuplicatesScreen.kt` | Port + `DuplicatesView` | — | Complete | Core |
| Tag editor | `TagWriter.kt`, `MetadataEditor.kt` (FLAC, MP3) | `TagWriter.swift` (byte-identical output to Kotlin) for FLAC/MP3, written via a full copy; other formats edited in the library; revert to original | Writing M4A/Ogg tags (Android cannot either) | Complete | Core parity (MD5 of the written files equals Kotlin's); App (Simulator): write, read back, revert, library-only edit |
| Song identification (MusicBrainz match suggestions) | `Recognition.kt` + UI | — | Port the matcher and the consent screen | Not implemented | — |
| Song info screen | `TrackInfoScreen.kt` | `TrackInfoView` (file, listening, loudness, tempo/key, loop) | — | Complete | UI |
| Embedded artwork | `ArtworkRepository.kt` | Read at import | — | Complete | App (Simulator) |
| Online artwork (MusicBrainz / Cover Art Archive, opt-in) | `ArtworkRepository.kt` | `OnlineArtwork` (same services, 1 request/s, opt-in) | Clearing the online cache | Partially implemented | Not tested automatically (network) |
| Loop export / import (Android-compatible ZIP, fingerprint, metadata match, conflicts) | `LoopArchive.kt`, `LoopPortability.kt` | Port + ZIP/DEFLATE reader, SHA-256 fingerprint, import planner and review screen | Audio signature check for metadata matches (signatures are read but not compared) | Partially implemented | Core: reads a real Kotlin-written export; same fingerprint as Kotlin; round trip; App (Simulator): export → import |
| Codecs: FLAC, WAV, AIFF, ALAC, MP3, AAC | MediaCodec | Core Audio | — | Complete | App (Simulator): bit-exact (lossless), sample-exact seeking |
| Codec: Ogg Vorbis | MediaCodec | stb_vorbis 1.25 (vendored, MIT/public domain) | — | Complete | Core, App (Simulator) |
| Codecs: Opus, APE, WMA, DSD | desktop only (FFmpeg) | Rejected at import with a message | Bundling FFmpeg (licence review) | Not implemented | App (Simulator): rejection |

## Listening, recap, achievements

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Listen tracking (pauses excluded, each loop pass is a listen, 20 s skip rule, crash recovery, never counted twice) | `ListenTracker.kt` | `ListenTracker.swift`, `ListeningService`, `HistoryStore` (de-duplicated by id) | — | Complete | Core (`ListenTrackerTests`); App (Simulator): loop pass, duplicate callbacks |
| Play and skip counts | `ListeningRepository.kt` | Updated from listens | — | Complete | App (Simulator) |
| Day / week / month / year recaps with comparison, tops, hours, calendar, milestones | `Recaps.kt`, `RecapScreens.kt` | Port + `RecapView` | Shareable recap card image (`RecapCard.kt`) | Partially implemented | Core parity (2,746-listen history: days, 6 recaps, calendar match Kotlin) |
| Statistics dashboard (any range) | `StatsDashboard.kt` | `StatisticsView` | — | Complete | Core parity (range builder) |
| Year comparison | `YearComparison` | `YearCompareView` | — | Complete | UI |
| Listening calendar | `ListeningCalendar.kt` | Port + `CalendarGrid` | — | Complete | Core parity |
| Achievements (54: same ids, titles, conditions, unlock dates never move) | `Achievements.kt`, `MedalArt.kt` | Port + medal art + `AchievementsView` | — | Complete | Core parity (progress and unlock dates of all 54) |
| Achievement notices | `RecapRepository.unlocks` | Toast in the app | — | Complete | UI |
| Time-of-day / weekday listening patterns ("Your Morning Music", cold start until 20 listens) | `ListeningPatternAnalyzer` | Port + a Library home section for the current part of the day | Weekday sections on Home | Partially implemented | Core (`ListeningPatternTests`) |

## Lyrics

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Embedded lyrics (plain and synced; SYLT) | `Lyrics.kt`, `LyricsRepository.kt` | LRC parser, SYLT decoder, priority | Reading SYLT frames from MP3 at import (decoder ported, reader not wired) | Partially implemented | Core (LRC, SYLT, RTL, priority) |
| Synced lyrics that follow playback (also through loops) | Now Playing panel | `LyricsView` highlights by the song's own position | — | Complete | Core (`indexAt`); UI |
| Imported .lrc / .txt | `LyricsRepository.kt` (sidecar files) | Imported with the Files picker and kept with the song | — | Complete | UI |
| Online lyrics | not in Android | LRCLIB, only after the user allows it | — | Complete | Not tested automatically (network) |

## Integrations and appearance

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Last.fm scrobbling (now playing, batched scrobbles, retry) | `Scrobbling.kt`, `ScrobbleRepository.kt` | Port; the user's own API key/secret and session in the Keychain | — | Requires external entitlement or service | Core (signatures, error mapping, encoding, queue); no live Last.fm test |
| ListenBrainz | `Scrobbling.kt` | Port; token in the Keychain | — | Requires external entitlement or service | Core; no live ListenBrainz test |
| Themes (Classic light/dark/system, OLED, Midnight, Deep Violet, Aurora, Warm Paper, Graphite, Ocean, Dark Emerald, Rose Dusk, Custom) | `Theme.kt` | `ThemeState` with the same palettes and theme accents | — | Complete | UI |
| Accent colour, accent from artwork | `ArtworkAccent.kt` | `ColorPicker`, `ArtworkAccent` | — | Complete | UI |
| Launch page setting | `LaunchPage` | — | Tab selection at launch | Not implemented | — |
| CarPlay | Android Auto | — | Apple CarPlay audio entitlement | Requires external entitlement or service | — |
| Home-screen widgets | none | — | — | Not implemented | — |

## Data safety

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Upgrade without data loss | Room migrations | Library schema 1 → 2 adds fields with defaults; the old file is kept as `library-v1-backup.json` | — | Complete | Core (`MigrationTests`: a real 1.2.1 library upgrades without loss) |
| Unreadable data kept aside | — | Unreadable library/history files are copied aside, never overwritten | — | Complete | Core |
| Atomic writes | Room | JSON written atomically | — | Complete | Core |
