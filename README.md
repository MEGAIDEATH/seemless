# Seemless

A local Android music player built around an **intelligent seamless loop engine**: it finds sections of a song whose end flows naturally back into its beginning, remembers the loop you choose forever, and can analyse your whole library in advance.

- Package: `com.seemless.app` · Version 1.0.0 (versionCode 1) · minSdk 26 (Android 8.0) · targetSdk 35
- Kotlin · Jetpack Compose (Material 3, custom design) · Media3 session · Room · DataStore · WorkManager · Coroutines/Flow
- Everything runs on the device. No account, no cloud, no uploads. The only network access is the optional, consent-gated artwork lookup.

## Building

Requirements: JDK 17, Android SDK with platform 35 (Android Studio Ladybug or newer works).

```bash
./gradlew :app:assembleDebug              # APK: app/build/outputs/apk/debug/app-debug.apk
./gradlew :loopengine:test :core:test     # pure-Kotlin engine/logic tests (no Android needed)
./gradlew :app:testDebugUnitTest :app:lintDebug
./gradlew :loopengine:generateFixtures && scripts/encode-fixtures.sh app/src/androidTest/fixtures   # needs ffmpeg
./gradlew :app:connectedDebugAndroidTest  # emulator/device: decoding, loop pipeline, DB, scan worker, session, UI tour
```

CI (`.github/workflows/android.yml`) runs all of the above on every push, including the instrumented suite on an API 34 emulator, and publishes logs, test reports, screenshots and the APK to the `ci-results` branch.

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
core/         pure Kotlin, no Android — app logic that must be correct
  shuffle/          weighted (skip-aware) shuffle with diversity pass
  stats/            skip/listen session tracking, time-of-day pattern analysis
  lyrics/           LRC/SYLT parsing, RTL detection, source priority
  metadata/         ID3v2/ID3v1, FLAC, Ogg Vorbis/Opus, MP4, RIFF/AIFF tag reader
  identity/         quick content hash, move/modify detection, loop validity, selection priority
  scan/             scan planning, progress maths, battery/playback-aware throttle
app/          Android
  playback/engine   MediaCodecPcmSource, PcmSources (decoder choice), SeemlessAudioEngine (AudioTrack)
  playback/         SeemlessPlayer (Media3 SimpleBasePlayer), PlaybackService (MediaLibraryService + Android Auto tree), PlaybackCore
  loop/             LoopRepository (persistence + priority + validation), LoopAnalysisRunner, LoopCoordinator
  scan/             ScanManager (persistent queue), LoopScanWorker (WorkManager)
  library/          LibraryScanner (MediaStore + SAF, incremental, move detection), MetadataExtractor
  lyrics/ artwork/ stats/ data/db data/prefs ui/
