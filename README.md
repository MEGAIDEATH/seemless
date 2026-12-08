# Seemless

A local Android music player built around **seamless whole-song repetition**: the complete song plays from its first note to its ending, and the ending flows straight into the song's own introduction — no pause, no abrupt restart — so the song can repeat indefinitely as one continuous piece. Seemless finds the most natural way to join the end to the beginning, remembers the transition you choose forever, and can analyse your whole library in advance.

- Package: `com.seemless.app` · Version 2.0.0 (versionCode 2) · minSdk 26 (Android 8.0) · targetSdk 35
- Kotlin · Jetpack Compose (Material 3, custom design) · Media3 session · Room · DataStore · WorkManager · Coroutines/Flow
- Everything runs on the device. No account, no cloud, no uploads. The only network access is the optional, consent-gated artwork lookup.

## Building

Requirements: JDK 17, Android SDK with platform 35 (Android Studio Ladybug or newer works).

```bash
./gradlew :app:assembleDebug              # APK: app/build/outputs/apk/debug/app-debug.apk
./gradlew :loopengine:test :core:test     # pure-Kotlin engine/logic tests (no Android needed)
./gradlew :app:testDebugUnitTest :app:lintDebug
./gradlew :loopengine:generateFixtures && scripts/encode-fixtures.sh app/src/androidTest/fixtures   # needs ffmpeg
./gradlew :app:connectedDebugAndroidTest  # emulator/device: decoding, full-song transitions, DB, scan worker, session, UI tour
```

CI (`.github/workflows/android.yml`) runs all of the above on every push, including the instrumented suite on an API 34 emulator, and publishes logs, test reports, screenshots, the APK and **listenable recordings of every tested transition** (`transitions/`, MP3) to the `ci-results` branch.

## Architecture

