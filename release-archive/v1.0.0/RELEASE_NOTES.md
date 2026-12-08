# Seemless 1.0.0

First release. Android only (minSdk 26, targetSdk 35, versionCode 1). Source: commit `94e064c` (branch `release/1.0.0`).

## Features

- **Section loop engine**: finds a section A→B inside the song whose end flows back into its start. Top three recommendations with a 0–100 % score and an explanation; below 55 % it reports that no suitable loop was found. The intro plays once; turning the loop off lets the song continue to its end.
- **Playback**: two decoders and a correlation-adaptive constant-power crossfade at the seam; no seek in the audible path. Sample-exact decoding for WAV/AIFF (own reader), MP3 (own frame index), Ogg Vorbis (own page index); per-file seek correction for AAC and others.
- **Manual loop editor** with waveform, draggable A/B, nudges and preview; manual loops are never overwritten by analysis.
- **Permanent loop memory** keyed by file identity; follows moved files; invalidated when the content changes.
- **Scan Library for Loops** with pause, resume, cancel and recovery after restart; battery-aware.
- Lyrics (embedded, .lrc/.txt, synced, right-to-left), library, artwork (online lookup only after opt-in), weighted skip-aware shuffle, skip statistics and listening patterns, playlists and queue, Media3 session, Android Auto browse tree.

## Formats

Tested on Android's decoders: FLAC (16-bit, 24-bit/96 kHz), WAV (16/24-bit, float), AIFF, MP3, AAC/M4A, Ogg Vorbis, Opus. ALAC only where the device has a decoder.

## Tests (CI)

72 JVM tests and 22 instrumented tests on an API 34 emulator, all passing; Android lint without errors.

## Known limitations

No bundled FFmpeg; on the test emulator 24-bit FLAC was delivered as 16-bit. Analysis covers the first 40 minutes. Quick-hash file identity. No real-device battery measurements.

## Artifact

`Seemless-1.0.0.apk`: the original CI build of commit `94e064c` (workflow run 47934543548), signed with a debug key. It is preserved unchanged; only the file name was given the version.
