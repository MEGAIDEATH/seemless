# Seemless 1.1.0

Seemless 1.1.0 is built on 1.0.0. Seamless looping works as it did in 1.0: Seemless finds a section of the song (A to B) that repeats so smoothly that the repeat is not heard. You can choose from the top three recommendations or set A and B yourself.

## Updating

- From 1.0.0: every loop you saved or chose is kept and plays exactly as before. Listening history is kept.
- From 2.0.0: section loops are kept. 2.0's whole-song transitions are removed, so those songs can be analysed for loops again.
- This is the first release signed with the Seemless release key. 1.0.0 and 2.0.0 were signed with a test key, so Android will not install 1.1.0 over them: export your loops (1.0.0/2.0.0 › Settings), uninstall, install 1.1.0, then import. Later versions will update in place.
- New app icon.

## New

- Windows (MSI) and Linux (AppImage, Flatpak) apps with the same features as Android.
- Volume normalisation (EBU R128, true-peak safe, never changes files), on by default.
- Export and import of loops: everything, selected songs, an album or a playlist. The same file works on Android, Windows and Linux.
- Apple Lossless (ALAC) playback on every platform, with tags, artwork and lyrics.
- Mark a song as unloopable: it always plays to its end.
- Shuffle loopable: shuffles only songs that have a loop.
- Simpler loop menu: the explanations are behind "Read description".
- Listening Recap: daily, weekly, monthly and yearly views, with permanent yearly archives and a year comparison.
- Achievements.
- Last.fm and ListenBrainz scrobbling (opt-in, works offline and sends later).
- Android Auto: browse the library and play.
- Equalizer with presets, your own presets, preamp and clipping protection (per output on Android).
- Gapless playback.
- Target loudness and a per-song volume correction.
- Smart playlists, favourites, ratings and dislikes.
- Find duplicates (nothing is ever deleted).
- Listening calendar and a shareable recap card.
- Optional visualizer on Now Playing.
- Next while a song loops lets it finish first.
- Desktop: mini player and a setting for closing the window.

## Known limitations

See *Known limitations* in the README. Android Auto was tested with a media-browser client on the emulator, not on a car head unit or the Desktop Head Unit. Scrobbling was tested against a local stand-in for both services, not against real accounts. Battery use has not been measured on a physical phone.
