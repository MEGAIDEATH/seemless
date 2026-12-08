# Seemless release history

Every release is kept: its source commit, its original build, its notes and checksums. Details per version are in `release-archive/vX.Y.Z/`; the machine-readable list is `release-archive/release-index.json`. On Windows, `release-history.bat` shows this history in a console window.

| Version | Date | Platforms | Source | Build | Tests (CI) |
|---|---|---|---|---|---|
| 1.0.0 | 2026-12-07 | Android | `94e064c` (branch `release/1.0.0`) | APK, debug key | 72 JVM, 22 instrumented: all pass |
| 2.0.0 | 2026-12-08 | Android | `7ca3505` (branches `backup/2.0.0`, `main`) | APK, debug key | 77 JVM, 28 instrumented: all pass |
| 1.1.0 | 2026-12-08 | Android, Windows, Linux | `71add82` (branch `dev/1.1.0`) | APK (release key), MSI, portable ZIP, AppImage, Flatpak | 113 JVM, 40 instrumented, 42 desktop checks on each platform: all pass |

The APKs of 1.0.0 and 2.0.0 are the original CI builds of those commits, published unchanged as GitHub Release assets. Nothing was rebuilt.

---

## 1.0.0: first release

**Introduced**
- Section loop engine: finds a section A→B inside a song whose end flows back into its start. Up to three recommendations with a score and an explanation; "no suitable loop" below 55 %.
- Sample-accurate loop playback with two decoders and an adaptive crossfade; the intro plays once, and turning the loop off lets the song play to its end.
- Manual loop editor, permanent loop memory keyed by file identity, library-wide loop scan with pause/resume/cancel and restart recovery.
- Lyrics (embedded, .lrc/.txt, synced, right-to-left), library, artwork with opt-in online lookup, skip-aware shuffle, skip statistics, playlists and queue, Android Auto browse tree.

**Audio engine**: own WAV/AIFF reader, own MP3 frame index and Ogg page index for exact sample numbering; Android MediaCodec for the other formats; one float `AudioTrack` at the file's sample rate.

**Formats**: FLAC 16/24-bit, WAV 16/24/float, AIFF, MP3, AAC/M4A, Ogg Vorbis, Opus. ALAC only where the device has a decoder.

**Performance (emulator)**: cold start 629–938 ms; idle memory 106–108 MB PSS; engine 1.7–2.0 % of one core during playback; loop analysis of a 60 s song 1.4–2.6 s CPU.

**Limitations**: no FFmpeg; 24-bit FLAC delivered as 16-bit on the emulator; analysis limited to 40 minutes; no real-device battery measurement.

---

## 1.0.0 → 2.0.0

**Changed**: the purpose of looping. 2.0 repeats the *whole song*: its ending blends into its own introduction.

**Removed**
- The 1.0 section loop detector and section loop playback. Saved 1.0 loops were kept in the database as legacy data and were no longer played.

**New**
- End → beginning transition analysis: silence and fade detection, tempo, beat grid, downbeats and key at each end, beat-matched overlaps, rendered verification of candidates (loudness dips, phase cancellation, gaps).
- Transition editor limited to the two ends of the song.
- MP3 recordings of every tested transition published by CI.

**Fixed**
- AAC: decoded without Android's loudness normalisation, DRC and limiter, so two decodes of a file are identical.
- The library follows MediaStore changes while the app runs.

**Tests**: 72 → 77 JVM, 22 → 28 instrumented.

**Performance (emulator)**: cold start 629–1026 ms; engine 2.7 % of one core including a transition; transition analysis 3.7–6.8 s CPU for a 50–80 s song (more than 1.0's loop analysis).

**What remained**: Android only; no FFmpeg; no real-device battery measurement.

---

## 2.0.0 → 1.1.0

1.1.0 is built on 1.0.0's looping, at the user's request, with the work of 2.0.0 kept where it was not about whole-song transitions.

**Restored**: 1.0 section loops (A→B), the 1.0 loop editor and scanning. The database upgrade keeps 1.0 loops and history and removes 2.0's whole-song transitions.

**Removed**: whole-song transitions (2.0's `TransitionAnalyzer`, `SongRenderer`).

**New**
- Windows (MSI, portable ZIP) and Linux (AppImage, Flatpak) apps, with FFmpeg (LGPL) decoding.
- Own ALAC decoder on every platform; tags, artwork and lyrics for ALAC.
- Volume normalisation (EBU R128, true-peak safe) with a target loudness and a per-song correction.
- 10-band equalizer with presets, custom presets, preamp, clipping protection and per-output profiles on Android.
- Gapless playback, checked sample by sample.
- Unloopable songs; loopable-only shuffle; Next while looping lets the song finish; loop export and import.
- Smart playlists, favourites, ratings and dislikes, duplicate finder.
- Listening recaps (day, week, month, year, archives, year comparison), listening calendar, shareable recap card, achievements.
- Last.fm and ListenBrainz scrobbling (opt-in, offline queue).
- Visualizer, launch-page setting, desktop mini player and close-to-tray setting.
- New app icon; Android release signed with the Seemless release key.

**Fixed**
- Rescanning the library reset "unloopable" and other per-song marks.
- Songs of one album all showed the same artwork.
- Settings reopened on a sub-page; the library search kept an old query.

**Tests**: 77 → 113 JVM, 28 → 40 instrumented, plus a 42-check desktop self-test on Windows, Linux and inside the Flatpak.

**What remained**: no tag editor; no Windows media session (SMTC) or Linux MPRIS; desktop media keys only while the window has focus; Android Auto not tried on a head unit; scrobbling not tried against real accounts; no real-device battery measurement.

**Upgrading**: 1.0.0 and 2.0.0 were signed with a debug key, so 1.1.0 cannot be installed over them; their loops and history do not carry over.