```

The loop engine has no Android dependency, so it is developed and tested on the JVM independently of the UI; the app feeds it decoded PCM through the `PcmSource` interface.

## The loop engine

### Detection
1. **Streaming decode** → mono → 31-tap windowed-sinc decimation to ~22–24 kHz. Memory is proportional to the number of analysis hops (~23 ms each), never to the file size; files longer than 40 minutes are analysed up to 40 minutes.
2. **Features per hop**: RMS level, peak (for the waveform), zero-crossing rate, 32 log-spaced band energies (timbre), 12-bin chroma (harmony), spectral flux (onsets).
3. **Tempo and beats**: autocorrelation of the onset envelope with a log-normal tempo prior and octave correction, then dynamic-programming beat tracking (Ellis 2007).
4. **Exhaustive coarse search** over every (A, length) pair of a time-lag similarity matrix: the *context around A* (±3 s) is compared with the *context around B*, because what precedes B must flow into what follows A. Coarse frames are 1-second windows sampled every 0.25 s so rhythmic content stays comparable for any loop length.
5. **Refinement** at hop resolution, snapping A and B to tracked beats, and scoring: timbre, harmony, loudness match at the seam, beat/bar/phrase alignment, loop length, plus penalties for near-silence, fade-outs and level jumps.
6. **Sample-level seam alignment**: A is shifted by up to one hop to maximise the normalised cross-correlation of the waveforms around A and B (re-decoded from the file); the correlation also selects the crossfade curve and length.
7. **Top three** distinct candidates with a 0–100 % score and a plain-language explanation. Below 55 % Seemless says no suitable loop was found and offers manual selection.

### Playback
`LoopRenderer` uses **two decoders**: the primary plays forward; ~2 s before B a second decoder is positioned sample-accurately just before A. Across the crossfade both are decoded in lock-step and mixed with a **correlation-adaptive constant-power curve** (equal-gain for phase-aligned material, equal-power for uncorrelated textures — no dip, no +3 dB bump), then the second decoder becomes the primary. No seek ever happens in the audible path. The intro plays once; disabling the loop lets the song continue to its real end; enabling it past B fades back into the loop. Both sides of a seam must agree on frame numbering to the sample, so every decoder path numbers its output exactly: WAV/AIFF are read directly; MP3 is fed frame by frame from Seemless's own frame index and counted (Android's MP3 seeking is approximate); Ogg Vorbis is fed packet by packet from an Ogg page index and numbered from the pages' granule positions (Android's Ogg extractor mislabels audio after a seek by up to 1024 samples depending on block sizes); for AAC and others a per-file post-seek correction is measured once by comparing a seek against linear decoding.

The engine (`SeemlessAudioEngine`) renders on one audio-priority thread into a single float `AudioTrack` at the file's own sample rate in power-saving mode; the thread blocks on the AudioTrack while playing and on its command queue while paused, so it uses no CPU when idle.

### Memory and identity
Loops are stored in Room (`loop_selections`) with file URI, size, modification time, a quick content hash (SHA-256 of size + three 64 KiB samples, not the whole file), loudness-envelope signatures around A and B, algorithm version and type. Priority: **manual → chosen recommendation → best automatic → none**; analysis never overwrites a stored selection. If a file is moved/renamed the loop follows it (same size + hash). If the content changes, the saved loop is verified against the new audio and marked invalid (and the track "needs reanalysis") instead of applying old timestamps.

## Formats

Decoded and verified by the instrumented tests on Android's own decoders: FLAC (16-bit and 24-bit/96 kHz), WAV (16/24-bit, 32-bit float), AIFF, MP3, AAC/M4A, Ogg Vorbis, Opus. WAV/AIFF use Seemless's own PCM reader (Android's extractor does not handle AIFF or high-bit-depth WAV). Other formats play when the device has a decoder (ALAC, AC-3 on many devices); the library scan checks for a decoder and marks files it cannot play instead of assuming they work.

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

- Decoding uses Android's own decoders (no bundled FFmpeg). On the test emulator (Android 14), the platform FLAC path delivers 24-bit files as 16-bit PCM; Seemless reports what it actually receives ("Decoded as" in Track info). ALAC, AC-3 and other formats play only where the device has a decoder; the library marks files it cannot play.
- `.lrc`/`.txt` files next to a song can only be read from folders added in Settings › Library (Android 11+ storage rules).
- File identity uses a quick hash (size + three 64 KiB samples), not the whole file. An edit that keeps the exact size and changes none of the sampled bytes is not detected. When the size or sampled bytes do change, the saved loop is checked against the audio around A and B before it is used.
- Analysis covers the first 40 minutes of a file; more than two channels are downmixed for analysis and playback.
- Loop quality depends on the music: through-composed pieces without repetition correctly get "no suitable loop", and very slow or rubato material can get lower scores than a listener would give.
- All measurements below come from an emulator in CI; there are no real-device battery measurements yet.

## Test results (CI, commit on `main`)

- JVM: 72 tests — loop engine 30 (analysis on synthetic music at several tempos, renderer seams, crossfade, WAV/AIFF parsing, MP3 frame index, Ogg page index), core logic 40 (shuffle, listening patterns, skip tracking, lyrics, tag reading, identity, scan policy), app unit 2.
- Android lint: no errors.
- Instrumented, API 34 emulator, on real encoded files (FLAC 16/24-bit, WAV 16/24/float, AIFF, MP3, AAC, Vorbis, Opus, plus corrupt and truncated files): 22 tests — decoding of every format, sample-accurate seeking on every decoder (best lag 0 samples), loop detection on encoded audio, seam continuity through real decoders for FLAC, MP3, AAC, Vorbis and Opus (worst 50 ms level deviation ≤ 0.03 dB, no click), engine looping through `AudioTrack`, no loop for non-repeating audio, persistence (manual never overwritten, priority, move reconnect, modified-file invalidation, missing files, skip counts, playlists, schema), scan worker (outcomes, pause/resume/cancel, recovery after interruption), media session and Android Auto browse tree, and a UI tour with screenshots.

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

1. Replay-gain / loudness normalisation across tracks.
2. Export and import of saved loops (for moving to a new phone).
3. A home-screen widget with the loop toggle.
