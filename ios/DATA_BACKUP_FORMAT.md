# Seemless backup format (iOS, format version 1)

A Seemless backup is one ZIP file, made in **Settings › Your Data › Backup & Restore** and saved in
Files › On My iPhone › Seemless › Backups (`Seemless Backup YYYY-MM-DD HHMM.zip`, or `… with audio.zip`).

## Archive

- Standard ZIP, entries **stored** (not compressed: audio is already compressed), UTF-8 names.
- ZIP64 records are written when an entry or the archive passes 4 GiB, or there are more than 65,535
  entries, so backups with large audio libraries open in Files, macOS Archive Utility and `unzip`.
- Entries are streamed from and to disk; neither making nor restoring a backup loads it into memory.

```
manifest.json
data/library.json        the library document (schema 4 from 1.2.2; 3 in 1.2.1)
data/history.json        listening history (array of listen records)
data/artist-info.json    cached artist profiles (1.2.2+, only when there are any)
data/statistics.json     readable summaries: all time, years, months, artists, albums, milestones with progress
                         (for people and other programs; not read when restoring)
profile/photo.jpg        the profile picture, if there is one
artwork/<id>.img         artwork of a song, or the picture chosen for a playlist (JPEG or PNG)
audio/<file name>        only when "Include audio files" was on
```

## manifest.json

| Field | Meaning |
|---|---|
| `format` | always `"seemless-backup"` |
| `formatVersion` | `1`. A backup with a higher number is refused with "made by a newer Seemless". |
| `appVersion`, `platform` | the Seemless that made it, e.g. `"1.2.1"`, `"iOS"` |
| `createdAt` | ISO 8601 |
| `schemaVersion` | library schema of `data/library.json` (4 from 1.2.2). Older schemas are migrated on restore; newer are refused. |
| `sections` | what the backup holds: `library songs metadata loops playlists smartPlaylists analyses achievements settings history artwork` (+ `audio`), and from 1.2.2 `playlistFavorites recognitions mixPreferences` (+ `artistInfo`) |
| `files[]` | every entry except the manifest: `path`, `size` (bytes), `sha256` (hex), `kind` (`library`, `history`, `artwork`, `audio`, `artistInfo`) |
| `media` | counts: `tracks`, `audioIncluded`, `audioFiles`, `audioBytes`, `artworkFiles`, `loops`, `playlists`, `historyRecords` |
| `excluded` | plain-language list of what is deliberately not in the backup |

## What is included

`data/library.json` is Seemless's own library document, so everything in it comes back exactly:
songs and their information (including edits made in Seemless only, and which fields those are),
favourites with their dates, ratings, play/skip counts, dislikes, "unloopable" marks, chosen loops,
user lyrics, manual gain, loudness and AutoMix analyses, saved loops (with repetition counts and last
use), playlists, smart playlists, loop-detection results, achievements, the Library home layout, and
every setting — theme, accent mode and colour, sort order per section, album/artist favourite filters,
EQ, normalisation, AutoMix, shuffle, visualizer, history and service switches.

Added in 1.2.2 (schema 4), all inside `data/library.json` unless noted:

| Data | Where | Notes |
|---|---|---|
| Playlist favourites | `playlists[].favoritedAt` | nil = not a favourite; merge keeps a favourite from either side |
| Playlist favourite filter | `settings.playlistFilterFavorites` | |
| Loop features switch, "Never Loop This Song" | `settings.loopFeaturesEnabled`, `tracks[].unloopable` | turning loop features off never deletes saved loops |
| Primary artist ("Listed Under") and field provenance | `tracks[].primaryArtist`, `tracks[].provenance` | provenance maps a field name to the source that supplied it |
| Recognised songs | `recognitions[]` | title, artist, album, genres, ISRC, Apple Music id/URL, artwork URL, date, linked library song; no audio |
| For You choices | `mixPreferences` | enabled, excluded songs/artists, per-mix custom name, removed mixes, refresh counts, last contents and name |
| Appearance | `settings.theme` (`cosmic`), `cosmicStarfield`, `artworkAnimation`, `nowPlayingBackground`, `liveActivity` | |
| Online information switches | `settings.onlineMetadata`, `settings.artistInfoAutoDownload`, `settings.artistInfoForNewArtists` | the first two off by default; the third only counts when the second is on |
| Catalogue details of a song | `tracks[].catalogue` | optional; Apple catalogue ids, release date, explicit flag, links, source. Older versions ignore it |
| Where a downloaded song came from | `tracks[].download` | optional; source, item, page, licence, ISRC, date. Older versions ignore it |
| Artist profiles | `data/artist-info.json` | a cache; restoring merges it, keeping the newer profile per artist |

Older backups (schema 1–3) restore unchanged: every new field has a default (no favourite
playlists, loop features on, no recognitions, default mix choices). A 1.2.2 backup restored by 1.2.1 is
refused as "newer schema", so nothing is half-read.

Added after 1.2.2, all optional (older versions ignore them, older backups restore without them):

| Data | Where |
|---|---|
| Playlist description and picture | `playlists[].details`, `playlists[].artworkId` + `artwork/<id>.img` |
| Several genres, original/release/recording/reissue dates, track and disc totals | `tracks[]` |
| Rotation, finished Replays | `rotation`, `replays` |
| When the history was cleared | `historyClearedAt` |
| Which iPhone recorded a listen (sync) | `device` in `data/history.json` |
| Milestones | `achievements` (the old key is kept) |

