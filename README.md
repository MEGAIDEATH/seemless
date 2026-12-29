# Seemless

## Start here

This repository has two branches. Read this before working on it.

| Branch | What it holds |
|---|---|
| **`ios/main`** | **The current work.** The iPhone app (`ios/`), and beside it the newest Android, Windows and Linux code (version 1.2.1). Its [README](https://github.com/MEGAIDEATH/seemless/blob/ios/main/README.md) is the up-to-date one; [ios/PROJECT_CONTEXT.md](https://github.com/MEGAIDEATH/seemless/blob/ios/main/ios/PROJECT_CONTEXT.md) holds the owner's rules and decisions. |
| `main` | Android 2.0.0 (whole-song repetition). This version was **withdrawn**: the owner prefers the section loops of 1.0 and 1.2.1. The code is kept, but do not build new work on it. |

- **Downloads:** every published version is on the [Releases page](https://github.com/MEGAIDEATH/seemless/releases). The newest Android and desktop version is 1.2.1.
- **Old versions:** the source of each release is its tag (`v1.0.0`, `v1.1.0`, `v1.2.0`, `v1.2.1`, `v2.0.0`), so no old branches are needed.
- **Test results from GitHub Actions** are stored outside the branch list: `git fetch origin refs/ci-results/android && git show FETCH_HEAD:SUMMARY.txt`.
- **Planned:** an Android version that copies the iPhone app exactly. The owner will say when to start. Begin from `ios/main`, not from this branch.

The rest of this page describes Android 2.0.0.

## Android 2.0.0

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

CI (`.github/workflows/android.yml`) runs all of the above on every push, including the instrumented suite on an API 34 emulator, and publishes logs, test reports, screenshots, the APK and **listenable recordings of every tested transition** (`transitions/`, MP3) to `refs/ci-results/android` (not a branch, so it does not appear in the branch list).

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
- AAC files play as encoded: Android's AAC loudness normalisation, DRC and limiter are switched off, because they altered the music and made two decodes of the same file differ. If the platform ignores these settings on a device, transitions still work but AAC playback there may include that processing.
- Transition quality is estimated from signal measurements, not from listening: tempo, downbeat and key detection can be wrong on rubato, free-time or heavily layered music, and very different arrangements at the two ends lower the score even when a listener might accept the join. Downbeats are only trusted when one bar phase clearly wins; otherwise bar alignment counts as unknown.
- The synthetic test songs are generated (no copyrighted recordings are used); real-world results will vary more than the test catalogue suggests.
- All measurements below come from an emulator in CI; there are no real-device battery measurements yet.

## Test results (CI, commit `b2c225f` on `main`)

Build, Android lint (no errors), 77 JVM tests and 28 instrumented tests on an Android 14 (API 34) emulator — all passing.

**Full-song repetition, on the JVM** (`loopengine`, 35 tests). Eight generated songs with real structure (intro, verses, choruses that repeat, bridge, ending) and deliberately different ends: a pop song with a fade-out, a ballad with leading/trailing silence and a final chord ringing out, drums at both ends, a melodic ending, a hard stop surrounded by silence, fade-in + fade-out, a tempo *and* key clash (88 → 140 BPM, +6 semitones), and a spoken ending. Verified:
- every recommendation starts in the ending (last 45 s, second half) and re-enters the introduction (≤ 4 s after its first sound), never at a chorus; each repetition covers the song;
- natural joins are found seamless (5 songs), beat-matched where both ends share a tempo, tempo within 2 %; the clash and the spoken ending are **not** called seamless and come with a reason; too-short and silent files get none;
- boundaries: leading/trailing silence to ±30/50 ms, fade-out and fade-in detected;
- rendered through `SongRenderer`: the first pass is the song sample-for-sample from frame 0; the overlap is exactly the mix of ending and introduction; afterwards the song continues sample-for-sample through its body and repeats again; no 250 ms of silence, no click (sample steps ≤ the music's own), no loudness dip or spike against the two sides;
- repeat off plays to the real end; switching off mid-transition finishes it cleanly; switching on late blends immediately; a grid point just past the last sample holds the beat with silence; ordinary repeat when no transition; seeks; position mapping; deterministic analysis; cancellation; a 25-minute file is analysed at both ends only (decodes < 20 % of it); manual transitions cannot become section loops.

**Full-song repetition, on the emulator through Android's real decoders** (`TransitionPipelineTest`): the pop song as FLAC, WAV, MP3, AAC, Ogg Vorbis and Opus, plus every other structure in some format (MP3, AAC, Opus, WAV, Vorbis, FLAC, MP3):

| File | Outcome | Ending → intro, overlap | Loudness dip / spike in the join |
|---|---|---|---|
| pop (FLAC, WAV) | seamless, 84 % | 0:49.49 → 0:00.00, 8.0 s, beat-matched | 0.1 / 2.6 dB |
| pop (MP3) | seamless, 79 % | 0:51.03 → 0:00.03, 5.0 s | 0.1 / 2.7 dB |
| pop (AAC) | seamless, 80 % | 0:51.48 → 0:00.45, 7.7 s | 0.0 / 1.7 dB |
| pop (Vorbis) | seamless, 87 % | 0:48.50 → 0:00.01, 9.0 s | 0.1 / 1.5 dB |
| pop (Opus) | seamless, 85 % | 0:47.99 → 0:00.00, 11.2 s | 0.0 / 2.6 dB |
| ballad, final chord (MP3) | seamless, 82 % | 1:06.74 → 0:01.02, 10.3 s | 0.0 / 1.1 dB |
| drums both ends (AAC) | seamless, 80 % | 0:52.00 → 0:01.38, 0.47 s | 0.0 / 0.0 dB |
| hard stop + silences (Opus) | seamless, 81 % | 0:57.71 → 0:02.00, 0.12 s | 0.0 / 0.0 dB |
| fade-in + fade-out (WAV) | seamless, 88 % | 0:59.36 → 0:00.00, 10.1 s | 0.5 / 0.1 dB |
| melodic ending (Vorbis) | seamless, 70 % | 1:02.39 → 0:00.00, 4.9 s | 0.0 / 2.6 dB |
| tempo + key clash (FLAC) | best available, 55 %, low confidence | 0:38.81 → 0:00.10, 9.8 s | 1.1 / 0.3 dB |
| spoken ending (MP3) | best available, 53 %, low confidence | 0:50.04 → 0:00.12, 5.0 s | 2.0 / 1.3 dB |

For each: the first pass equals linear decoding of the file from its first sample; after the join the song continues exactly (lossless) or with correlation ≥ 0.995 (lossy); no silence the song does not have, no click. Two decodes of the same file are identical for every format. The real engine on `AudioTrack` starts at 0:00, joins the ending into the introduction and plays on; with repeat off it reaches the end. All 13 joins are published as MP3 recordings (6 s before to 6 s after each join) in `transitions/` of the CI results with a description of each.

**Persistence and scanning** (instrumented): manual and automatic transitions survive an app restart (new database connection) and are applied without new analysis; a manual transition is never overwritten by analysis; priority chosen → automatic → plain repeat; lower-confidence transitions wait for the user; manual section loops are refused; modified files invalidate the saved transition, touched/moved files keep it; migration from 1.0 keeps old section loops apart and marks old analyses for reanalysis; library scanning finds end → beginning transitions, skips valid analyses and saved transitions, pauses/resumes/cancels and recovers after an interruption. Also: decoding of every format and sample-accurate seeking, metadata, corrupt files, media session and Android Auto tree, and a UI tour with screenshots (transition sheet, editor, Now Playing with the two marked regions).

What was not done: no listening by a person; the recordings are there for that.

## Performance (measured)

Emulator: Android 14 x86_64 (`sdk_gphone64_x86_64`, 4 GB), GitHub Actions runner with KVM. Emulator numbers are not phone numbers; treat them as relative.

| Measurement | Result |
|---|---|
| Cold start (`am start -W`, 3 runs per CI build, several builds) | 629–1026 ms |
| Memory after launch, idle | 106–110 MB PSS (Java heap ≈ 12 MB, native ≈ 16 MB) |
| CPU while idle | 0 % |
| Engine CPU during playback, including a transition (FLAC, 13 s) | 2.7 % of one core, 0 underruns |
| Whole app via media session (8 s playback) | 432–736 ms CPU (5–9 % of one core, includes UI) |
| Decode 60 s of audio | WAV 0.3–0.6 s · FLAC 0.8 s (24/96: 1.2 s) · MP3 1.3 s · AAC 2.0 s · Opus 2.0 s · Vorbis 2.3 s |
| Transition analysis of a 50–80 s song (decode + analysis) | 3.7–6.8 s CPU (WAV 3.9 s, FLAC 4.4 s, AAC 3.7–5.4 s, MP3 4.7–6.4 s, Opus 5.1–6.4 s, Vorbis 6.2–6.8 s); on the JVM 0.6–1.6 s for 50–150 s songs |

Battery: not measured (no physical device in CI). The design keeps the cost low — one render thread that blocks while playing and sleeps while paused, `AudioTrack` power-saving mode, analysis only on demand or in a WorkManager job with charging/Battery Saver/battery-level rules — but that is a design statement, not a measurement.

## Proposed features (not implemented)

Suggestions only, outside the requested scope:

1. Replay-gain / loudness normalisation across tracks.
2. Export and import of saved transitions (for moving to a new phone).
3. A home-screen widget with the seamless-repeat toggle.
