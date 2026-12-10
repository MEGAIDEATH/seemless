# Changelog

All released versions. Full comparisons between versions are in `RELEASE_HISTORY.md`.

## [1.2.1] - 2026-12-10

### Changed
- Smart Loop uses the Seemless 1.0 loop detector again (algorithm version 4, the same detector as version 1): best-scoring seamless section first. Songs analysed by 1.2.0 are analysed again; saved loops are kept.

### Removed
- The infinity progress indicator; the normal progress bar shows the loop while it repeats (Android and desktop).

## [1.2.0] - 2026-12-10

### Changed
- Smart Loop rebuilt (algorithm 3): the longest loop that repeats seamlessly is recommended first, with no minimum share of the song; up to three candidates with length, compatibility and confidence; thorough search on request. Loops from 1.1 are kept and keep playing.
- Song modes: Smart Loop, repeat the whole song, normal; "Play this song once".
- Library order Playlists, Artists, Albums, Songs; Favorite Songs is a built-in playlist.
- Home screen: "Library" with Playlists, Artists, Albums and Songs (chosen and ordered with "…" › Edit), then Recently Added albums and playlists.

### Added
- Release archive and history (`release-archive/`, `RELEASE_HISTORY.md`, `release-history.bat`).
- Infinity progress indicator while looping, loop settings beside the Smart Loop button, automatic-detection switch; desktop library loop scan.
- AutoMix: beat-matched transitions between songs (tempo, downbeats, key, sections; WSOLA time-stretch; equal-power fades; bass exchange), crossfade fallback, same-album gapless, preview and per-transition opt-out.
- Album gain and ReplayGain tags.
- Favourite artists and albums with a "Favourites only" filter.
- Metadata editor with Undo; FLAC and MP3 tag writing after confirmation; identification via MusicBrainz and (desktop) AcoustID.
- Statistics dashboard; achievement medal grid with sharing.
- Themes, artwork accent colour, visualizer styles.
- Linux MPRIS; Windows background media keys.

## [1.1.0] - 2026-12-08

### Restored
- 1.0 section loops (A→B), loop editor and library scanning.

### Added
- Windows and Linux apps (MSI, portable ZIP, AppImage, Flatpak).
- ALAC decoding on every platform.
- Volume normalisation with target loudness and per-song correction.
- Equalizer, gapless playback, visualizer.
- Unloopable songs, loopable-only shuffle, loop export/import, Next while looping lets the song finish.
- Smart playlists, favourites, ratings, dislikes, duplicate finder.
- Recaps, listening calendar, recap card, achievements.
- Last.fm and ListenBrainz scrobbling.
- Launch-page setting, desktop mini player, close-to-tray setting, new icon.

### Removed
- 2.0's whole-song transitions.

### Fixed
- Rescans reset per-song marks; one album's songs shared one cover; Settings and library search kept old state.

## [2.0.0] - 2026-12-08

### Added
- Whole-song repetition: the ending blends into the song's own introduction.
- Transition analysis with tempo, beats, downbeats, key and rendered verification; transition editor.

### Removed
- Section loop detection and playback (saved loops kept as legacy data).

### Fixed
- AAC decodes were not repeatable (platform DRC and normalisation turned off).
- Library now follows MediaStore changes live.

## [1.0.0] - 2026-12-07

### Added
- First release for Android: section loop engine, loop editor, loop memory, library loop scan, lyrics, library, artwork, shuffle, statistics, playlists, Android Auto.
