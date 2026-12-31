# Releases, artist pages, suggestions and Search (28 December 2026)

What the brief of 28 December ("REBUILD ANTRA INSIDE SEEMLESS" and "FINAL CORRECTIONS AND MUSIC DISCOVERY
IMPROVEMENTS") asked for, and how it is built.

## Antra
A desktop program (Go, Wails, Svelte) under the Elastic License 2.0. It was read and used as a reference; no code was copied.
Its flow: link, search or playlist file → list of songs → queue → a source for each song → file → tags, lyrics, loudness → folder.

| Antra | Seemless |
|---|---|
| `catalog`: search, artists, discographies | `AppleMusicCatalogService`; New, Search, Artists Profile |
| `links`: pasted links | `AppleMusicLink`: Apple Music only, several at once |
| `playlistfile`, `export` | `SongList` (core), `SongListImportView`, playlist menu › Export Song List |
| `match`, `enrich` | `TrackMatchingService`, `MusicMetadataResolver` (stricter: a recording must agree in length and version) |
| `queue`, `job`, `history`, `direct`, `freelane` | none: the owner had the download manager and its open sources removed on 29 December 2026 |
| `tag`, `format`, `lyrics`, `loudness` | `TagWriter`, `OnlineLyrics`, the loudness analysis |
| `library`, `locallib`, `orphans` | the Seemless library (`LibraryStore`, `OwnedSongs`) |
| `sidecar` | Settings › Export to Files: playlists, song information, lyrics, covers |
| `autosync` | `ReleaseMonitor` for followed artists; following a playlist is not possible without its private access |

**Left out:** Apple's private web token and other services' private interfaces; sign-in through captured cookies; the sources that are
not authorized (`direct`, `freelane`); naming templates, `.cue`/`.nfo` and FFmpeg (made for folders on a computer); commands
after a download, self-update, network check. **Not built, would need the owner's yes:** podcasts, 30-second previews, the spectrum analyzer.

## Song lists (`SongList`)
Reads CSV/TSV (Exportify and similar, any usual separator), M3U, XSPF, JSON/JSPF; up to 16 MB and 5,000 songs. Library songs are found by
ISRC, else by title, version, artist and length. The others are listed. Importing the file again adds what has arrived to the playlist of the same name.

## Apple Music links (`AppleMusicLinkList`, `AppleMusicLinks`, `LinksView`)
Seemless copies Apple Music addresses instead of opening the app. What the song or release already knows is used; else Apple's public
catalogue is asked (only with Online Discovery on). `LinksView` lists an artist's releases or an album's songs, first those not (completely) in
the library, and gives the addresses as text or as CSV through the share sheet from a temporary file. At most the newest 200 or so releases are listed by Apple.

## The catalogue (`SeemlessCore/AppleMusic`)
`AppleMusicCatalogService` is the door to search, songs, albums, artists, discographies and charts: Apple's public Search and Lookup API and
chart feeds, no key, no token, one cache and one limit (about 20 requests a minute). `Catalogue.shared` in the app. `MusicMetadataResolver` adds ISRC,
writers and label from MusicBrainz.

## Two artist pages (`App/PageRoute.swift`)
| | **Artist Page** (`ArtistPage`) | **Artists Profile** (`ArtistsProfileView`) |
|---|---|---|
| Shows | only the user's own songs and albums | Apple Music: picture, newest release, top songs, discography, similar artists, about |
| Opens from | Library, local search results, a song of the library | New, Following, catalogue search, recommendations, similar artists |
| Finds of New, Following and release monitoring (`CatalogueNews`) | names the newest one on its link to the profile | merges them into its releases and **Latest Songs**, and asks again after six hours |

The origin decides, never whether the artist happens to be in the library. Each page links to the other where it exists.

## Release monitoring
`ReleaseMonitor` (core) decides who is due, what is new, what is told and what may be acquired; `ReleaseMonitorService` (app)
asks. State: `release-monitor.json`.
- Checked when the app becomes active and in a `BGAppRefreshTask` (`io.github.megaideath.seemless.releases`). Each artist at
  most every 12 hours (24 when nothing came out for two years); failures wait longer each time. iOS decides whether and when
  the background task runs.
- The first look only takes stock. New = released since the artist was followed (60 days at most), once for all editions.
- Settings › New Releases: monitor, notify, add to the Apple Music library. All but monitoring are
  off at first; once on, nothing asks again per song. Several releases make one notification.
- A release stays an entry in Following. It never becomes a song of the library.

## Apple Music access (`AppleMusicAccess`, `AppleMusicAPI`)
The official API needs a developer token: from MusicKit (app signed by a **paid** developer account with the MusicKit service;
SideStore with a free account is refused by Apple) or a token of the user's own, kept in the Keychain. Without either, the
public catalogue (iTunes Search/Lookup, chart feeds) is used: releases, songs and charts work; Apple's similar artists,
biographies and adding to the Apple Music library do not.

## Similar artists
In this order, each marked by `SimilarArtist.Basis`: 1. `artists/{id}/view/similar-artists` of the Apple Music API, with paging;
2. ListenBrainz (needs the artist's MusicBrainz identifier) and Last.fm; 3. when those give fewer than ten, artists of the same
genre from Apple's public catalogue (`ofGenre`); 4. artists the user has or follows with the same genre. Both online kinds run with
Online Information **or** Online Discovery. `SimilarArtistsSection` shows artists who are not in the library first, as
picture cards that can play one of their songs as a preview.

## Auto Fix Tags (`TagRepair`, `TagFixService`, `TagFixView`)
Account › Auto Fix Tags. Every song is looked up once: songs with a catalogue number by number, whole albums together, the rest by title and
artist. A song is only changed when title, artist and length clearly match; what the user typed by hand is never changed. `Track.tagsFixedAt` is the
label (kept over a restart, not synced), `tagsUnknownAt` means looked up and not found. The file is rewritten where Seemless can write its format, else the change is in the
library only. `originalTags` allows Put Back. About 20 questions a minute; three failures in a row stop the run for half an hour.

## Animated Artwork (`MotionArtwork`, `VideoPlaylist`, `MotionIndex`, `MotionArtworkService`, `MotionVideo`)
Source: Apple's **public** album and artist pages (`music.apple.com/<country>/album|artist/<id>`), which name the clip they show. No account, no
token; Apple's private web token must not be used. Protected streams are refused. The best H.264/HEVC variant near 900 pixels is joined into
one MP4 (about 5 MB) in `Motion/` beside the library, not in backups. `Motion/index.json` keeps which number belongs to which album or artist, what was
asked and when; every album and artist is searched once, found or not, and the answer is written down at once (user's wish, 2026-12-30); only a lost connection or an answer like 503 leaves it open. Default: off until the user taps Download, Wi-Fi only, 1 GB. Views show the clip over the still
cover, muted, in a loop, and nothing with Reduce Motion, Low Power Mode, Battery Saver or heat. A cover chosen by the user is never covered.
The idea for both features came from an app the owner tried (Erhu, GPL-3.0): no code was copied.

## Playlists by Apple Music (`EditorialPlaylists`, `EditorialPlaylistViews`)
Which playlists: Apple's public feed of most played playlists of the country (those of users, `pl.u-`, are left out). What is in one: the public page its link opens in any browser, for the numbers of the songs and the moving cover; names, lengths and previews then come from the Lookup service. No account and no key of Apple's. Checked live by `LiveSourceTests.testEditorialPlaylists` on every push. If Apple changes the page, the playlist says that it could not be loaded and nothing else is affected. Moving covers are fetched for cards that stay on screen, one at a time, by the network rules of Animated Artwork; the last twenty are kept in the caches.

## Own artwork (`OwnArtwork`, `ClipMaker`, `ArtworkPickButtons`)
The square cover stays where it was (the song's file, the playlist's picture). `OwnArtwork/` beside the library holds what a square cannot: the whole picture, its shape, and a silent MP4 of at most 30 seconds made from a video or a GIF. Own clips are always shown, whether or not Animated Artwork is on. Backups and Sync carry the square cover, not the full picture or the clip.

## Melting artwork (`MeltCanvas`, `MeltHeader`)
One Metal view draws the cover, still or moving: sharp at the top, and below its lower part stretched into streaks that get softer. The shader is compiled at run time from a string, because Xcode 26 needs a separate download for `.metal` files. With Reduce Motion the cover stands still. The player shows the whole cover, floating on a gradient of its average colour (owner, 30 Dec 2026). A mix's planet is drawn live into the same view (`PlanetShader`), one round in 8 seconds; no clip is made. Without Metal, or with the switch off (`melt.pages`), the plain picture is shown. The idea is from rit3zh.dev's article on Apple Music's artwork; the code is our own.

## Previews (`PreviewPlayer`)
Apple's public catalogue gives a 30-second preview for most songs. Playing one **streams** it (AVPlayer); it is never kept. For
the Rotation tempo a preview is fetched to a temporary file, over Wi-Fi only, measured and deleted at once; only the
number is stored. The owner allowed both on 29 Dec 2026.

## Rotation
Rules in `REPLAY.md`. The songs that are not in the library come from `RotationFinder`: once a day, songs of similar artists and of
the same genres from Apple's catalogue, stored in `rotation-found.json`.

## You Might Also Like (`PlaylistSuggestions`, `PlaylistSuggestionService`)
In Add to Playlist: up to 8 of the user's own songs, then up to 4 of the catalogue (marked with a cloud; they can be got or opened,
not added as if they were files). `GenreTaxonomy` says which genres go together. Taking and ignoring is learned in
`playlist-suggestions.json`, on the device only.

## Playlists
Rows are the album page's rows without the number: artwork, title, artist and album, menu, a tap plays. The gap on the
right was the empty space left when the heart and length were removed earlier.

## Search
Tiles: the library's genres with covers from the library; charts and their genres with catalogue covers (Online Discovery).

## Tests
Core: `ReleaseDiscoveryTests`, `PersonalCollectionTests`, `SongListTests`. App: `DiscoveryAppTests` (answers made up by the test). Live:
`LiveSourceTests.testFreeMusicCanBeDownloaded`. UI tests were updated so that they compile but not run for this work, as the owner asked.
Not tried on an iPhone: background checks, notifications, Apple Music connection, the looks.
