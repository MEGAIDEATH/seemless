# Download Manager

Downloads full songs that their rights holders offer for download, checks them against Apple's
catalogue and adds them to the library. **Most chart and major-label songs are not offered by any
authorized source, so they are shown as "Unavailable for download" with a link to Apple Music.**
Seemless never substitutes a preview, a cover version or a similar recording.

## The way of a song

1. A Download button (New: songs and releases; release details; Followed Artists; album page and album
   menus; artist page; song menus) opens `DownloadSheet` with the choices for a song, an album or an artist.
2. `DownloadLookup` reads the songs from Apple's free iTunes Search/Lookup API and asks the sources for
   the artist's downloadable files. Sources get **the artist's name only**; comparing happens on the iPhone.
3. `DownloadPlan` shows albums, songs, available files, what is in the library or queue already, songs on
   several releases (taken once), what is unavailable, size and free storage. Nothing starts before the
   Download button; more than 50 songs or 1 GB asks once more.
4. `DownloadManager` runs the queue: three songs at a time, two connections per server, iOS's background
   session, so transfers go on while the app is suspended. A suspended app cannot start the next song, so iOS is
   handed up to 20 songs when the app leaves the screen and up to 100 once it is gone (iOS may put off what it gets
   from an app that is gone already). Back on the screen, songs iOS has not begun return to the queue.
5. `DownloadImporter` checks each file and moves it into the library under the download's own id.

Some releases (video albums, DJ mixes, a few editions) have no song list in Apple's API (6 of The Weeknd's newest 30 on
2026-12-27). The review names them; at most the newest 200 releases of an artist are listed by the API.

Rules live in the core (`SeemlessCore/Downloads`, tested on Linux), transfers and import in
`Seemless/Services/Downloads`, screens in `Seemless/Features/Downloads`. No desktop program, server or key is
involved, and nothing secret is in the IPA.

## Sources

| Source | What is used | Why it is allowed |
|---|---|---|
| **Audius** (`api.audius.co/v1`) | public songs with downloads turned on and no condition attached, from accounts Audius has verified | the artist turns downloads on per song; the public API gives the file without an account |
| **Internet Archive** (`archive.org`) | releases in the curated `netlabels` and `freemusicarchive` collections that carry a Creative Commons or public-domain licence | published under that licence; the Archive documents its search, metadata and download addresses for programs |

The licence and page of the source are kept with the song (`Track.download`).

Looked at and left out:

| Not used | Reason |
|---|---|
| YouTube (yt-dlp) and any stream ripping | not authorized by the service or the rights holders |
| Apple Music, Spotify, Deezer, Tidal, Qobuz… | protected streams; downloading outside their apps means working around DRM or accounts |
| Jamendo | its API terms rule out apps designed to offer offline access to the content |
| Internet Archive: general uploads | anyone can attach a free licence to music that is not theirs |
| Internet Archive: Live Music Archive | concert recordings, never the recording a catalogue entry describes |

A new source is one type that conforms to `DownloadSource` and is listed in `DownloadServices.shared`.

## The three reference projects

Their code was read for ideas. **No code of theirs or of their dependencies is in Seemless.**

| Project | Licence | What it does | Outcome |
|---|---|---|---|
| Apple Music Scraper | MIT (Python) | reads Apple's web player with a token taken from the page; audio only as 30-second previews | not usable for audio; the token must not be taken. Seemless uses Apple's public lookup API |
| Gharmonize | GPL-3.0-only (Node, Electron); bundles FFmpeg (GPL/LGPL), MKVToolNix (GPL-2.0), yt-dlp (Unlicense) | metadata from streaming services, audio from YouTube | audio path not authorized; GPL code cannot go into a proprietary app. Idea kept: score candidates by title, artist and length (Seemless is stricter: a mismatch is a no) |
| Ultimate Media Downloader | MIT; the linked repository is a website, the tool uses yt-dlp | downloads from streaming sites | same objection; idea kept: queue with separate active, waiting, done and failed lists |

