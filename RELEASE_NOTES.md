# Seemless 1.2.1

Seemless 1.2.1 brings back the loop detector of Seemless 1.0 and removes the infinity progress indicator. Everything else is as in 1.2.0.

## Changes

- Smart Loop uses the 1.0 loop detector again: the best-scoring internal section that repeats seamlessly comes first (up to three candidates, at least 8 s). The thorough search uses a finer grid. Songs analysed by 1.2.0 are analysed again when they play or in a library scan; loops you saved or chose are kept.
- While a loop repeats, the normal progress bar stays (with the loop's A and B marks); the infinity indicator is gone, on Android and on the desktop.

## Updating

- Installs over 1.2.0 and 1.1.0 (same signing key, versionCode 5). Loops, history and settings carry over.
- 1.0.0 and 2.0.0 were signed with a test key: uninstall them first (see the 1.1.0 notes).

## Known limitations

Unchanged from 1.2.0: no Windows media overlay (SMTC); tags are written to FLAC and MP3 only; on Android, songs are identified from their details, not by fingerprint; MPRIS needs a session bus on a socket path; AutoMix assumes steady 4/4 music; battery use has not been measured on a real device.
