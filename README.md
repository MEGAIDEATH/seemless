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
`LoopRenderer` uses **two decoders**: the primary plays forward; ~2 s before B a second decoder is positioned sample-accurately just before A. Across the crossfade both are decoded in lock-step and mixed with a **correlation-adaptive constant-power curve** (equal-gain for phase-aligned material, equal-power for uncorrelated textures — no dip, no +3 dB bump), then the second decoder becomes the primary. No seek ever happens in the audible path. The intro plays once; disabling the loop lets the song continue to its real end; enabling it past B fades back into the loop. Positions are derived from decoder presentation timestamps so linear playback and seeks agree on frame numbering (important for lossy formats with priming delay).

The engine (`SeemlessAudioEngine`) renders on one audio-priority thread into a single float `AudioTrack` at the file's own sample rate in power-saving mode; the thread blocks on the AudioTrack while playing and on its command queue while paused, so it uses no CPU when idle.

### Memory and identity
Loops are stored in Room (`loop_selections`) with file URI, size, modification time, a quick content hash (SHA-256 of size + three 64 KiB samples, not the whole file), loudness-envelope signatures around A and B, algorithm version and type. Priority: **manual → chosen recommendation → best automatic → none**; analysis never overwrites a stored selection. If a file is moved/renamed the loop follows it (same size + hash). If the content changes, the saved loop is verified against the new audio and marked invalid (and the track "needs reanalysis") instead of applying old timestamps.

## Formats

Decoded and verified by the instrumented tests on Android's own decoders: FLAC (16-bit and 24-bit/96 kHz), WAV (16/24-bit, 32-bit float), AIFF, MP3, AAC/M4A, Ogg Vorbis, Opus. WAV/AIFF use Seemless's own PCM reader (Android's extractor does not handle AIFF or high-bit-depth WAV). Other formats play when the device has a decoder (ALAC, AC-3 on many devices); the library scan checks for a decoder and marks files it cannot play instead of assuming they work.

<!-- RESULTS -->
