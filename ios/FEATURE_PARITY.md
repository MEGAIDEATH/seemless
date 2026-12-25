# Feature parity: Android 1.2.1 → iOS

"Tested" means an automated test ran and passed in CI (`.github/workflows/ios.yml`): core tests on
Linux and macOS, app tests on the iOS Simulator. Nothing here was tested on a physical iPhone.

| Feature | Android Status | iOS Status | Test Status | Notes |
|---|---|---|---|---|
| Automatic loop detection (1.0 detector, v4) | Implemented | Implemented (line-by-line Swift port) | Tested: identical loops and scores to the Kotlin detector on 4 fixtures (`LoopDetectionParityTests`) | Same thresholds: loops ≥ 8 s, score ≥ 55 %, top 3, diversity rule. No 70 % rule (not in 1.2.1). |
| Thorough search | Implemented | Implemented | Tested | Finer coarse grid (0.1 s). |
| Candidate ranking and explanation | Implemented | Implemented | Tested (ranking, musical alignment) | |
| Preview a candidate | Implemented | Implemented | Not tested automatically (UI) | Plays 4 s before B and repeats the loop. |
| Select a candidate | Implemented | Implemented | Resolver tested | Saved as a "detected" loop and chosen for the song. |
| Manual loop editor (waveform, drag A/B) | Implemented | Implemented | Waveform builder tested; UI not tested automatically | 44-pt handles, ±1 ms…±1 s nudges, A/B from playhead, zero-crossing snap, preview, save / replace / reset. |
| Seamless loop playback (dual decoder + adaptive crossfade) | Implemented | Implemented (port of `LoopRenderer`) | Tested: sample-exact cuts, crossfade gains, no drift over 200 loops, no seam step above the music's own | Rendered ahead of time on a producer thread; no timer-based seeking. |
| Real engine looping (AVAudioEngine) | n/a (AudioTrack) | Implemented | Tested offline through the real engine graph: 3 min of looping, 0 dropouts, seams no louder than the music | `EngineAudioTests`. |
| Correlation-adaptive crossfade | Implemented | Implemented | Tested (constant power for every correlation) | Configurable: automatic or 0–200 ms. |
| Loop on / off, intro once | Implemented | Implemented | Renderer tested | Turning the loop off plays to the real end (tested). |
| Saved loops (several per song, names, dates) | Implemented | Implemented | Tested (persistence, restart) | Loops keep the song's title when the song is removed. |
| Missing / deleted file handling | Implemented | Implemented | Tested | Reported, never played; loops kept. |
| Library import | MediaStore scan | Document picker import (files copied into the app) | Tested (FLAC, MP3, AAC, Ogg; bad file rejected) | iOS has no shared music folder; see report. |
| Search, sort, albums, artists | Implemented | Implemented | Not tested automatically (UI) | |
| Recently played | Implemented | Implemented | Tested (store) | |
| Codecs: FLAC, WAV, AIFF, ALAC | Implemented | Implemented (Core Audio) | Tested: bit-exact against the WAV, sample-exact seeking | |
| Codecs: MP3, AAC/M4A | Implemented | Implemented (Core Audio) | Tested: length, consistent seeking | |
| Codec: Ogg Vorbis | Implemented | Implemented (stb_vorbis 1.25) | Tested: full decode, sample-exact seeking, same loop as WAV within 30 ms | iOS has no Vorbis decoder. |
| Codecs: Ogg Opus, APE, WMA, DSD | Some via FFmpeg (desktop) | Not supported | Rejected with a message at import | |
| Tags and artwork | Implemented | Implemented (AVFoundation + own FLAC/Vorbis reader) | Tested (FLAC tags, MP3/AAC titles) | |
| Embedded lyrics | Implemented (+ .lrc files, optional online lookup) | Embedded lyrics only | Tested (M4A lyrics read at import) | No sidecar .lrc or online lookup. |
| Background playback | Implemented | Implemented (UIBackgroundModes audio) | Not testable on the Simulator in CI | Needs a device check. |
| Lock screen / Control Center | Implemented | Implemented (MPNowPlayingInfoCenter, remote commands) | Not tested automatically | Play, pause, next, previous, scrubbing. |
| Interruptions (calls), headphone unplug | Implemented | Implemented (AVAudioSession notifications) | Not tested automatically | Pauses on unplug; resumes after an interruption when iOS allows. |
| Library-wide loop scan | Implemented | Implemented | Not tested automatically | One song at a time in the background. |
| Preferences | Implemented | Implemented (subset relevant to looping) | Persistence tested | |
| Playback history / recently played | Implemented | Recently played | Tested (store) | No statistics. |
| Achievements, statistics, recaps | Implemented | Not implemented | — | Supplementary; left for a later milestone. |
| Metadata editor, song identification | Implemented | Not implemented (display only) | — | |
| AutoMix, ReplayGain/normalization, equalizer | Implemented | Not implemented | — | |
| Scrobbling (Last.fm, ListenBrainz) | Implemented | Not implemented | — | |
| Themes, visualizer | Implemented | Dark theme with the Seemless accent | — | |
| Android Auto / CarPlay | Android Auto implemented | Not implemented | — | CarPlay audio needs an Apple-granted entitlement. |
| Apple Music library (MediaPlayer) | n/a | Not implemented | — | Protected songs can never be read; see report. |
