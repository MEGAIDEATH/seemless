# Seemless

## Start here

Read this first if you are new to the project, Claude sessions included. The rest of the page describes the shared engine and the Android and desktop apps.

**Two branches, nothing else.**

| Branch | What it holds |
|---|---|
| **`ios/main`** (this one) | **The current work**: the iPhone app in `ios/`, and the newest Android, Windows and Linux code (1.2.1, the same as tag `v1.2.1`) |
| `main` | Android 2.0.0, withdrawn by the owner. Kept, but never a starting point for new work. Do not merge `ios/main` into it unless the owner asks |

A working branch may exist while something is being built. Merge it into `ios/main`, then delete it. The source of every old version is its tag (`v1.0.0`, `v1.1.0`, `v1.2.0`, `v1.2.1`, `v2.0.0`).

**What to read, in order**

1. This section.
2. [ios/PROJECT_CONTEXT.md](ios/PROJECT_CONTEXT.md): the owner's decisions and hard rules, the code map, how to build and test, what is still open.
3. The document of the feature you are changing: they are listed in [ios/README.md](ios/README.md).

**Getting the app**

- iPhone: the unsigned IPA, installed with SideStore. The IPA of the last full build is in the CI results (below).
- Android, Windows, Linux: [Releases](https://github.com/MEGAIDEATH/seemless/releases), version 1.2.1.

**CI results are not branches.** GitHub Actions stores logs, test results and the IPA under `refs/ci-results/…`, so they never clutter the branch list:

```bash
git fetch origin refs/ci-results/ios && git show FETCH_HEAD:SUMMARY.txt          # last full run of ios/main
git show FETCH_HEAD:FAILURES.txt                                                 # what failed, if anything
git show FETCH_HEAD:Seemless-iOS-1.2.2-unsigned.ipa > Seemless.ipa               # the app
```

Others: `ios-preview` (working branches), `android`, `desktop`, `reference`.

**Next platform: Android, as an exact copy of the iPhone app.** The owner has said this will come once they have an Android phone; do not start before they ask. When they do: work from `ios/main`, take the design, screens and behaviour from `ios/`, and build on the Kotlin code already here (`app/`, `core/`, `loopengine/`), whose engine the iPhone app was ported from. [ios/FEATURE_PARITY.md](ios/FEATURE_PARITY.md) maps the features between the two.

## About Seemless

A local music player for Android, iOS, Windows and Linux built around an **intelligent seamless loop engine**: it finds sections of a song whose end flows naturally back into its beginning, remembers the loop you choose forever, and can analyse your whole library in advance.

- Package: `com.seemless.app` · Version 1.2.1 (versionCode 5) · minSdk 26 (Android 8.0) · targetSdk 35
- Desktop: Windows (MSI) and Linux (AppImage, Flatpak `io.github.megaideath.Seemless`), same engine and data format
- iOS: native SwiftUI + AVAudioEngine app in [`ios/`](ios/README.md) (branch `ios/main`), iOS 16+, unsigned IPA for SideStore (see *Start here*); the engine and logic are Swift ports checked against this Kotlin code. Not on the App Store.
- Kotlin · Jetpack Compose (Material 3, custom design) · Media3 session · Room · DataStore · WorkManager · Coroutines/Flow · Compose Multiplatform on desktop
- Everything runs on the device. No account, no cloud, no uploads. Network access happens only for the optional artwork lookup, song identification when you ask for it, and the scrobbling services you connect.

## Version history

- **1.0.0** (tag `v1.0.0`, commit `94e064c`): the loop engine described below.
- **2.0.0** (tag `v2.0.0` and branch `main`, withdrawn): replaced section loops with whole-song repetition. Not continued.
- **1.2.1** (tag `v1.2.1`; the Android and desktop code on this branch): the 1.0 loop detector back, no infinity progress indicator; otherwise 1.2.0.
- **1.2.0**: new Home screen, AutoMix, and the additions under *What is new in 1.2.0*. Every earlier release is kept; see `RELEASE_HISTORY.md` and `release-history.bat`.
- **1.1.0**: 1.0's loop engine and loop behaviour, unchanged, plus the additions listed under *What is new in 1.1.0*. Loops saved in 1.0 keep playing after the update (the loop tables are not changed); from 2.0, its section loops are kept and its whole-song data is dropped. versionCode 3 is higher than both published builds, so 1.1.0 installs over either.

## Repository layout

| Path | What |
|---|---|
| `app/`, `core/`, `loopengine/`, `desktop/` | Android app, shared Kotlin logic, loop engine, desktop app |
| `ios/` | iOS app and its Swift engine package — see [ios/README.md](ios/README.md), [ios/BUILD.md](ios/BUILD.md), [ios/FEATURE_PARITY.md](ios/FEATURE_PARITY.md) |
| `.github/workflows/` | Android, desktop and iOS (`ios.yml`) builds. `release.yml` publishes Android and desktop when a temporary branch `publish/vX.Y.Z` is pushed; delete that branch afterwards |

## Building (Android and desktop)

Requirements: JDK 17, Android SDK with platform 35 (Android Studio Ladybug or newer works).

```bash
./gradlew :app:assembleDebug              # APK: app/build/outputs/apk/debug/app-debug.apk
./gradlew :loopengine:test :core:test     # pure-Kotlin engine/logic tests (no Android needed)
./gradlew :app:testDebugUnitTest :app:lintDebug
./gradlew :loopengine:generateFixtures && scripts/encode-fixtures.sh app/src/androidTest/fixtures   # needs ffmpeg
./gradlew :app:connectedDebugAndroidTest  # emulator/device: decoding, loop pipeline, DB, scan worker, session, features, UI tour
./gradlew :desktop:run                    # desktop app (JDK 17)
./gradlew :desktop:packageMsi             # Windows installer (on Windows)
./gradlew :desktop:createDistributable    # Linux app image (AppImage/Flatpak are built from it in CI)
```

CI runs all of the above on every push to `main` and `dev/**`. `.github/workflows/android.yml` builds and tests Android (instrumented suite on an API 34 emulator) and publishes logs, reports, screenshots and the APK to `refs/ci-results/android`. `.github/workflows/desktop.yml` builds Linux (distributable, AppImage, Flatpak) and Windows (MSI), installs each package, runs the packaged app's `--self-test` (every feature, then again after a restart) and opens the real window for a screenshot, publishing everything to `refs/ci-results/desktop`.

Last.fm needs an API key and secret. They are never in the repository: add them as repository secrets `LASTFM_API_KEY` and `LASTFM_API_SECRET` (CI passes them into the build), or enter your own key in Settings › Scrobbling. ListenBrainz needs only your user token.

## Architecture

```
loopengine/   pure Kotlin, no Android — the loop engine
  Pcm.kt            PcmSource abstraction (seekable float PCM), helpers
  RawPcm.kt         WAV/RF64/AIFF/AIFF-C parser + exact-seek PCM reader (8/16/24/32-bit, float)
  Features.kt       FFT, anti-alias decimator, streaming feature extractor
  BeatTracker.kt    tempo (ACF + prior + octave correction) and DP beat tracking
  LoopAnalyzer.kt   candidate search, refinement, scoring, seam alignment, top-3 selection
  Crossfade.kt      correlation-adaptive constant-power crossfade, seam signatures
  LoopRenderer.kt   dual-decoder sample-accurate looping renderer
  Loudness.kt       ITU-R BS.1770-4 / EBU R128 integrated loudness and 4× true peak
  Alac.kt, Mp4.kt   Apple Lossless decoder and MP4 reader (finds the real codec inside .m4a)
core/         pure Kotlin, no Android — app logic shared by Android and desktop
  shuffle/          weighted (skip-aware) shuffle with diversity pass
  stats/            skip/listen session tracking, time-of-day pattern analysis
  lyrics/           LRC/SYLT parsing, RTL detection, source priority
  metadata/         ID3v2/ID3v1, FLAC, Ogg Vorbis/Opus, MP4, RIFF/AIFF tag reader
  identity/         quick content hash, move/modify detection, loop validity, selection priority
  scan/             scan planning, progress maths, battery/playback-aware throttle
  playback/         repeat policy (unloopable), loopable-only shuffle
  portable/         loop export/import format and import planner
  recap/            listen tracking, daily/weekly/monthly/yearly recaps, achievements
  scrobble/         Last.fm and ListenBrainz clients, offline queue rules
app/          Android
  playback/engine   MediaCodecPcmSource, PcmSources (decoder choice), SeemlessAudioEngine (AudioTrack)
  playback/         SeemlessPlayer (Media3 SimpleBasePlayer), PlaybackService (MediaLibraryService + Android Auto tree), PlaybackCore
  loop/             LoopRepository (persistence + priority + validation), LoopAnalysisRunner, LoopCoordinator
  scan/             ScanManager (persistent queue), LoopScanWorker (WorkManager)
  library/          LibraryScanner (MediaStore + SAF, incremental, move detection), MetadataExtractor
  lyrics/ artwork/ stats/ recap/ scrobble/ loudness/ portable/ data/db data/prefs ui/
desktop/      Windows and Linux (Compose Multiplatform)
  audio/            Decoders (WAV/AIFF and ALAC by Seemless, everything else by FFmpeg), DesktopEngine (Java Sound)
  data/             SQLite storage
  service/          Library, Loops, Player, History, Scrobbles, Portability
  ui/               sidebar layout: Home, Songs, Albums, Artists, Playlists, Queue, Now Playing, Recap, Achievements, Settings
```

The loop engine has no Android dependency, so it is developed and tested on the JVM independently of the UI; the app feeds it decoded PCM through the `PcmSource` interface.

## The loop engine

### Detection (Smart Loop: the 1.0 detector)
Smart Loop uses the loop detector of Seemless 1.0 (restored in 1.2.0): it finds the best-scoring internal sections that repeat seamlessly, best score first. A thorough search uses a finer coarse grid (0.1 s instead of 0.25 s).

1. **Streaming decode** → mono → 31-tap windowed-sinc decimation to ~22–24 kHz. Memory is proportional to the number of analysis hops (~23 ms each), never to the file size; files longer than 40 minutes are analysed up to 40 minutes.
2. **Features per hop**: RMS level, peak (for the waveform), zero-crossing rate, 32 log-spaced band energies (timbre), 12-bin chroma (harmony), spectral flux (onsets).
3. **Tempo and beats**: autocorrelation of the onset envelope with a log-normal tempo prior and octave correction, then dynamic-programming beat tracking (Ellis 2007).
4. **Exhaustive coarse search** over every (A, length) pair of a time-lag similarity matrix: the *context around A* (±3 s) is compared with the *context around B*, because what precedes B must flow into what follows A. Coarse frames are 1-second windows sampled every 0.25 s so rhythmic content stays comparable for any loop length.
5. **Refinement** at hop resolution, snapping A and B to tracked beats, and scoring: timbre, harmony, loudness match at the seam, beat/bar/phrase alignment, loop length, plus penalties for near-silence, fade-outs and level jumps.
6. **Sample-level seam alignment**: A is shifted by up to one hop to maximise the normalised cross-correlation of the waveforms around A and B (re-decoded from the file); the correlation also selects the crossfade curve and length.
7. **Top three** distinct candidates with a 0–100 % score and a plain-language explanation. Below 55 % Seemless says no suitable loop was found and offers manual selection.

A CI job compares Smart Loop with [PyMusicLooper](https://github.com/arkrow/PyMusicLooper) on nine real recordings, each with its own defaults ([a result from December 2026](docs/loop-comparison.md), measured with the 1.2.0 detector).

### Playback
`LoopRenderer` uses **two decoders**: the primary plays forward; ~2 s before B a second decoder is positioned sample-accurately just before A. Across the crossfade both are decoded in lock-step and mixed with a **correlation-adaptive constant-power curve** (equal-gain for phase-aligned material, equal-power for uncorrelated textures — no dip, no +3 dB bump), then the second decoder becomes the primary. No seek ever happens in the audible path. The intro plays once; disabling the loop lets the song continue to its real end; enabling it past B fades back into the loop. Both sides of a seam must agree on frame numbering to the sample, so every decoder path numbers its output exactly: WAV/AIFF are read directly; MP3 is fed frame by frame from Seemless's own frame index and counted (Android's MP3 seeking is approximate); Ogg Vorbis is fed packet by packet from an Ogg page index and numbered from the pages' granule positions (Android's Ogg extractor mislabels audio after a seek by up to 1024 samples depending on block sizes); for AAC and others a per-file post-seek correction is measured once by comparing a seek against linear decoding.

