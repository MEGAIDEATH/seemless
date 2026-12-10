# Seemless release history

Every release is kept: its source commit, its original build, its notes and checksums. Details per version are in `release-archive/vX.Y.Z/`; the machine-readable list is `release-archive/release-index.json`. On Windows, `release-history.bat` shows this history in a console window.

| Version | Date | Platforms | Source | Build | Tests (CI) |
|---|---|---|---|---|---|
| 1.0.0 | 2026-12-07 | Android | `94e064c` (branch `release/1.0.0`) | APK, debug key | 72 JVM, 22 instrumented: all pass |
| 2.0.0 | 2026-12-08 | Android | `7ca3505` (branches `backup/2.0.0`, `main`) | APK, debug key | 77 JVM, 28 instrumented: all pass |
| 1.1.0 | 2026-12-08 | Android, Windows, Linux | `71add82` (branch `dev/1.1.0`) | APK (release key), MSI, portable ZIP, AppImage, Flatpak | 113 JVM, 40 instrumented, 42 desktop checks on each platform: all pass |
| 1.2.0 | 2026-12-10 | Android, Windows, Linux | `3f6713a` (branch `dev/1.2.0`) | APK (release key), MSI, portable ZIP, AppImage, Flatpak | 134 JVM, 42 instrumented, 53–54 desktop checks on each platform: all pass |
| 1.2.1 | 2026-12-10 | Android, Windows, Linux | `31551a9` (branch `dev/1.2.0`) | APK (release key), MSI, portable ZIP, AppImage, Flatpak | 127 JVM, 42 instrumented, 53–54 desktop checks on each platform: all pass |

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

---

## 1.1.0 → 1.2.0

**Changed**
- Smart Loop rebuilt: the longest loop that repeats seamlessly is recommended first, with no minimum share of the song. Up to three candidates with share of the song, compatibility, confidence and an explanation; an optional thorough search. 1.1.0 loops are kept and keep playing.
- Home screen: "Library" with Playlists, Artists, Albums and Songs ("…" › Edit), then Recently Added albums and playlists.
- Song modes: Smart Loop, repeat the whole song, normal; "Play this song once".
- Library order Playlists, Artists, Albums, Songs (also in Android Auto); Favorite Songs is a built-in playlist.

**New**
- AutoMix (off by default): beat-matched transitions on 8-bar phrases, tempo matched by up to 6 % without changing pitch, equal-power fades and a bass exchange; crossfade fallback; same-album gapless; preview and per-transition opt-out.
- Album gain and ReplayGain tags.
- Metadata editor (library only, or written to FLAC and MP3 after confirmation, with Undo); song identification through MusicBrainz, and AcoustID fingerprints on Windows and Linux.
- Statistics dashboard; achievements as a medal grid, grey until unlocked, shareable as images.
- Ten colour themes plus custom; accent from the playing song's artwork; visualizer styles.
- Linux MPRIS media controls; Windows media keys in the background; desktop library loop scan.

**Fixed**
- AutoMix beat grid aligned to the audio (it was about 16 ms early) and downbeats placed correctly.
- The looping indicator no longer keeps the interface busy every frame.

**Tests**: 113 → 134 JVM, 40 → 42 instrumented, 42 → 54 desktop checks on Linux (53 on Windows and in the Flatpak, where the MPRIS check does not apply).

**Replaced build**: 1.2.0 was first published on 2026-12-09 from `d7823f0` with a rule that a loop must cover at least 70 % of the song. At the user's request that rule was dropped and the Home screen redesigned, and 1.2.0 was republished from `3f6713a`; the first build is not kept as a release.

**What remained**: no Windows media overlay (SMTC); tags are written for FLAC and MP3 only; Android identifies songs from their details, not by fingerprint; MPRIS needs a session bus on a socket path; AutoMix assumes steady 4/4 music; no real-device battery measurement.

**Upgrading**: installs over 1.1.0 (same signing key, versionCode 4); loops, history and settings carry over.

---

## 1.2.0 → 1.2.1

**Changed**
- Smart Loop uses the Seemless 1.0 loop detector again (best-scoring seamless section first), as the user asked. 1.2.0's longest-good-loop detector is withdrawn. Songs analysed by 1.2.0 are analysed again; saved loops are kept.

**Removed**
- The infinity progress indicator. While a loop repeats, the normal progress bar stays, with the loop's A and B marks.

**Fixed**
- Desktop: a playback callback could overwrite a loop that had just been applied, so a song sometimes played without its loop.

**Tests**: 134 → 127 JVM (the tests of the withdrawn detector were replaced by 1.1.0's detector tests), 42 instrumented, 53–54 desktop checks.

**Upgrading**: installs over 1.2.0 and 1.1.0 (same signing key, versionCode 5).
