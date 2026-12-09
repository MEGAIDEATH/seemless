# Seemless 1.2.0

Seemless 1.2.0 rebuilds Smart Loop around one rule: a loop must repeat at least 70 % of the song. It adds AutoMix for transitions between songs, and a set of library, statistics and appearance features.

## Updating

- Installs over 1.1.0 (same signing key, versionCode 4). Loops saved in 1.1.0 are kept; songs analysed by 1.1.0 are marked for reanalysis, and a saved loop shorter than 70 % of its song is kept but not played.
- 1.0.0 and 2.0.0 were signed with a test key: uninstall them first (see the 1.1.0 notes).

## Smart Loop

- New loop engine: loops of at least 70 % of the song's length (trailing silence excluded), never shorter; "No suitable long loop found" otherwise, with an optional thorough search.
- Up to three candidates, each with start, end, length, share of the song, compatibility, confidence and an explanation.
- Song modes: Smart Loop, repeat the whole song, normal, and "Play this song once".
- Loop settings behind the gear next to the Smart Loop button; an infinity indicator while a loop repeats; automatic detection can be switched off without losing saved loops.
- Library scan reports how many songs have a long loop (desktop scan added).

## AutoMix (new, off by default)

- Tempo, beats, downbeats, key and sections are measured once per song and kept.
- Mixes start on an 8-bar phrase in the outgoing song's outro; its tempo is adjusted by up to 6 % with the pitch unchanged so the beats line up; equal-power fades; the basslines are exchanged in the middle.
- Same-album songs in order stay gapless; songs without a steady beat or too far apart in tempo get a crossfade; "No transition" keeps every song as it is.
- Preview the next transition, or skip it for one song.

## Also new

- Album gain and ReplayGain tags.
- Library order Playlists, Artists, Albums, Songs; built-in Favorite Songs playlist; favourite artists and albums with a "Favourites only" filter.
- Metadata editor: in Seemless's library, or written into FLAC and MP3 files after you confirm (the original is kept for Undo). Identify a song with MusicBrainz, and on Windows and Linux with AcoustID fingerprints (needs Chromaprint's `fpcalc` and your AcoustID key). No audio is uploaded.
- Statistics dashboard with colourful charts, from one day to all time or a custom range.
- Achievements as a grid of medals, grey until unlocked; share or save an unlocked one as an image. Smaller artwork in recaps.
- Themes: OLED Black, Midnight, Deep Violet, Aurora, Warm Paper, Graphite, Ocean, Dark Emerald, Rose Dusk, custom; accent from the playing song's artwork.
- Visualizer styles: bars, spectrum, waveform, circular, ambient.
- Linux: MPRIS media controls. Windows: media keys in the background.

## Known limitations

See *Known limitations* in the README. In short: Seemless is stricter than PyMusicLooper and rejects some loops it accepts; AutoMix assumes steady 4/4 music; Windows media overlay (SMTC) is not supported; tags are written for FLAC and MP3 only; Android identifies songs by their details, not by fingerprint; battery use has not been measured on a physical phone.