The engine (`SeemlessAudioEngine`) renders on one audio-priority thread into a single float `AudioTrack` at the file's own sample rate in power-saving mode; the thread blocks on the AudioTrack while playing and on its command queue while paused, so it uses no CPU when idle.

### AutoMix (between songs)
AutoMix is separate from Smart Loop and only acts between different songs. Each song is measured once (tempo by a straight beat grid fitted through the tracked beats, beat positions aligned to the attacks within a few ms, downbeats from bass onsets and chord changes, key by Krumhansl–Kessler profiles, per-bar energy and bass share for intro and outro). For each pair the planner picks the mix-out point on an 8-bar phrase in the outgoing song's outro and the mix-in at the next song's first downbeat; during 8 or 16 bars the outgoing song is time-stretched (WSOLA, pitch unchanged, at most 6 %) onto the incoming tempo, the levels follow equal-power curves, and the basslines are exchanged at the middle. Same-album songs in order stay gapless; no steady beat, tempos more than 6 % apart (after half/double), or a too-short song give a crossfade. The next song takes over the position, controls and Smart Loop at the middle of the mix.

### Memory and identity
Loops are stored in Room (`loop_selections`) with file URI, size, modification time, a quick content hash (SHA-256 of size + three 64 KiB samples, not the whole file), loudness-envelope signatures around A and B, algorithm version and type. Priority: **manual → chosen recommendation → best automatic → none**; analysis never overwrites a stored selection. If a file is moved/renamed the loop follows it (same size + hash). If the content changes, the saved loop is verified against the new audio and marked invalid (and the track "needs reanalysis") instead of applying old timestamps.

