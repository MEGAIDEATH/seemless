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
| Saved loops (several per song, names) | `LoopRepository.kt` | `LibraryStore`; Loops tab › Saved Loops (sortable; repetitions shown) | — | Complete | Core, App (Simulator) |
| Loop Insights | — | Loops tab: repetitions and time actually heard in repetitions, songs and days with loops, averages, most and recently looped, manual vs detected, daily/weekly/monthly chart, saved-loop lengths. Which loop played is recorded from 1.2.1+ on; older repetitions are counted but not split | — | Complete | Core `LoopStatisticsTests` |
| Loop on/off, intro once, crossfade override | Settings + `LoopCoordinator.kt` | Same settings | — | Complete | Core |
| Unloopable songs (always play to the end; never repeat-one) | `RepeatPolicy.kt` | `RepeatPolicy.swift`, "Mark as Unloopable" | — | Complete | Core (`ShuffleRepeatTests`) |
| Library-wide loop scan | `ScanManager.kt`, `LoopScanWorker.kt` (WorkManager, runs in background) | "Find Loops in All Songs" while the app runs | iOS background processing (BGProcessingTask) | Partially implemented | UI |
| Gapless playback (next song at the exact last sample) | `SeemlessAudioEngine.setNext` | `PlaybackChain` + `PlaybackEngine.setNext` | — | Complete | Core (`PlaybackChainTests`, sample-exact); App (Simulator) through the engine |
| AutoMix (beat-matched mix, crossfade, none; reasons; same-album gapless; preview the mix; its Skip button was removed on the user's request, 28 Dec 2026) | `AutoMix.kt`, `AutoMixRender.kt`, `Wsola.kt` | Full port: analysis, planner, WSOLA, transition renderer, engine integration. iOS goes further (AutoMix version 2, see AUTOMIX.md): phrase starts, vocal overlap avoided, drifting beats rejected, tempo gaps shared and returned gradually | — | Complete (version 2 not yet heard on an iPhone) | Core parity (analysis of 4 fixtures, 4 plans, transition checksum); App (Simulator) through the engine |
| Volume normalisation (BS.1770-4, track/album gain, target, true-peak cap, manual gain) | `Loudness.kt`, `LoudnessRepository.kt` | `LoudnessMeter`, `LoudnessNormalization`, ReplayGain tags used when present, 0.75 s gain glide | — | Complete | Core parity (LUFS / true peak / gain of 4 fixtures within 1e-6) |
| Equalizer (10 bands ±12 dB, 12 presets, custom presets, preamp, clipping protection) | `Equalizer.kt`, `EqualizerScreen.kt` | `GraphicEqualizer` in the playback chain, `EqualizerView` with response curve | Per-output EQ profiles (Android option) | Partially implemented | Core parity (response and output of all presets); App (Simulator): runs through the engine, no clipping |
| Visualizer (bars, spectrum, waveform, circular, ambient) | `Spectrum.kt`, Now Playing | `SpectrumAnalyzer` fed from the render callback | — | Complete | Core parity (1 kHz levels); App (Simulator): levels from real audio |
| Queue: play next, add to queue (swipe, albums, playlists; no longer in a song's menu, 28 Dec 2026), reorder, remove, jump | `SeemlessPlayer.kt` | `PlayerController`, `QueueView` | — | Complete | UI |
| Shuffle (smart: skips, recency, diversity; standard) | `ShuffleEngine.kt` | `ShuffleEngine.swift`, settings | — | Complete | Core (`ShuffleRepeatTests`) |
| Repeat off / all / one | `SeemlessPlayer.kt`, `RepeatPolicy.kt` | Same rules | — | Complete | Core |
| Restore the queue at launch | `restoreQueue` setting | Restored paused at launch | — | Complete | UI |
| Background playback, lock screen, Control Center, headphones, interruptions | `PlaybackService.kt` (MediaSession) | `AudioSessionController` (AVAudioSession, MPNowPlayingInfoCenter, remote commands) | Device check | Complete | Not testable on the Simulator in CI; not checked on a device |

## Library and metadata

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Getting music in | MediaStore scan of the phone's music folders | Files picker / "Open in" import (copied in), and **music folders**: folders chosen in Files, kept by security-scoped bookmark, scanned recursively in the background (progress, stop, duplicates skipped), played in place or copied | Scanning the whole device is not possible on iOS | Complete (within iOS limits) | App (Simulator): import; folder scanning not tested automatically (needs the folder picker) |
| Seemless in the Files app | — | `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`; Backups, Exports, Playlists, SavedLoops, Artwork, Lyrics, Metadata folders; exports for each | — | Complete | Manual on a device |
| Full backup and restore | — | Versioned ZIP (ZIP64, streamed) with manifest and SHA-256 per file; optional audio with size estimate; restore checks everything first, merge (default) or replace with confirmation, staged and rolled back on failure; no sign-ins | — | Complete | Core `BackupTests` (300-song export → restore → compare, merge, replace, damaged/foreign/newer files, no credentials, ZIP64) |
| Apple Music library songs | n/a | Not playable | DRM | Blocked by iOS restriction | — |
| Library home (Library title, "…" Edit, Playlists/Artists/Albums/Songs rows, Recently Played, Recently Added) | `HomeScreen.kt` | `LibraryView` (ScrollView, one control per tile) + `HomeEditor` | — | Complete | UI tests: each album opens itself |
| Songs, albums, artists, genres, favourites | `LibraryScreens.kt` | `SongsView`, `AlbumsView` (even grid), `AlbumDetailView`, `ArtistsView`, `ArtistDetailView`, `GenresView`; stable album/artist ids (`LibraryIndex`) | — | Complete | Core `LibraryIndexTests`; UI tests (album identity, grid spacing) |
| Sorting | per-screen sort | One `SortMenu` for songs, albums, artists, playlists and saved loops; both directions; saved per section; missing values last; stable; background sorting for large lists | — | Complete | Core (`LibraryIndexTests`: missing data, stability, persistence) |
| Favourite albums / artists filters | — | Albums: All / Favourite Albums; Artists: All / Favourite Artists (at least one favourite song); none in Songs | — | Complete | Core (favourite counts) |
| Search with filters | `SearchScreen.kt` | `SearchView`: 8 random albums on opening; debounced, cancellable search over the index off the main thread; grouped results; scope, favourites, has-loop, format | — | Complete | Core (ranking, cancellation, 5,000-song timing); UI tests (landing, search with keyboard) |
| Favourites, ratings, dislikes | Room entities | Track fields with favourite date (schema 3); heart on Now Playing, album rows, swipe and menus | — | Complete | App (Simulator) |
| Lock-screen favourite | — | `MPRemoteCommandCenter.likeCommand`, state kept in sync. iOS decides whether it is shown (on iPhone generally not since iOS 16; CarPlay and some accessories may) | — | Partially implemented (system controls visibility) | Not testable on the Simulator |
| Playlists (create, rename, delete, add, reorder, remove) | `PlaylistScreens.kt` | `PlaylistsView` (grid or list, remembered; playlists and smart playlists apart), `PlaylistDetailView` (track-number rows), `AddToPlaylistSheet` (songs, albums, artists; no duplicates) | iOS adds the grid, the Add to Playlist screen and album/artist adding | Complete (overhaul stage 6 not yet built on macOS) | Core (adding order, no duplicates, settings); App (Simulator): persistence, reorder, adding |
| Smart playlists (rules, any/all, sort, limit; 14 built-in) | `SmartPlaylists.kt`, `SmartPlaylistScreens.kt` | Port + editor; JSON uses the Android names | — | Complete | Core (rules, built-ins, Kotlin-compatible JSON); App (Simulator) |
| Duplicates (identical files and same song; best copy marked; nothing deleted automatically) | `Duplicates.kt`, `DuplicatesScreen.kt` | Port + `DuplicatesView` | — | Complete | Core |
| Song and album information editor | `TagWriter.kt`, `MetadataEditor.kt` (FLAC, MP3) | Title, artist, album, album artist, genre, year, track, disc, composer, lyrics, artwork (Photos or Files); from song menus, Now Playing, album page and album menu. FLAC/MP3 rewritten through a copy that must carry byte-identical audio; otherwise kept in the library and labelled as library-only; revert | Writing M4A/Ogg tags (Android cannot either); lyrics are kept in the library | Complete | Core parity (MD5 equals Kotlin's) and `testAudioVerificationDetectsChanges`; App (Simulator): write, read back, revert, library-only edit |
| Song identification (MusicBrainz match suggestions) | `Recognition.kt` + UI | — | Port the matcher and the consent screen | Not implemented | — |
| Metadata Fetcher (Apify Actor, the user's own token) | — | Song, album and artist lookup, review of differences, saving with sources | — | Implemented, not verified on a device | Core: recorded Actor results; App (Simulator): saving, permission |
| Download Manager (authorized sources: Audius, Internet Archive) | — | `DownloadQueueManager`, `DownloadSheet`, `DownloadsView`; DOWNLOADS.md | — | Implemented, not verified on a device | Core `DownloadTests`; live `LiveSourceTests`; App `DownloadAppTests` and UI tests (Simulator) |
| Artist information downloads (new artists, one, whole library) | — | Settings › Artist Information | — | Implemented, not verified on a device | App (Simulator): prepared answers |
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
| Milestones (54: same ids, titles, conditions, unlock dates never move) | `Achievements.kt`, `MedalArt.kt` | Port + medal art + `AchievementsView` | — | Complete | Core parity (progress and unlock dates of all 54) |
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
| Accent colour, accent from artwork | `ArtworkAccent.kt` | Theme & Accent screen: Seemless, custom (swatches + picker), playing song's artwork, viewed album's artwork; contrast-adjusted; changes apply in place without resetting navigation or playback | — | Complete | UI tests (theme/accent keep tabs and navigation; persist across launches) |
| Launch page setting | `LaunchPage` | — | Tab selection at launch | Not implemented | — |
| CarPlay | Android Auto | — | Apple CarPlay audio entitlement | Requires external entitlement or service | — |
| Home-screen widgets | none | WidgetKit extension (1.2.2), see below | — | Partially implemented | see 1.2.2 table |

## Data safety

| Feature | Android implementation | Current iOS implementation | Required changes | Status | Tests |
|---|---|---|---|---|---|
| Upgrade without data loss | Room migrations | Library schema 1 → 2 adds fields with defaults; the old file is kept as `library-v1-backup.json` | — | Complete | Core (`MigrationTests`: a real 1.2.1 library upgrades without loss) |
| Unreadable data kept aside | — | Unreadable library/history files are copied aside, never overwritten | — | Complete | Core |
| Atomic writes | Room | JSON written atomically | — | Complete | Core |
| Schema 3 | — | Composer, favourite dates, folder locations, edited artwork, library-only fields, loop pass counts, accent mode, sort orders, music folders; older data decodes with defaults | — | Complete | Core (`testSchema3DecodesOlderData`) |

## iOS 1.2.2 — the personalised music experience

These features go beyond the Android reference (Android has none of them unless noted). "Device" means a
check on a physical iPhone; **none has been done** for 1.2.2.

| Feature | iOS implementation | Status | Tests |
|---|---|---|---|
| Mini-player never covers the last row (Songs, Albums, Playlists, Recap, every scrolling screen) | Tab view controllers get `additionalSafeAreaInsets` equal to the mini-player's height; one layout on every iOS version; hidden while the keyboard is up | Complete on the Simulator; device check outstanding | UI: playing, paused at Accessibility XXXL, without a mini-player; small (SE-class) and large (Pro Max-class) simulators |
| Artwork follows every track change | `ArtworkLoader` with request generations (stale loads dropped), placeholder while loading, accessibility label names the song | Complete on the Simulator; device check outstanding | App: slow previous load, same album, rapid skipping, no artwork, edited artwork; UI: automatic track changes and rapid skipping |
| Playlist favourites | Hearts on cards, rows, detail, context menus and pickers (favourites first); All / Favourite Playlists filter; persisted, migrated, in backups (merge keeps a favourite from either side) | Complete | Core (`testPlaylistFavoritesPersistAndRestore`); UI (seeded favourite) |
| Identify Song (ShazamKit) | Explained permission, 15 s listening, pauses own playback, result screen, history, links to the library song, no duplicates | **Requires external entitlement or service** (ShazamKit App Service; not available to SideStore-signed builds) | App with a simulated matcher; **real ShazamKit not verified** |
| Online information (MusicBrainz, iTunes Search, Wikidata/Wikipedia) | Opt-in; User-Agent, 1 req/s, cache, 503/429 retry; reconciliation with conflicts and provenance; manual edits never overwritten silently | Complete (network calls not run live) | Core with recorded responses |
| New (music not in the library) | — | Opt-in Online Discovery via Apple iTunes Search/Lookup (artist names only); new vs. earlier releases, songs with reasons, Open in Apple Music, Follow stored in the library | Implemented, not verified on a device | Core (`NewMusicTests`); UI: tab reachable |
| Artist page (photo, Play, Follow, Top Songs, Albums) | Artist list with About | Picture, styled name, actions, sections; photo only from the artist's Wikipedia article on Commons | Implemented, not verified on a device | UI (Simulator): album to artist, follow |
| Album page (artwork, facts, description, numbered songs) | Album list | Quality line, Play/Shuffle/Add, description from Wikipedia via MusicBrainz, details below songs | Implemented, not verified on a device | Core (`AlbumFactsTests`, `AlbumInfoTests`); UI (Simulator) |
| Genre tiles (Search, Library) | Genre list | Library genres pictured by their own songs' artwork, stable per launch | Implemented, not verified on a device | Core (`GenreTilesTests`); UI (Simulator) |
| Playlist sharing between iPhones (`.seemlessplaylist`) | — | Information only or with audio; size, warning, cancel, share sheet; import with matching, missing songs, adding included audio as new files | Implemented, not verified on a device | Core (`PlaylistPackageTests`); UI (Simulator): share sheet |
| Song lists from and for other apps (CSV, M3U, XSPF, JSON) | Import matches the library and looks for downloads of the rest; export from the playlist menu | Implemented, not verified on a device | Core (`SongListTests`), App (`DiscoveryAppTests`, `DownloadAppTests`) |
| Download history | Last 1,000 downloads by day; play, or fetch a removed song again | Implemented, not verified on a device | Core (`SongListTests`), App (`DownloadAppTests`) |
| Artist profiles | Biography, type, area, years, genres, members, links, discography, similar artists in the library; offline cache; download/refresh/clear; optional automatic downloads | Complete (network calls not run live) | Core (`testArtistProfileFromMusicBrainzAndWikipedia`, recorded responses) |
| For You (local recommendations) | Daily, On Repeat, Rediscover, Discoveries, genre families, artist & similar; names from contents, stable until contents change; play, shuffle, refresh, save as playlist, rename, remove, exclude songs/artists | Complete | Core (`MixEngineTests`: listening/favourites/skips shape mixes, names from contents, reproducible with stable names, exclusions and custom names, no invented mixes without history) |
| Loop availability | "Enable Loop Features", "Never Loop This Song", six statuses, Loop Availability list with filter/sort/badges; saved loops never deleted | Complete | Core (`LoopAvailabilityTests`) |
| Primary artist for collaborations | Explicit "Listed Under", multi-value tags, known first credit; featuring stripped; compilations under Various Artists; no blind splitting | Complete | Core (`PrimaryArtistTests`) |
| Cosmic theme | Deep sky with a seeded drifting starfield (toggle); still with Reduce Motion, Low Power Mode, in the background | Complete on the Simulator | Core (`VisualsTests`: starfield, motion policy); battery cost not measured |
| Artwork animation | Off, Subtle, Cinematic, Beat Pulse (kicks on detected beats, `BeatPulse`); animated GIF/WebP artwork | Complete (beat sync not verified on a device) | App (`AnimatedArtworkTests`: real GIF and animated WebP decoded); Core (policy) |
| Now Playing backgrounds | Static, Artwork Gradient, Animated Gradient, Nebula, Audio Reactive, Cosmic, Aurora Flow (20 fps, 10 when warm); palettes cached per artwork revision; paused off screen | Complete | Core (palette extraction, policy); App (palette cache) |
| Simpler Now Playing | Artwork, title, artist, favourite, progress with More / Queue / Lyrics beside it, then shuffle / previous / play / next / repeat | Complete | UI tests open Now Playing; no layout snapshot test |
| Widgets | Now Playing (3 sizes + 3 Lock Screen), Recently Played, Favourite Playlists, Favourite Songs, Smart Mix, Loop, Loop Statistics, Discovery, Listening Statistics, Identify Song | Partially implemented: built and embedded; **not verified on a device**; App Group under SideStore unverified | App (`WidgetTests`: snapshot, statistics, reload decisions, file round trip) |
| Live Activity / Dynamic Island, Control Center controls, App Shortcuts | Optional Live Activity; Play/Pause and Identify controls (iOS 18); five Shortcuts | Partially implemented: **not verified on a device** | Builds in CI only |
| Download Manager | DOWNLOADS.md | Implemented, not verified on a device | Core, App, UI (own test server); live sources in CI |
| Following page, release and artist pages for music not in the library | `FollowingFeed`, `ReleaseView`, `ArtistDetailView` | Implemented, not verified on a device | Core; UI (Simulator) |
| Rotation, Replay | REPLAY.md | Implemented, not verified on a device | Core (`RotationTests`, `ReplayTests`); UI (Simulator) |
| Milestones | MILESTONES.md | Implemented, not verified on a device | Core (`MilestoneTests`); UI (Simulator) |
| Sharing of songs, albums, artists, playlists, Replays, recaps, statistics | SHARING.md | Implemented, not verified on a device | Core (`SharePackageTests`); App, UI (Simulator) |
| Profile export with password | DATA_BACKUP_FORMAT.md | Implemented, not verified on a device | Core (`BackupTests`); App (Simulator) |
| Sync through iCloud Drive | SYNC.md; CloudKit **requires external entitlement or service** | Implemented; iCloud Drive between iPhones **not verified** | Core (`SyncTests`, `SyncFolderTests`); App (Simulator, a local folder) |
| Data safety for 1.2.2 | Schema 4 with defaults for every new field; older libraries and backups restore; no credentials in backups | Complete | Core (migration and backup tests) |