## Exported profiles

Account › Export My Seemless Profile writes the same file under the name `Seemless Profile …zip`. With a password it becomes
a `.seemlessprofile` file: the ZIP encrypted with AES-256-GCM in 1 MiB parts, key from the password by
PBKDF2-HMAC-SHA256 (600,000 rounds, random salt). Changed, reordered or cut-off parts are detected. The password is
not stored; without it the file is lost. Importing asks for it and then shows the usual preview (merge, or replace
with confirmation).

## What is never included

- **Sign-ins.** Last.fm and ListenBrainz credentials are kept only in the iOS Keychain and never written
  to a backup. After restoring, sign in again in Settings › Last.fm & ListenBrainz.
- **Pending scrobbles** (they belong to the account and device that queued them).
- **API credentials or tokens of any kind.** Online information sources need none; scrobbling
  credentials stay in the Keychain.
- **The Apify token** (iPhone Keychain only) and the Metadata Fetcher's saved results and daily count.
- **The online-response cache** (`Caches/Seemless/Metadata`) and widget data (`widgets.json` in the App
  Group): both are rebuilt automatically.
- **Music-folder access.** Folder entries are kept (name, path, options), but the security-scoped
  bookmark is removed: iOS only honours it on the device that made it. After restoring, open
  Settings › Music Folders and choose each folder again; its songs (and their loops and history)
  become playable again.
- **The download queue** and unfinished downloads. Downloaded songs are ordinary songs of the library.
- **The playback queue and position.**
- **Audio of songs played from music folders** — they stay in their folders.

## Restoring

1. **Check.** The backup is copied locally, then the manifest is read and the format version, library
   schema and every file's size and SHA-256 are checked (plus each entry's CRC-32 while reading). If
   anything does not match, nothing is changed and the reason is shown.
2. **Choose.** The summary shows when and by which version the backup was made and what it holds.
   - **Merge** (default): everything already in this library stays. Songs from the backup are added;
     a song already here (same id, or the same audio by content hash) is kept once, with the higher
     play/skip counts, favourites and ratings from either side, and the backup's edits only where this
     copy has none. Loops, playlists, history and analyses are added and pointed at the kept song.
     Settings stay unless "Also restore settings and appearance" is on.
   - **Replace**: the library becomes exactly the backup's. The screen says how many songs here would
     be removed (with Seemless's own copies of their files) and asks for confirmation. Songs in music
     folders are never deleted from their folders.
3. **Stage.** The needed audio and artwork are extracted into a staging folder and checked against
   the manifest again.
4. **Switch.** The files are moved in, the new library document and history are written and read back.
   The previous documents are kept (`library-before-restore.json`, `history-before-restore.json`) until
   that succeeds; on any failure they are put back and the app says the previous library was restored.

Songs whose audio is in neither the backup nor this iPhone are kept (with their loops and history) and
shown as missing until the file is imported again. Nothing is discarded silently.

## Other exports in Files

Settings › Your Data › Export to Files writes, for use in other apps: saved loops (the cross-platform
Seemless loop archive, same as Android/desktop) to `SavedLoops`, playlists as M3U8 to `Playlists`, song
information as JSON to `Metadata`, lyrics as `.lrc`/`.txt` to `Lyrics`, and album artwork to `Artwork`.
These are not backups; use Backup & Restore to move Seemless itself.

## Shared files (`.seemless`)

See SHARING.md. They use the matching rules at the end of this page.

## Playlist packages of earlier builds (`.seemlessplaylist`, format `seemless-playlist`, version 1)

Still read, no longer written. Made by **Share Playlist…** to move one playlist to another iPhone with AirDrop,
Files or any share target; opened by tapping the file, or with Playlists › + › Import Playlist….
A ZIP (stored entries, ZIP64 when large) with the exported type `io.github.megaideath.seemless.playlist`:

| Entry | Content |
|---|---|
| `playlist.json` | the manifest (below), ISO-8601 dates in whole seconds |
| `artwork/<n>.img` | the songs' artwork as stored in the library, once per album |
| `audio/<nnn>.<ext>` | only in packages **with audio**: the song files, unchanged, numbered in playlist order |
| `README.txt` | a short description |

Manifest: `format` ("seemless-playlist"), `version` (1), `exportedAt`, `appVersion`, `includesAudio`,
`playlist` (`name`, `description` (null: playlists have none yet), `createdAt`, `cover` (an artwork
entry)), and `tracks`, each with `position` (1-based order), `title`, `artist`, `album`,
`albumArtist`, `trackNumber`, `discNumber`, `year`, `genre`, `durationMs`, `format`, `fileSize`,
`contentHash` (the `FileIdentity.quickHash` fingerprint also used by loop archives),
`catalogueTrackId`, `catalogueAlbumId`, `appleMusicURL` (from saved Metadata Fetcher results),
`artwork` and `audio` (entry names). Unknown keys are ignored; a newer `version` is refused with a
message asking to update Seemless.

Import matches each song in the receiving library, best evidence first: the same fingerprint; the same
file size, title and length (±1 s); the same title and artist with length ±3 s (same album preferred);
the same title and artist. Songs not found are listed (with an Apple Music link when known) and left
out of the playlist until their music is imported, after which they are put in place in order. From a
package with audio, the missing songs can be added: they are copied into the library as new files
(never over an existing file); nothing is deleted. Nothing is uploaded anywhere.