## Formats

Only formats that are decoded, looped and checked by the automated tests are listed as supported.

| Format | Android | Windows / Linux | How it is decoded | Tested |
|---|---|---|---|---|
| FLAC 16-bit, 24-bit/96 kHz | yes | yes | Android MediaCodec · FFmpeg | decode, seek, loop seam |
| WAV 16/24-bit, 32-bit float | yes | yes | Seemless's own reader | decode, seek, loop seam |
| AIFF | yes | yes | Seemless's own reader | decode, seek |
| MP3 | yes | yes | MediaCodec with Seemless's frame index · FFmpeg | decode, seek, loop seam |
| AAC in M4A | yes | yes | MediaCodec · FFmpeg | decode, seek, loop seam |
| **ALAC in M4A** (16/24-bit, 22–96 kHz, mono, stereo, 5.1) | yes | yes | Seemless's own decoder on every platform | bit-exact against the source WAV, seek, tags, artwork, lyrics, loops, a 190 s file |
| Ogg Vorbis | yes | yes | MediaCodec with Seemless's page index · FFmpeg | decode, seek, loop seam |
| Opus | yes | yes | MediaCodec · FFmpeg | decode, seek, loop seam |

An `.m4a` can hold AAC or ALAC; Seemless reads the MP4 sample description to find which, and Track info shows the real codec. Other files play on Android when the device has a decoder; the library checks and marks files it cannot play. On the desktop, FFmpeg comes from the LGPL build of `org.bytedeco:ffmpeg` (dynamically linked); no GPL component is bundled. See `LICENSE-THIRD-PARTY.txt`.

