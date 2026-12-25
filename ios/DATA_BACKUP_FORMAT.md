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
data/library.json        the library document (schema 3)
data/history.json        listening history (array of listen records)
artwork/<track-id>.img   artwork Seemless holds for a song (JPEG or PNG)
audio/<file name>        only when "Include audio files" was on
```

## manifest.json

| Field | Meaning |
|---|---|
| `format` | always `"seemless-backup"` |
| `formatVersion` | `1`. A backup with a higher number is refused with "made by a newer Seemless". |
| `appVersion`, `platform` | the Seemless that made it, e.g. `"1.2.1"`, `"iOS"` |
| `createdAt` | ISO 8601 |
| `schemaVersion` | library schema of `data/library.json` (3). Older schemas are migrated on restore; newer are refused. |
| `sections` | what the backup holds: `library songs metadata loops playlists smartPlaylists analyses achievements settings history artwork` (+ `audio`) |
| `files[]` | every entry except the manifest: `path`, `size` (bytes), `sha256` (hex), `kind` (`library`, `history`, `artwork`, `audio`) |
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

## What is never included

- **Sign-ins.** Last.fm and ListenBrainz credentials are kept only in the iOS Keychain and never written
  to a backup. After restoring, sign in again in Settings › Last.fm & ListenBrainz.
- **Pending scrobbles** (they belong to the account and device that queued them).
- **Music-folder access.** Folder entries are kept (name, path, options), but the security-scoped
  bookmark is removed: iOS only honours it on the device that made it. After restoring, open
  Settings › Music Folders and choose each folder again; its songs (and their loops and history)
  become playable again.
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
