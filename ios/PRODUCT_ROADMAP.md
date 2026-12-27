# Seemless for iOS — product roadmap

Seemless is a **personal music player for music you own**, built around one idea the others do not
have: seamless loops of the parts of songs you love. It is not a streaming service and does not try to
become one. Everything here is judged against that.

## Who it is for

1. **Loopers** — people who replay a favourite section (a chorus, a drop, a solo) and want it to
   repeat without a click or a gap, for minutes or hours: studying, working, gaming, practising.
2. **Collectors** — people with their own library (rips, purchases, Bandcamp, archives) who want a
   fast, good-looking player that respects their files and metadata.
3. **Listeners who want to be understood** — people who like recaps, statistics and suggestions, but
   do not want their listening uploaded to get them.

## What users need (and what 1.2.2 does about it)

| Need | Evidence / reasoning | 1.2.2 |
|---|---|---|
| Lists must be fully usable while music plays | Reported bug: the mini-player covered the last row | Fixed in the layout architecture, UI-tested on small and large simulators |
| Artwork must match the song | Reported bug: artwork stuck on automatic track changes | Fixed (request generations), regression tests |
| Find favourite playlists quickly | Playlist count grows; songs/albums/artists already had favourites | Playlist hearts, filter, widgets, Shortcuts |
| "What is this song?" while out | Common reason people open a second app | Identify Song (ShazamKit), linked to the library, no duplicates |
| Know more about artists in the library | Album/artist pages were lists only | Artist profiles from MusicBrainz/Wikipedia, cached offline |
| "Play me something good" without thinking | Users with large libraries play the same 50 songs | Local For You mixes, explainable names, daily mix |
| Not every song should loop | Loop UI on ambient/podcast-like tracks is noise | Global switch, per-song "Never Loop", availability statuses |
| A player that feels personal | Theme feedback; Now Playing looked generic | Cosmic theme, artwork-derived backgrounds, artwork motion |
| Glanceable control outside the app | Every competing player has widgets | Widgets, Lock Screen, Live Activity, controls, Shortcuts |
| Collaborations sorted sensibly | Albums by "A & B" created a separate artist | Primary-artist grouping without blind splitting |

## Principles

- **Local first.** Recommendations, statistics and recaps are computed on the iPhone. Online lookups are
  opt-in, minimal (names, titles, ISRCs) and cached.
- **Never lose data.** Every new field has a default and migration; old backups stay restorable; nothing
  the user made (loops, edits, favourites) is deleted by a feature switch.
- **Honest UI.** If something cannot work in an installation (ShazamKit without its App Service, widgets
  without an App Group), the app says so instead of failing silently.
- **Accessible and calm by default.** Every animation has a still equivalent for Reduce Motion and Low
  Power Mode; nothing animates off screen.

## Roadmap

### Now (overhaul release candidate)

The overhaul (playback stability, diagnostics, widgets, Metadata Fetcher, AutoMix 2, Home / New /
Account, artist and album pages, Now Playing, playlist sharing) is implemented and tested in CI.
Before it is released:

1. **Physical-device verification** on the iPhone 12 Pro Max: an hour or more of playback (heat,
   memory, crashes, battery), widgets and App Group under SideStore, the Metadata Fetcher with a real
   token, Beat Pulse and Aurora Flow, playlist sharing between the two iPhones by AirDrop. See
   `IOS_MIGRATION_REPORT.md` §12.
2. Fixes from that testing; then the version number and the release.

### Next (after the overhaul)

2. **Loop sharing** — export a loop as a small file other Seemless users can apply to their own copy
   (no audio), building on the existing cross-platform loop archive.
3. **Sleep timer and "loop for N minutes"** — the most requested companion to long loops.
4. **For You feedback** — "more like this / less like this" on mix songs, stored locally and used
   as weights.

### Later

- **CarPlay** (needs Apple's CarPlay audio entitlement).
- **Synced-lyrics editor** (tap to time lines) for the user's own `.lrc`.
- **Smart transitions between loops** — move from one saved loop to another at a musical boundary.
- **iPad layout** with a persistent sidebar.
- **Optional, explicit sync** between the user's own devices (iCloud Drive file), never a Seemless
  server.

### Not planned (non-goals)

- Streaming catalogues, buying music, or showing music the user does not own as playable.
- Uploading listening history for recommendations.
- Unofficial recognition or metadata services, or working around any service's rules.
- Social feeds.

## How we decide

A feature goes on the roadmap when it serves one of the three groups above, keeps data local by
default, and can be verified (an automated test, plus a device check for anything hardware- or
entitlement-dependent). Items move to "done" only after that verification, recorded in
`FEATURE_PARITY.md`.