## What is new in 1.2.0

- **Smart Loop**: the 1.0 loop detector (see *Detection*); up to three candidates with length, share of the song, compatibility and confidence; a slower thorough search on request. Loops saved by 1.1 are kept and keep playing.
- **Home**: "Library" with Playlists, Artists, Albums and Songs (choose and reorder them with "…" › Edit), then **Recently Added**, the newest albums and playlists.
- **Clear song modes**: Smart Loop, repeat the whole song, normal; "Play this song once". Loop settings sit behind a gear next to the Smart Loop button; automatic detection can be switched off without losing saved loops.
- **AutoMix** (off by default): beat-matched transitions between songs (see *AutoMix*), crossfade fallback, no-transition option, same-album gapless, per-transition preview and "Don't mix".
- **Album gain and ReplayGain**: level by track or by album; ReplayGain tags are used when present.
- **Library**: Playlists, Artists, Albums, Songs in that order; a built-in **Favorite Songs** playlist; favourite artists and albums with a "Favourites only" filter.
- **Metadata editor**: change a song's details in Seemless's library, or write them into FLAC and MP3 files after confirming (a copy of the original is kept; Undo in Track info). **Identify song**: MusicBrainz by title, artist and length on every platform; AcoustID fingerprints on Windows and Linux when Chromaprint's `fpcalc` is installed and you enter your AcoustID key. No audio is uploaded.
- **Statistics dashboard**: doughnuts (genres, artists), bars (top artists, albums), listening over time, listening by hour, calendar heatmap; daily to all-time and custom ranges; tap for values.
- **Achievements** as a grid of Seemless's own medals, grey until unlocked, each unlocked one shareable or savable as an image. Recap artwork is smaller.
- **Themes**: OLED Black, Midnight, Deep Violet, Aurora, Warm Paper, Graphite, Ocean, Dark Emerald, Rose Dusk and a custom background, plus an accent taken from the playing song's artwork.
- **Visualizer styles**: frequency bars, spectrum, waveform, circular, ambient.
- **Desktop**: Linux MPRIS (desktop media controls and keys), Windows media keys in the background.