```
loopengine/   pure Kotlin, no Android — the transition engine
  Pcm.kt            PcmSource abstraction (seekable float PCM), helpers
  RawPcm.kt         WAV/RF64/AIFF/AIFF-C parser + exact-seek PCM reader (8/16/24/32-bit, float)
  Features.kt       FFT, anti-alias decimator, streaming feature extractor
  BeatTracker.kt    tempo (ACF + prior + octave correction) and DP beat tracking
  TransitionAnalyzer.kt  end → beginning analysis: boundaries, grids, keys, candidate search, rendered verification
  TransitionModels.kt    SongTransition, candidates, outcomes, TransitionRules (end/intro limits)
  Crossfade.kt      correlation-adaptive constant-power crossfade, signatures
  SongRenderer.kt   dual-decoder renderer that repeats the whole song through its transition
  Mp3FrameIndex.kt, OggPacketReader.kt   exact sample numbering for MP3 and Ogg Vorbis
core/         pure Kotlin, no Android — app logic that must be correct
  shuffle/          weighted (skip-aware) shuffle with diversity pass
  stats/            skip/listen session tracking, time-of-day pattern analysis
  lyrics/           LRC/SYLT parsing, RTL detection, source priority
  metadata/         ID3v2/ID3v1, FLAC, Ogg Vorbis/Opus, MP4, RIFF/AIFF tag reader
  identity/         quick content hash, move/modify detection, transition validity, selection priority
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

## Seamless repeat: how the whole song joins itself

**What it does.** With seamless repeat on, playback starts at the song's first sample and runs through the entire song — introduction, verses, choruses, bridge, ending. Near the end, the ending and the song's own introduction overlap for a short, analysed stretch; then the song simply carries on through its whole length again. Only that overlap is engineered. Nothing in the middle is skipped or repeated, and pitch and tempo are never changed.

**What changed from 1.0.** Seemless 1.0 searched the *middle* of a song for a section whose end resembled its start (A–B) and repeated that section, so a listener heard a few bars over and over. 2.0 removes that detector entirely. Every transition now starts in the **ending** (within the last 45 s, never before the song's midpoint) and lands in the **introduction** (at most 4 s after its first sound); the editor enforces the same (`TransitionRules`), so a manual transition cannot turn into a section loop either. Old section loops are kept in the database untouched (`loop_selections`), marked as legacy, and never played or reinterpreted.

### Analysis (`TransitionAnalyzer`)
1. **One decoding pass**: a whole-song level/peak envelope and stereo-width profile, plus decimated (~22 kHz) mono audio of the first 45 s and the last 75 s. Files longer than 20 minutes are decoded at both ends only.
2. **Boundaries**: first and last audible sample (leading/trailing silence), fade-out (or long final decay) and fade-in, from smoothed level curves.
3. **Each end separately**: spectral features (32 log bands, chroma, flux), tempo and beat grid measured locally (the first 24 s / last 30 s, so a slow intro or a different ending tempo is seen as such), beats refined to the sample where the energy actually rises, a robust tempo line through them, the grid continued through the ending's decay and back to the very first sound, downbeat phase from kick/bass onsets and chord changes, and key (Krumhansl–Kessler profiles).
4. **Candidates** = (where the ending starts to give way, where the introduction enters, overlap length). When both ends share a tempo (±4 %, octave-aware) the introduction's beats are placed **exactly on the ending's beat grid**, bar lines aligned where the downbeats are clear; overlaps of 1–32 beats or "to the end of the decay". Otherwise free placements on a 100 ms grid with 0.15–9 s overlaps. An overlap may run past the file's end (the ending is then silent there), and a grid point a few ms past the last sample is held with silence so the beat stays exact.
5. **Scores**: timbre, harmony (chroma + key compatibility), loudness before vs after, rhythm (grid error and drift in ms, bar alignment), clashing transients, completeness (audible music skipped, loud ending faded early), stereo image, muddiness (two full-level passages on top of each other); the weakest musical aspect limits the total.
6. **Rendered verification**: each promising candidate is mixed from the decoded audio with exactly the playback gain curves (both fade shapes) and measured: loudness path over 400 ms windows against a line from before to after (dips, spikes), phase cancellation per 100 ms, any quarter-second gap, and a strong introduction pushed down by the fade.
7. **Outcome**: up to three mutually different transitions with estimated **quality**, **confidence** and an explanation. *Seamless* ≥ 70 %; otherwise *best available* (one or two, labelled lower confidence — the user chooses between them and plain repeat; they are never applied automatically) or *none* (plain repeat).

### Playback (`SongRenderer`, `SeemlessAudioEngine`)
The primary decoder plays the song forward from frame 0. Two seconds before the transition point a second decoder is positioned sample-accurately at the introduction's entry point; across the overlap both run in lock-step and are mixed (correlation-adaptive equal-power, or "introduction at full level" over a decaying ending — 12 ms entry ramp, no click); afterwards the second decoder carries on through the rest of the song and the first is kept for the next repetition. No seek ever happens in the audible path. Repeat off: the song plays to its real end. Repeat switched on after the transition point: the blend starts immediately. Without a usable transition, repeat is ordinary.

Both decoders must agree on frame numbering to the sample, so every decoder path numbers its output exactly: WAV/AIFF are read directly; MP3 is fed frame by frame from Seemless's own frame index and counted; Ogg Vorbis is fed packet by packet from an Ogg page index and numbered from granule positions; for AAC and others a per-file post-seek correction is measured once against linear decoding.

The engine renders on one audio-priority thread into a single float `AudioTrack` at the file's own sample rate in power-saving mode; it blocks while playing and sleeps on its command queue while paused.

### Memory and identity
Chosen and hand-made transitions are stored in Room (`transition_selections`: ending point, introduction point, overlap, curve, correlation) with file URI, size, modification time, a quick content hash (SHA-256 of size + three 64 KiB samples), loudness signatures around the ending point and the introduction point, algorithm version and type. Analysis results (`loop_analysis` with `kind = FULL_SONG`, `transition_candidates`) are cached so a song plays its transition immediately next time. Priority: **your transition (made or chosen, or "plain repeat") → best seamless recommendation → plain repeat**; analysis never overwrites a saved choice. Moved/renamed files keep their transition; if the content changes, the saved points are verified against the new audio and invalidated instead of being applied to different music.

## Formats

Decoded and verified by the instrumented tests on Android's own decoders: FLAC (16-bit and 24-bit/96 kHz), WAV (16/24-bit, 32-bit float), AIFF, MP3, AAC/M4A, Ogg Vorbis, Opus. WAV/AIFF use Seemless's own PCM reader (Android's extractor does not handle AIFF or high-bit-depth WAV). Other formats play when the device has a decoder (ALAC, AC-3 on many devices); the library scan checks for a decoder and marks files it cannot play instead of assuming they work.

## What is implemented

- **Seamless whole-song repetition**: the song starts at its beginning, plays completely, and its ending flows into its introduction; repeats indefinitely; clean exit when switched off.
- **Three recommended transitions** per song (where the ending gives way, which part of the introduction overlaps, crossfade length, quality, confidence, reason) with a preview that starts 6 s before the join; fewer when fewer are good; honest "no high-quality transition" with the choice between the best available one and plain repeat.
- **Transition editor**: whole-song waveform with the ending and introduction overlaps highlighted, zoomed view of either point, ±10 ms…±1 s nudges, crossfade 20 ms–15 s, curve choice, preview, save; limited to the song's two ends.
- **Permanent transition memory** keyed by file identity (see above); legacy 1.0 section loops kept apart.
- **Scan Library for Transitions**: whole library, folder, album, selected songs, missing-only (skips valid analyses and saved transitions) or reanalyse; pause/resume/cancel; persistent queue that resumes after a restart or crash; respects charging, Battery Saver, battery level and (optionally) playback.
- **Lyrics**: embedded (ID3 USLT/SYLT, Vorbis comments, MP4) and `.lrc`/`.txt` next to the file; synced highlighting with tap-to-seek; right-to-left text; no online lyrics.
- **Library**: MediaStore (followed live while the app runs) plus folders added through the system picker; songs, albums, artists, genres, folders; search; track info with source format versus device output (no bit-perfect claim), boundaries, tempo and key at both ends.
- **Artwork**: embedded and folder images; optional online lookup (MusicBrainz + Cover Art Archive) only after the user turns it on; cached; manual replace.
- **Shuffle engine**: weighted random order (not a sort) with skip-aware bias and adjustable strength, artist/album variety and recency spacing.
- **Skip statistics and listening patterns**: reason-aware skips vs. completions; time-of-day patterns with a cold-start state; on the device, with reset.
- **Playlists and queue**: create, rename, reorder, delete; queue editing; queue and position restored on launch.
- **Playback**: Media3 session, notification and lock-screen controls, Bluetooth/headset buttons, audio focus, pause on unplug, background playback, Android Auto browse tree (songs, albums, artists, playlists, seamless repeats) and voice search.
- **Settings**: appearance, library folders, seamless repeat (use the best transition automatically, analyse when needed), library transition scanning (speed, charging only, during playback, background), shuffle, listening history, artwork, playback.

## Known limitations

- Decoding uses Android's own decoders (no bundled FFmpeg). On the test emulator (Android 14), the platform FLAC path delivers 24-bit files as 16-bit PCM; Seemless reports what it actually receives ("Decoded as" in Track info). ALAC, AC-3 and other formats play only where the device has a decoder; the library marks files it cannot play.
- `.lrc`/`.txt` files next to a song can only be read from folders added in Settings › Library (Android 11+ storage rules).
- File identity uses a quick hash (size + three 64 KiB samples), not the whole file. An edit that keeps the exact size and changes none of the sampled bytes is not detected. When the size or sampled bytes do change, the saved transition is checked against the audio around both points before it is used.
- More than two channels are downmixed for analysis and playback.
- Transition quality is estimated from signal measurements, not from listening: tempo, downbeat and key detection can be wrong on rubato, free-time or heavily layered music, and very different arrangements at the two ends lower the score even when a listener might accept the join. Downbeats are only trusted when one bar phase clearly wins; otherwise bar alignment counts as unknown.
- The synthetic test songs are generated (no copyrighted recordings are used); real-world results will vary more than the test catalogue suggests.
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
2. Export and import of saved transitions (for moving to a new phone).
3. A home-screen widget with the seamless-repeat toggle.
