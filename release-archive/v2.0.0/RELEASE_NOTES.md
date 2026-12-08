# Seemless 2.0.0

Android only (versionCode 2). Source: commit `7ca3505` (branches `backup/2.0.0` and `main`).

## What changed from 1.0.0

- **Removed**: the 1.0 section loop detector and section loop playback. Saved 1.0 loops were kept in the database, marked as legacy, and not played.
- **New**: whole-song repetition. The complete song plays, and its ending blends into its own introduction, so the song repeats as one piece. Transitions start in the ending (last 45 s, never before the midpoint) and land in the introduction (at most 4 s after its first sound).
- **Analysis**: boundaries (silence, fade-in, fade-out), tempo, beat grid, downbeats and key at each end; beat-matched overlaps when both ends share a tempo; rendered verification of every promising candidate (loudness dips, phase cancellation, gaps).
- Up to three transitions with quality, confidence and an explanation; *seamless* at 70 % or more, otherwise *best available* or plain repeat.
- Transition editor limited to the song's two ends.
- AAC decoded without Android's loudness normalisation, DRC and limiter, so two decodes are identical.
- The library follows MediaStore changes while the app runs.
- CI publishes MP3 recordings of every tested transition.

## Tests (CI)

77 JVM tests and 28 instrumented tests on an API 34 emulator, all passing.

## Known limitations

Transition quality is estimated from measurements, not listening. Tempo, downbeat and key detection can be wrong on rubato or free-time music. Synthetic test songs only. No real-device battery measurements.

## What happened next

The user preferred 1.0's section loops, so 1.1.0 restored them and dropped whole-song transitions.

## Artifact

`Seemless-2.0.0.apk`: the original CI build of commit `7ca3505` (workflow run 47971397314), signed with a debug key, SHA-256 `e14326328cd235560e193f65f72680ca9c09374e19ea7f0180b276473590fdc0`. Preserved unchanged; only the file name was given the version.