## What is new in 1.1.0

- **Volume normalisation** (on by default, switch in Settings): integrated loudness (BS.1770-4 / EBU R128) and 4× oversampled true peak are measured once per file, in the same decoding pass as loop analysis, and stored. Playback applies a gain towards −18 LUFS that never pushes the true peak above −1 dBTP (range +12 / −24 dB, no limiter, no compression). Files are never changed. Gain changes glide over 0.75 s; a loop's two sides are the same file, so the gain is identical across every crossfade.
- **Export and import of loops**: everything, selected songs, an album or a playlist, as a ZIP with versioned JSON (`seemless-loops`, schema 1): file identity by content (hash, size, codec, sample rate, frames), metadata, loop points in frames and milliseconds, crossfade, selection type, algorithm version, audio signatures, unloopable flags and loudness. Import shows a preview (will import / already saved / your manual kept / not in library / not valid here), never matches by path, checks the audio when a file was matched only by title, artist and length, and keeps your manual loops unless you choose to replace them. The same file moves between Android, Windows and Linux.
- **Windows and Linux apps** with the same engine, loops, normalisation, recaps, achievements, scrobbling and export/import.
- **Android Auto**: the existing media library service, tested through a MediaBrowser client (browse, play in the background).
- **ALAC** (see *Formats*).
- **Mark as unloopable**: the song always plays to its end and the queue moves on, even with repeat-one and with seamless looping on. Stored, survives restarts, travels with exports.
- **Shuffle loopable**: shuffles only songs with a valid loop for the unchanged file, never unanalysed or unloopable ones; shows how many qualify and explains when there are not enough.
- **Simpler loop menu**: on/off, unloopable, the recommendations and actions; explanations are behind *Read description*.
- **Listening Recap**: daily, weekly, monthly and yearly, with permanent yearly archives and a year comparison. Time counts only while audio actually plays (pauses, buffering and seeking add nothing); each loop pass counts as a listen; days use the local date at the time of listening, so time zones and DST are handled. History can be cleared, with or without archives.
- **Last.fm and ListenBrainz**: opt-in per service, offline queue, each listen sent once, credentials encrypted with the Android Keystore (DPAPI on Windows, Secret Service on Linux).
- **Achievements**: 33 original achievements (time, artists, songs, albums, genres, days, streaks, recaps, loops), each unlocked once with its date.
- **Navigation**: a Recap tab (Achievements from there); Playlists moved into Library.
- **Equalizer**: 10 bands (31 Hz–16 kHz, ±12 dB), preamp, clipping protection (lowers the level by the largest boost), 12 presets, your own presets, on/off; on Android a separate setting per output (speaker, wired, Bluetooth, USB) when you turn that on. Applied during playback only; files are never changed.
- **Gapless playback** (on by default): the next song is opened before the current one ends and starts at its exact last sample when both share a sample rate and channel layout (otherwise there is the usual short restart). Loops are unaffected: a looping song never ends.
- **Target loudness** for normalisation (−23, −18, −16 or −14 LUFS) and a per-song correction (±12 dB) in Track info.
- **Smart playlists**: 14 built in (favourites, most played, never played, loopable, unloopable, recently added, and more) and your own rules.
- **Favourites, star ratings and dislike**, per-song artwork controls (replace, remove, reset), and a 20-second rule for skips: leaving a song in its first 20 seconds counts as a skip; after that, or after a loop pass, it does not.
- **Duplicates** (Settings › Library): identical files and the same song in other formats, with the best-quality copy marked. Seemless never deletes or changes files.
- **Visualizer** (off by default): 24 frequency bars on Now Playing, computed only while they are shown.
- **Listening calendar** in Recap, and a **shareable recap card** (image) for weekly, monthly and yearly recaps.
- **Open on**: choose the page Seemless opens on. Settings always opens at its top level, and the library search starts empty.
- **Desktop**: mini player (tray menu or Ctrl+M), a setting for what closing the window does, and the media keys while the window has focus.

