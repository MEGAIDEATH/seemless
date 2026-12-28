# Download Manager

Browses Apple Music's catalogue, downloads full songs that their rights holders offer for download, checks them
against the catalogue, turns them into AAC with complete tags and adds them to the library. **Most chart and major-label songs are not offered by any
authorized source, so they are shown as "Unavailable for download" with a link to Apple Music.**
Seemless never substitutes a preview, a cover version or a similar recording.

## The way of a song

1. A Download button (New: charts, search, songs and releases; release details; Followed Artists; album page and album
   menus; artist page; song menus) opens `DownloadSheet` with the choices for a song, an album or an artist.
2. `DownloadLookup` reads the songs through `AppleMusicCatalogService` and asks the sources for
   the artist's downloadable files. Sources get **the artist's name only**; comparing happens on the iPhone.
3. `DownloadPlan` shows albums, songs, available files, what is in the library or queue already, songs on
   several releases (taken once), what is unavailable, size and free storage. Nothing starts before the
   Download button; more than 50 songs or 1 GB asks once more.
4. `DownloadQueueManager` runs the queue: three songs at a time, two connections per server, iOS's background
   session, so transfers go on while the app is suspended. A suspended app cannot start the next song, so iOS is
   handed up to 20 songs when the app leaves the screen and up to 100 once it is gone (iOS may put off what it gets
   from an app that is gone already). Back on the screen, songs iOS has not begun return to the queue.
5. `AACDownloadService` makes AAC of what is not AAC; `MusicFileImporter` checks and tags the file and moves it into
   the library under the download's own id.

An artist's songs are never queued without the review: it shows how many songs, how many of them can be downloaded and
the size first. Choices: song: at once; album: Download Entire Album, Choose Tracks; artist: all songs, all albums
(with switches for EPs, singles and compilations) or chosen releases, grouped by kind.

## The catalogue (`SeemlessCore/AppleMusic`)

| Service | What it does |
|---|---|
| `AppleMusicCatalogService` | the door to the others; one cache and one speed limit for all of them |
| `AppleMusicSearchService`, `…TrackService`, `…AlbumService`, `…ArtistService` | Apple's public Search and Lookup API: no key, no token |
| `ArtistDiscographyService` | all releases of an artist by kind: albums, EPs, singles, compilations |
| `AppleMusicChartService` | Apple's public "most played" feeds |
| `MusicMetadataResolver` | what Apple's public API leaves out: ISRC, first release date, writers, producers, label, UPC, from MusicBrainz (one request a second). Label and UPC only when the same edition was found |

Apple allows about 20 requests a minute and answers with at most 200 rows; answers are kept, and a list that Apple cut
says so.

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

## The reference projects

Their code was read for ideas. **No code of theirs or of their dependencies is in Seemless.**