## When is a file the right recording?

`DownloadMatcher`; when in doubt the answer is no.

- **Title**: the same name. Every addition in brackets or after a dash must match exactly (Live, Remix,
  Acoustic, Radio Edit, Sped Up, Clean…). Only guests, remaster notes, "Original Mix", "Album Version",
  "Explicit" and "Bonus Track" are ignored.
- **Artist**: the same lead artist.
- **Length**: at most 3 s apart; 1.5 s when the album differs. Unknown in the catalogue: refused.
- **ISRC**: when both sides have one, it must be the same.
- Among confirmed files: ISRC, the right album, the artist's own file before a copy converted by the
  source, then lossless before lossy.

After the transfer: size and CRC-32 (where the source gives them), the **real type from the file's
first bytes**, protected files refused, decoding at the start, in the middle and just before the end, and the
decoded length against the catalogue (this is what catches previews and wrong recordings).

Formats: FLAC, ALAC, WAV, AIFF, AAC/M4A, MP3, Ogg Vorbis. Files are kept exactly as they came. The
format shown is the codec iOS reports, so AAC in an M4A is never called lossless. A lossless file that was
made from a lossy one by the person who published it cannot be recognised.

## Import

Files are checked in `Downloads/Incoming` and moved into the library only when everything passed. The
download's id becomes the song's id and file name, so nothing is overwritten and an import that was cut off is
finished or repeated without a second copy. Title, artist, album, numbers, genre and original release date
come from the catalogue (`provenance` names the source per field; the file's own tags stay in `originalTags`,
the full release date in `catalogue.releaseDate`). Artwork: embedded, else the release's picture from the
download source. Apple's artwork is shown while downloading but not stored.

## Interruptions

| What happens | What Seemless does |
|---|---|
| Pause, lost connection | goes on where it stopped **if the server supports it** (byte ranges and a version mark); otherwise says that it starts over |
| Lost connection, busy server | tries again after 5 s, 30 s and 2 min, then lists the song as failed |
| Expired address | sources give a lasting address, only that is stored; a refused continuation begins again there |
| App ended | the queue is on disk; iOS goes on with running transfers, finished files are imported at the next start, also one whose import was cut off. A file during whose import the app ended twice is listed as failed. Swiping the app away stops transfers (iOS rule) until it is opened again |
| Pause All | everything stops; resuming, retrying or asking for one song starts that one, the others stay paused |
| Storage | checked before each song; 300 MB always stay free |
| Wrong, damaged or protected file | refused with the reason; never repeated by itself |

## Tests

- `DownloadTests` (core): matching, versions, lengths, ISRC, file types, both sources with prepared answers, plan,
  duplicates, a 2,000-song discography, queue, retries, recovery, metadata.
- `LiveSourceTests` (core, only with `SEEMLESS_LIVE=1`; CI job "Download sources (live)"): the **real** services
  and real downloads. The job never fails the build, because a service may be down.
- `DownloadAppTests` (Simulator, real HTTP from a server inside the test): import with metadata and artwork,
  playing right after it, six formats, refusals, storage, broken connection, pause and resume, server without
  ranges, expired address, restart, handing over to iOS and taking back, answering iOS after a wake-up, addresses
  that cannot be used, iOS's background session, playback while songs arrive.
- iOS refuses its background download service to an app without a signature (the first Mac run showed this). The
  manager then goes on inside the app until the next start, says so in Downloads and in Diagnostics, and downloads
  pause while the app is suspended. CI runs the background test a second time with an ad-hoc signature, where the service is required.
  Whether a SideStore-signed app gets the service has to be checked on an iPhone.
- UI tests `testDownloadingAnAlbumFromNew`, `testDownloadChoicesOnTheArtistPage` (answers built into the app
  behind `-uiTestDownloads`).
- Not possible in the Simulator: how iOS treats transfers with the screen off, on mobile data and after hours.