## What is implemented

- **Loop engine**: detection (above), top three recommendations with score and explanation, seam preview, honest "no suitable loop", seamless dual-decoder playback, intro plays once, clean exit when disabled.
- **Manual loop editor** with full and zoomed waveforms, draggable A/B markers, ±10 ms to ±1 s nudges and preview; manual loops are never overwritten by analysis.
- **Permanent loop memory** keyed by file identity; follows moved/renamed files; invalidates on content change; priority manual → chosen recommendation → best automatic → none.
- **Scan Library for Loops**: whole library, folder, album, selected tracks, missing-only or reanalyse; pause/resume/cancel; persistent queue that resumes after a restart or crash; respects charging, Battery Saver, battery level and (optionally) playback; outcome counts (with loop / no loop / failed / pending / needs reanalysis).
- **Lyrics**: embedded (ID3 USLT/SYLT, Vorbis comments, MP4) and `.lrc`/`.txt` next to the file; synced line highlighting with tap-to-seek; right-to-left text (Arabic, Hebrew) laid out correctly; no online lyrics.
- **Library**: MediaStore plus folders added through the system picker; songs, albums, artists, genres, folders; search; track info with source format versus device output (no bit-perfect claim).
- **Artwork**: embedded and folder images; optional online lookup (MusicBrainz + Cover Art Archive) only after the user turns it on; cached; manual replace.
- **Shuffle engine**: real weighted random order (not a sort) with skip-aware bias and adjustable strength, artist/album variety and recency spacing; plain shuffle available.
- **Skip statistics and listening patterns**: skips vs. completions per track (reason-aware: a user skip is not an error or a queue jump); time-of-day patterns with an explicit cold-start state; everything on the device, with reset.
- **Playlists and queue**: create, rename, reorder, delete; queue editing; queue and position restored on launch.
- **Playback**: Media3 session with notification and lock-screen controls, Bluetooth/headset buttons, audio focus, pause on unplug, background playback, Android Auto browse tree (songs, albums, artists, playlists, saved loops) and voice search.
- **Settings**: appearance (theme, accent, artwork colours), library folders, seamless loops (intro, best detected loop, analyse when needed, crossfade), loop scanning (speed, charging only, during playback, background), shuffle, listening history, artwork, playback.

## Known limitations

