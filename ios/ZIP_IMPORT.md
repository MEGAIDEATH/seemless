# Songs from ZIP files, Receive from Computer, and where songs are kept

## Opening a ZIP

Import Songs (Home, Library) takes ZIP files beside songs. Opening or sharing a ZIP to Seemless from Files, Mail, Safari
or AirDrop does the same. `SongArchive` looks at what the ZIP is: a Seemless backup still opens Restore, a shared file its
import page, saved loops are pointed to Settings › Import Loops. Everything else is searched for songs, in all folders.

- `ArchiveImportService` unpacks one song at a time straight from the ZIP, so the ZIP is not copied and memory stays small.
- Stored and compressed (Deflate) entries, ZIP64, UTF-8 and old Windows names. Each song is checked against its CRC-32, and
  nothing larger than the ZIP declares is written. Entry names are never used as paths.
- A song without artwork gets the picture beside it (`cover`, `folder`, `front`…, or the folder's only picture; also one folder
  up, for "CD 1"). A song without lyrics gets the `.lrc` file of the same name.
- A file that is in the library already, byte for byte (`FileIdentity.quickHash`), is not added again.
- Stop keeps what was added. The page can be hidden; the import goes on and reports at the end.
- The user's ZIP is never deleted. Only the copy iOS made for Seemless (`Documents/Inbox`) is, and only when every song was added.
- Not supported, and said so: passwords, Deflate64 (Windows uses it for single files over 2 GB), ZIPs inside ZIPs, WMA, Opus, APE.

## Receive from Computer

Library › menu › Receive from Computer shows an address. A browser on the same Wi-Fi opens the address
and sends ZIP files, songs or folders. No Windows program is needed, so there is nothing to install, sign or update.

- `ReceiverConnection` (core) is the HTTP part, without networking; `ComputerReceiver` (app) is the listener
  (port 8080, then 8090, then any); `ReceiverPage` is the page.
- No code (the user's decision, 2026-12-29): while the page is open on the iPhone, any device on that network can send songs.
  Other websites open in the computer's browser cannot: a request needs the header `X-Seemless`, which a website may not send
  to another address without permission (never given), and `Host` must be an address, not a name (DNS rebinding).
- It goes on when the iPhone is locked, another app is used or the page is closed. iOS stops an app about half a minute after it is
  left unless it plays audio, so `KeepRunning` plays silence beside other apps' music for as long as songs can arrive. It ends by itself: 90 seconds after the last
  song when the page was closed, ten minutes after it in the background. Closing Seemless in the app switcher ends it at once.
- `ReceivingAttributes` / `ReceivingLiveActivity`: progress on the lock screen and in the Dynamic Island (iOS 16.2 and later; the widget extension
  needs iOS 17). iOS lets an app start it only in front, so it starts with the first file or when Seemless is left.
- Never over mobile data. The connection is plain HTTP inside
  the user's own network: someone on the same network could read what is sent.
- Accepting connections needs no Local Network permission (Apple TN3179).
- Files are written to the temporary folder and removed after the import; the computer has the originals.

## Songs in Files

Every song Seemless keeps is a file in Files › On My iPhone › Seemless › Music, as `Artist/Album/01 Title.m4a` (`MusicShelf`).
It is the only copy: the app plays this file. That covers imported, received, copied and restored songs.

- New files arrive in `Application Support/Seemless/Music` under their identifier and move when the song joins the library
  (`LibraryStore.shelve`). `Track.fileName` with a folder in it is a path in Files; a bare name is still in the old place and
  plays from there. Always use `library.fileURL(track)`.
- Songs of earlier versions move at the first start. Edited artist, album, title or number moves the file at the next start,
  never while music may be playing.
- Artist is the primary artist, else the album artist, else the artist without guests. Characters that Windows refuses are
  replaced. Two songs with one name become `Title (2)`. An existing file is never overwritten.
- Songs renamed or moved inside the Music folder are found again at the next start (size and fingerprint, or name) and put
  back in their place. Deleting a file there leaves the song in the library without music. Deleting a song in Seemless
  deletes its file and folders that became empty.
- Backups keep the names of old (`audio/<id>.m4a`), so older backups and versions work.
- Songs played from the user's own music folders stay where they are.

## Tests

Core `MusicShelfTests`, `SongArchiveTests`, `ReceiverTests` (fixtures: `scripts/make_song_zips.py`); app `ZipImportAppTests` (import, second import, songs in
Files, refusals, a ZIP sent over a real connection). The page was tried in Chromium on Linux against the core's `ReceiverConnection`.
Not tried on a physical iPhone, and that goes for receiving with a locked iPhone in particular.
