# Sharing

Share is in the menus of songs, albums, playlists and Replays, on artist pages, in Recap and in Statistics. Every
share page shows a preview, offers a **picture** or a **Seemless file**, shows the size, and ends in the system's
share sheet. Nothing is uploaded by Seemless.

| What | The file holds | With music |
|---|---|---|
| Song | title, artist, album, numbers, genres, dates, artwork, identifiers, Apple Music link | optional |
| Album | the same for every song, in order | optional |
| Playlist | name, description, picture, order, songs | optional |
| Artist | biography with its source, genres, members, links, releases; the picture if chosen | never |
| Replay | figures and the songs | optional |
| Recap, Statistics | totals, top lists, milestones, records | never |

A file without music says so on both sides: "information only, no music".

## Importing

Opening a `.seemless` file (AirDrop, Files, Messages) or Playlists › + › Import shows what it is, which songs are here
and which are missing. Nothing changes before Import. Then:

- songs that are here are used, never doubled, never overwritten. "Fill in missing song information" only fills
  empty fields, never edited ones;
- missing songs are added when the file has their music, else listed with an Apple Music link. Import Music for Missing
  Songs puts them in place later;
- an artist's information is kept only when there is none yet;
- figures are only shown.

## Format

A ZIP (`SharePackage`, format `seemless-share`, version 1): `share.json`, `artwork/…`, `audio/…`, `README.txt`. Every
file is named in the manifest with its fingerprint. Unknown keys are ignored; a newer version is refused with a
message. `.seemlessplaylist` files from earlier builds are still read. Matching rules: DATA_BACKUP_FORMAT.md.

Tests: `SharePackageTests` (core), `PersonalAppTests` (Simulator), UI tests `testSharePlaylistShowsSizeAndBothMethods` and
`testSharingFromSongAlbumArtistAndStatistics`. AirDrop between iPhones: **not tested**.