- On Android, decoding uses the platform decoders (no bundled FFmpeg) except for WAV/AIFF and ALAC, which Seemless decodes itself. On the test emulator (Android 14), the platform FLAC path delivers 24-bit files as 16-bit PCM; Seemless reports what it actually receives ("Decoded as" in Track info). AC-3 and other formats play only where the device has a decoder; the library marks files it cannot play.
- Android Auto was tested through a MediaBrowser client on the emulator (browsing, playback in the background), not on a car head unit or Google's Desktop Head Unit.
- Last.fm and ListenBrainz were tested against a local stand-in for both services (queueing offline, sending once, retry), not against real accounts. Last.fm needs API keys (see *Building*).
- Desktop: output goes through Java Sound in 16-bit at the file's sample rate when the device accepts it (otherwise resampled); more than two channels are downmixed to stereo. The MSI is not code-signed, so Windows SmartScreen warns on first install. The Flatpak is a bundle file, not published on Flathub.
- `.lrc`/`.txt` files next to a song can only be read from folders added in Settings › Library (Android 11+ storage rules).
- File identity uses a quick hash (size + three 64 KiB samples), not the whole file. An edit that keeps the exact size and changes none of the sampled bytes is not detected. When the size or sampled bytes do change, the saved loop is checked against the audio around A and B before it is used.
- Analysis covers the first 40 minutes of a file; more than two channels are downmixed for analysis and playback.
- AutoMix assumes a steady tempo and 4/4 bars; songs in other metres or with tempo changes get a crossfade or a less exact mix.
- Windows: the media keys work in the background, but Seemless does not appear in the Windows media overlay (SMTC needs the WinRT media session, which is not used). Linux: MPRIS needs a session bus on a socket path, as systemd-based desktops provide (not an abstract socket); the Flatpak may own its name.
- Tags can be written into FLAC and MP3 files; for other formats the metadata editor changes Seemless's library only. On Android, song identification matches by title, artist and length (no fingerprinting on the phone).
- The visualizer is drawn from the audio as it is rendered, about a third of a second before it is heard on Android.
- All measurements below come from an emulator in CI; there are no real-device battery measurements yet.

## Test results (CI, 1.1.0, commit edcca81)

- JVM: 113 tests, all passing — loop engine 46 (analysis on synthetic and real recordings, renderer seams, crossfade, WAV/AIFF parsing, MP3 frame index, Ogg page index, loudness meter and normalisation, equalizer, visualizer bands), core logic 65 (shuffle, listening patterns, the 20-second skip rule, lyrics, tag reading, identity, scan policy, loop export/import, recaps, achievements, smart playlists, duplicates, listening calendar, scrobbling), app unit 2.
- Android lint: no errors.
- Instrumented, API 34 emulator, on real encoded files: 40 tests, all passing — decoding of every format including ALAC, sample-accurate seeking, loop detection and seam continuity through real decoders, engine looping through `AudioTrack`, Next while looping (the song finishes, then the queue moves on), unloopable songs with repeat-one, gapless playback (two files join with every sample in place), visualizer, normalisation target and per-song correction, export/import, loopable-only shuffle, recaps, calendar and recap card, achievements, scrobbling against a local server, Android Auto browsing, artwork per song, launch page and navigation resets, database migrations from 1.0.0 and 2.0.0, scan worker, and a UI tour with screenshots.
- Desktop self-test on Windows, Linux (installed app and AppImage) and Flatpak: every check passes in both phases (before and after a restart), including gapless sample-exact joins, the equalizer, Next while looping, normalisation and loop export/import.

## Performance (measured)

Emulator: Android 14 x86_64 (`sdk_gphone64_x86_64`, 4 GB), GitHub Actions runner with KVM. Emulator numbers are not phone numbers; treat them as relative.

| Measurement | Result |
|---|---|
| Cold start (`am start -W`, 3 runs per CI build, several builds) | 629–938 ms |
| Memory after launch, idle | 106–108 MB PSS (Java heap ≈ 12 MB, native ≈ 16 MB) |
| CPU while idle | 0 % |
| Engine CPU during playback (FLAC, ≈ 6.7 s) | 1.7–2.0 % of one core, 0 underruns |
| Whole app via media session (8 s playback) | 432–563 ms CPU (5–7 % of one core, includes UI) |
| Decode 60 s of audio | WAV 0.3–0.6 s · FLAC 0.8 s (24/96: 1.2 s) · MP3 1.3 s · AAC 2.0 s · Opus 2.0 s · Vorbis 2.3 s |
| Loop analysis of a 60 s song | 1.4–2.6 s CPU (FLAC 1.4 s, MP3 1.7 s, AAC 2.5 s, Vorbis 2.6 s) |

Battery: not measured (no physical device in CI). The design keeps the cost low — one render thread that blocks while playing and sleeps while paused, `AudioTrack` power-saving mode, analysis only on demand or in a WorkManager job with charging/Battery Saver/battery-level rules — but that is a design statement, not a measurement.

## Proposed features (not implemented)

Suggestions only, outside the requested scope:

1. A home-screen widget with the loop toggle.
2. Album-mode normalisation (one gain per album instead of per song).
