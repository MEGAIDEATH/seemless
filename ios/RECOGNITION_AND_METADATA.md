# Song recognition and online information (iOS 1.2.2)

This document describes **Identify Song** (ShazamKit), the online sources Seemless can ask for
information, how their answers are combined, and what is and is not verified.

## Identify Song

Where: the Search tab's toolbar (**Identify Song**), the Identify Song widget, the Control Center
control (iOS 18), and the "Identify a song with Seemless" Shortcut. The widget, control and Shortcut
only **open the screen**; listening starts only when the user taps **Listen**.

Flow:

1. **Permission.** The first time, Seemless explains why it needs the microphone before iOS asks.
   If the user declines, the screen says how to allow it in Settings; nothing else happens.
2. **Listening.** Up to 15 seconds, with a pulsing animation and a Cancel button. Seemless's own
   playback is paused while listening and resumed afterwards. The audio session switches to recording
   only for this time and goes back to playback.
3. **Matching.** Apple's ShazamKit (`SHSession`, Shazam catalog) turns the microphone input into a
   signature and matches it. Seemless never sends audio anywhere itself.
4. **Result.** Title, artist, album, artwork (shown from Apple's URL, not stored), genres, ISRC and
   an Apple Music link when Shazam provides them. Actions: open the song in the library when it is
   already there, apply information to that song, open in Apple Music, or dismiss.
5. **History.** Results are kept in **Recognised Songs** (clock button on the Identify Song screen) and in backups. Recognising the
   same song again within 10 minutes reuses the existing entry instead of adding a duplicate.

What Seemless never does: record or store audio, save unrelated environmental sound, listen in the
background or continuously, or add an unplayable "song" for music the user does not own. A
recognised song that is not in the library stays a recognition entry; it is never shown as playable.

Seemless does not use, imitate or scrape any unofficial Shazam service, and does not attempt to work
around Shazam's authentication or service rules.

### ShazamKit and SideStore — limitation

Matching against the Shazam catalog requires the **ShazamKit App Service** to be enabled for the app's
App ID in Apple's developer portal. Apps installed with SideStore or AltStore are signed with the
user's own (usually free) Apple ID under an App ID created by the signing tool, which cannot enable
App Services. On such installations ShazamKit is expected to fail (typically error 202, "check that
you have enabled the ShazamKit App Service", `SHError.matchAttemptFailed`); Seemless then explains that
Shazam could not be reached or did not accept this app, and that recognition needs an internet
connection and a build signed with an Apple ID that has the ShazamKit service enabled (which a
SideStore build may not have).

**Verification status:** the recognition flow (permission, listening state machine, cancellation,
duplicate handling, linking, failure messages) is covered by app tests with a simulated matcher.
**ShazamKit itself has not been verified against the real Shazam service** — not on the Simulator
(no microphone input in CI) and not on a physical iPhone. Recognition must not be described as working
until it has been tested on a device signed with ShazamKit enabled.

## Online information

Off by default: **Settings › Discovery › Online Information**. When it is off, nothing below is ever
contacted. When on, only artist names, song titles, album titles and ISRCs are sent — never audio,
lyrics, files, or listening history.

| Source | Used for | Rules Seemless follows |
|---|---|---|
| **MusicBrainz** (`musicbrainz.org/ws/2`) | recording lookup by ISRC, recording search, artist search, artist details (type, area, life span, members, links), release groups (discography), genres/tags | Identifying `User-Agent` (`Seemless/<version> ( https://github.com/MEGAIDEATH/seemless )`); at most **1 request per second** (1.1 s spacing); responses cached; **503 / 429** retried with growing back-off, honouring `Retry-After`; stale cache used when offline |
| **Apple iTunes Search API** (`itunes.apple.com/search`) | album, year, genre and artwork for a recognised song | Artwork is **displayed** from Apple's URL with the result and is not saved into the library or files; results link back to Apple |
| **Wikidata → Wikipedia** (REST summary) | artist biography | Reached through the Wikidata sitelink from MusicBrainz; the text is shown with **"From Wikipedia, CC BY-SA"** and a link to the article |
| **Metadata Fetcher** (Apify Actor `brunofin/apple-itunes-media-fetcher`) | songs, albums and artists in the Apple catalogue | Only with the user's own Apify token; see *Metadata Fetcher* below |
| Last.fm | — | Not used for metadata in 1.2.2 (only for scrobbling, as before) |

All responses go to an on-device cache (`Caches/Seemless/Metadata`, keyed by SHA-256 of the URL), so
repeated views work offline and do not repeat requests.

## Metadata Fetcher

Looks songs, albums and artists up in the Apple catalogue by running the Apify Actor
`brunofin/apple-itunes-media-fetcher`. Opened from a song's or album's menu, Song Info, an artist's
About menu, a recognition result, or (when recognition fails) **Search by Title Instead**.

### Setting it up

There is no server. By the user's decision (2026-12-27) each iPhone uses the **user's own Apify token**:

1. In the Apify Console, *Settings › API & Integrations › Create a new token*, turn on **Limit token
   permissions**. Under *Resource-specific permissions* add the Actor
   `brunofin/apple-itunes-media-fetcher` with **Run**. Choose **Restricted access** as the permission
   mode and turn on **Allow this token to access default run storages** (without it the results cannot be
   read). Such a token can do nothing else in the account if it is ever lost.
2. In Seemless: *Settings › Metadata Fetcher*, paste the token, **Save Token**.

The token is kept in the iPhone's Keychain (this device only, after the first unlock). It is not in the
IPA, the repository, library files, backups or diagnostics; it is sent only to `api.apify.com`, in the
`Authorization` header, never in an address, and redirects are refused. *Remove Token* deletes it.

The Apify connection used by Claude during development is unrelated and is not part of the app.

### What a search does

- `CatalogueSource` is the boundary the app uses; `MetadataFetcherClient` is its only implementation.
  A server of the user's own could replace it without changes to the screens. **No other service is
  asked instead** when the Actor cannot be used: the reason is shown. (The older direct iTunes lookup
  for recognised songs still exists and is labelled "Apple iTunes", not "Metadata Fetcher".)
- Request: `POST …/run-sync-get-dataset-items` with the search term, store country and result limit.
  Nothing else is sent.
- Limits: at most 50 results per search, 45 s run time, 1024 MB, a charge limit of 0.02 USD per run
  (the Actor is free as of December 2026; platform usage counts against the account), one search at a
  time, **100 searches a day** per iPhone (`fetcher-usage.json`).
- Results are cached for 30 days in `Caches/Seemless/Catalogue` (at most 30 MB); an older result is used
  when Apify cannot be reached.
- Failures have their own messages: token rejected, missing permission, usage limit reached, too many
  requests, time-out, offline, Actor unavailable, run failed. Only "too many requests" is retried, once;
  a run that may have started is never repeated by itself.

### What the Actor returns (three test runs, 2026-12-27, store US)

| Search | Result |
|---|---|
| Song | title, artist, album, ids, track/disc numbers and counts, length, release date, genre, explicit flag, artwork up to 100 px (larger sizes by changing the address), Apple Music links |
| Album | title, artist, ids, track count, release date, genre, explicit flag, artwork, links. No disc count |
| Artist | **Does not work.** The Actor asks Apple for `entity=artist`, which Apple refuses (HTTP 400), and still reports success with the error as its only item |

Consequences: an item with an `error` and no data is treated as a failed run and not cached; an artist is
found **through an album search**, taking name, id, Apple Music page and usual genre from the album
entries. The catalogue has no artist pictures or biographies: the biography comes from Wikipedia. When the article
has a freely licensed picture on Wikimedia Commons, its address and licence page are stored with the
profile (not displayed yet; meant for the artist page). Record label, composer,
ISRC and copyright are not returned (copyright is shown if the Actor ever does). Runs took about 4 s and
0.005 compute units each. Prices and audio previews are ignored.

### Reviewing and saving

The chosen song entry is compared with MusicBrainz (`ReconciledMetadata.reconcile(… catalogue:)`). Every
field shows the current value, the new one and its source; **Sources differ** lets the user pick another
source's value. Fields the user edited are never ticked beforehand. For an album, album artist, genre and
year apply to all its songs, track and disc numbers to the songs that were found; song titles and artists
are not touched.

Saving also keeps the catalogue ids, release date, explicit flag and Apple Music links with the song
(`Track.catalogue`, optional, in the library and backups). Pictures are only displayed, not saved: Apple's
terms do not allow using them as library artwork.

## Combining answers (reconciliation)

`ReconciledMetadata.reconcile` takes, for each field (title, artist, album, album artist, year,
genre, ISRC, track number), every candidate value with its source, and decides:

1. **Agreement first:** a value given by more sources wins.
2. **Then source preference** for that field (e.g. Shazam for title/artist, the entry picked in the
   Metadata Fetcher, else MusicBrainz, for album and year).
3. Fields where sources disagree are marked as **conflicts** and shown as such.
4. A field with only one weak source is marked **uncertain**.

Applying information to a library song (`MetadataApplication`):

- The user sees every proposed change next to the current value and ticks what to apply.
- Fields the user **edited by hand** are unticked by default and never overwritten silently.
- Each applied field records its **provenance** (`provenance["album"] = "MusicBrainz"`, …) in the
  library, so it is visible later where a value came from. Provenance is included in backups.

## Artist profiles

Artist pages have an **About** section: biography (Wikipedia), type and area, active years, genres
(from MusicBrainz tag votes), members and former members, official links, discography (release
groups), and similar artists **from the user's own library** (shared genres). Profiles are cached on
the device (`artist-info.json`, included in backups) with **Download**, **Refresh** and **Clear**
per artist and **Clear Artist Information** in Settings. Downloads (Settings › Artist
Information), all needing Online Information:

- **Download Artist Information Automatically** (off by default): an artist whose page is opened, and,
  with **When a New Artist Appears**, artists added to the library after the option was turned on. The
  existing library is never downloaded by itself (up to 1.2.2, 25 artists per session were).
- **Download All Artist Information**: started by the user after a confirmation with the number of
  artists and an estimate (about 4 s each). Shows progress, can be cancelled, skips artists that are
  cached or were not found in the last 30 days, stops after three failures in a row, waits while the
  iPhone is hot.
- One artist: Download/Refresh on the artist's page. Only this asks the Metadata Fetcher too, because
  each question uses the user's Apify allowance.

Artist information has no editable fields; songs, tags and the artist an album is listed under are never
changed by these downloads. They run apart from playback, one at a time.
 A profile whose search result
was ambiguous is marked "may be a different artist".

## Artist photos and album descriptions

- Artist page photo: the picture of the artist's own Wikipedia article, only when it is on Wikimedia
  Commons (free licences) and the MusicBrainz match is not loose. Downloaded once with Online
  Information on, scaled to 1400 px, kept in Caches, credited with a link to its Commons page.
  Without one, the page uses the artist's album artwork as a blurred backdrop, never as a "photo".
- Album description: MusicBrainz release groups of the artist (known from the artist's profile) →
  exact title match → its Wikidata link → the Wikipedia summary. No match or no article: no
  description. Same User-Agent, rate limits and 30-day cache as the other MusicBrainz and Wikipedia
  requests; only the artist's MusicBrainz identifier and the release group are sent.

## New (recommendations)

Online Discovery (off until turned on) lets the New tab ask Apple's free iTunes Search and Lookup
API for releases and songs. Only artist names and Apple artist identifiers are sent.

Ranking signals, all worked out on the iPhone (`NewMusic.swift`):

| Signal | Effect |
|---|---|
| Listening | each listen counts by how much was heard (a skip subtracts 0.5), halving every 45 days |
| Favourites | +1 per favourite song by the artist |
| Play counts | +0.03 per play, up to 50 plays a song |
| Follow | +2, then ×1.5; a followed artist without songs in the library gets weight 3 |
| Catalogue rank | Apple's order for the artist's songs: 1 / (1 + 0.12 × position) |
| Recency | ×1.2 for songs released in the last two years |
| Genre | ×1.3 when the song's genre is one of the most listened to |

Releases out within 120 days are "New Releases"; 121 to 365 days are "Earlier This Year"; future
dates and albums already in the library are skipped. Songs: at most three per artist and one per
album; versions (live, remix, edit…) of songs already owned or listed are skipped. Answers are
cached three days, artist identifiers 90 days, with at least three seconds between requests.

**Following** (New › Following) shows only what followed artists released, newest first, and marks what came out since the
last visit. Artists without news are named; nothing is made up for them.

## Song information

Read from the file (ID3v2, Vorbis comments, MP4, RIFF), kept with its source (`provenance`), shown in Song Info and
editable: track and disc with totals, all genres, and four separate dates: **original**, release, recording, reissue. The
original date comes from TDOR/TORY, ORIGINALDATE/ORIGINALYEAR or the MP4 original-date atoms. A catalogue's release date never
replaces an original date, and nothing replaces what was entered by hand.

## Metadata of downloaded songs

Downloads take their metadata from Apple's catalogue, checked against the file (DOWNLOADS.md). The file's own tags are
kept in `originalTags`, and Song Info names the source of every field.

## Tests

| Area | Kind | Where |
|---|---|---|
| MusicBrainz parsing, rate limiting, 503 retry, cache, offline stale fallback, User-Agent | Core (recorded responses via a fake HTTP client) | `DiscoveryTests.swift` (`OnlineSourceTests`) |
| Reconciliation, conflicts, provenance, manual edits protected | Core | `DiscoveryTests.swift` |
| Recognition flow with a simulated matcher (denied, explanation, link without duplicates, no match, network failure, cancel) | App (Simulator) | `RecognitionAppTests.swift` |
| Metadata Fetcher: parsing of the recorded Actor results, request, cache, limits, errors, matching, album numbers, new-artist rule | Core | `MetadataFetcherTests.swift` |
| Artist downloads (new, all, cancel, stop), saving a reviewed song, permission | App (Simulator) | `MetadataFetcherAppTests.swift` |
| Metadata Fetcher against Apify from the app | **Not tested** | needs the user's token on an iPhone |
| Real ShazamKit match | **Not tested** | needs a device with the ShazamKit App Service |
| Live MusicBrainz / iTunes / Wikipedia requests | **Not tested automatically** (network) | — |