| Project | Licence | What it does | Outcome |
|---|---|---|---|
| [Apple Music Scraper](https://github.com/omkarcloud/apple-music-scraper) | MIT (Python) | reads Apple's web player with a token taken from the page; audio only as 30-second previews | model for the catalogue services (search, songs, albums, discographies, charts), written anew in Swift. The token is not taken: public API instead. No audio to be had |
| [Antra](https://github.com/antraverse/Antra) | Elastic License 2.0 | matches catalogue songs with files of streaming services | architecture read, no code copied. Its audio sources (Tidal, Qobuz, Amazon, Deezer, YouTube Music…) are not authorized and not used |
| Gharmonize | GPL-3.0-only (Node, Electron); bundles FFmpeg (GPL/LGPL), MKVToolNix (GPL-2.0), yt-dlp (Unlicense) | metadata from streaming services, audio from YouTube | audio path not authorized; GPL code cannot go into a proprietary app. Idea kept: score candidates by title, artist and length (Seemless is stricter: a mismatch is a no) |
| Ultimate Media Downloader | MIT; the linked repository is a website, the tool uses yt-dlp | downloads from streaming sites | same objection; idea kept: queue with separate active, waiting, done and failed lists |

## When is a file the right recording?

`TrackMatchingService`; when in doubt the answer is no.

- **Title**: the same name. Every addition in brackets or after a dash must match exactly (Live, Remix,
  Acoustic, Radio Edit, Sped Up, Clean…). Only guests, "Original Mix", "Album Version",
  "Explicit" and "Bonus Track" are ignored. A remaster is not the original, and the other way round.
- **Explicit or clean**: when both sides say, they must agree.
- **Artist**: the same lead artist.
- **Length**: at most 3 s apart; 1.5 s when the album differs. Unknown in the catalogue: refused.
- **ISRC**: when both sides have one, it must be the same.
- Among confirmed files: ISRC, the right album, the artist's own file before a copy converted by the
  source, then AAC of 180 kbit/s or more (no second encoding), then lossless before lossy.

After the transfer: size and CRC-32 (where the source gives them), the **real type from the file's
first bytes**, protected files refused, decoding at the start, in the middle and just before the end, and the
decoded length against the catalogue (this is what catches previews and wrong recordings).

## AAC

Every download ends as AAC in an `.m4a`. AAC that comes from the source is kept bit for bit (raw ADTS is only put into
an M4A). FLAC, ALAC, WAV, AIFF, MP3 and Ogg Vorbis are encoded once with Apple's encoder at 256 kbit/s, or the most it
offers for mono and low sample rates; more than 48 kHz becomes 44.1 or 48 kHz. The result is read again: codec,
profile, bitrate and length must be right. "Converted from" stays with the song, so a former MP3 is recognisable:
converting it cannot give back what the MP3 lost. The original transfer is not kept. A lossless file that was
made from a lossy one by the person who published it cannot be recognised.

## Import

Files are checked in `Downloads/Incoming` and moved into the library only when everything passed. The
download's id becomes the song's id and file name, so nothing is overwritten and an import that was cut off is
finished or repeated without a second copy. Title, artist, album, numbers, genre and original release date
come from the catalogue (`provenance` names the source per field; the file's own tags stay in `originalTags`,
the full release date in `catalogue.releaseDate`, the credits in `catalogue.credits`). `MP4TagWriter` puts all of it
into the file too: names, numbers and totals, genre, composer, label, copyright, explicit mark, Apple's identifiers,
first and current release date as separate tags, ISRC, UPC, writers, producers, source, licence and cover. Song Info
shows them. Artwork: embedded, else the release's picture from the download source, else the Cover Art Archive.
Apple's artwork is shown while downloading but not stored.

A song whose ISRC is in the library already is not imported a second time.

## Interruptions

| What happens | What Seemless does |
|---|---|
| Pause, lost connection | goes on where it stopped **if the server supports it** (byte ranges and a version mark); otherwise says that it starts over |
| Lost connection, busy server | tries again after 5 s, 30 s and 2 min, then lists the song as failed |
| Expired address | sources give a lasting address, only that is stored; a refused continuation begins again there |
| App ended | the queue is on disk; iOS goes on with running transfers, finished files are imported at the next start, also one whose import was cut off. A file during whose import the app ended twice is listed as failed. Swiping the app away stops transfers (iOS rule) until it is opened again |
| Completed list cleared, song deleted | `DownloadHistory` (`history.json`, the last 1,000 songs) still lists it, and can fetch it again from the same file |
| Pause All | everything stops; resuming, retrying or asking for one song starts that one, the others stay paused |
| Storage | checked before each song; 300 MB always stay free |
| Wrong, damaged or protected file | refused with the reason; never repeated by itself |

## A list of songs
`DownloadRequest(list:named:)` asks for many songs known by name (an imported playlist, `DISCOVERY.md`). The sources are asked first;
Apple's catalogue only fills in songs a source may have. Without a length from either, a song is not matched.

## Tests

- `DownloadTests` (core): matching, versions, lengths, ISRC, file types, both sources with prepared answers, plan,
  duplicates, a 2,000-song discography, queue, retries, recovery, metadata.
- `AppleMusicTests`, `MP4Tests` (core): catalogue, discographies, charts, credits with prepared answers; reading and
  writing MP4 files.
- `LiveSourceTests` (core, only with `SEEMLESS_LIVE=1`; CI job "Download sources (live)"): the **real** services
  and real downloads. The job never fails the build, because a service may be down.
- `DownloadAppTests` (Simulator, real HTTP from a server inside the test): import with metadata and artwork,
  playing right after it, AAC from six formats, the sound compared with the original, hi-res files, credits, refusals, storage, broken connection, pause and resume, server without
  ranges, expired address, restart, handing over to iOS and taking back, answering iOS after a wake-up, addresses
  that cannot be used, iOS's background session, playback while songs arrive.
- iOS refuses its background download service to an app without a signature (the first Mac run showed this). The
  manager then goes on inside the app until the next start, says so in Downloads and in Diagnostics, and downloads
  pause while the app is suspended. CI runs the background test a second time with an ad-hoc signature, where the service is required.
  Whether a SideStore-signed app gets the service has to be checked on an iPhone.
- UI tests `testDownloadingAnAlbumFromNew`, `testDownloadChoicesOnTheArtistPage` (answers built into the app
  behind `-uiTestDownloads`).
- Not possible in the Simulator: how iOS treats transfers with the screen off, on mobile data and after hours.
