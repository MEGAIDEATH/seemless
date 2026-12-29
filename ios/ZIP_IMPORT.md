# Songs from ZIP files, and Receive from Computer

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

Library › menu › Receive from Computer shows an address and a 6-digit code. A browser on the same Wi-Fi opens the address
and sends ZIP files, songs or folders. No Windows program is needed, so there is nothing to install, sign or update.

- `ReceiverConnection` (core) is the HTTP part, without networking; `ComputerReceiver` (app) is the listener
  (port 8080, then 8090, then any); `ReceiverPage` is the page.
- Everything but the page needs the code, in a header other websites cannot send. Ten wrong codes lock it until New Code.
- It listens only while its page is open and Seemless is in front, never over mobile data. The connection is plain HTTP inside
  the user's own network: someone on the same network could read what is sent.
- Accepting connections needs no Local Network permission (Apple TN3179).
- Files are written to the temporary folder and removed after the import; the computer has the originals.

## Tests

Core `SongArchiveTests`, `ReceiverTests` (fixtures: `scripts/make_song_zips.py`); app `ZipImportAppTests` (import, second import,
refusals, a ZIP sent over a real connection). The page was tried in Chromium on Linux against the core's `ReceiverConnection`.
Not tried on a physical iPhone.
