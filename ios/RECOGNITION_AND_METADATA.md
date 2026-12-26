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
| Last.fm | — | Not used for metadata in 1.2.2 (only for scrobbling, as before) |

All responses go to an on-device cache (`Caches/Seemless/Metadata`, keyed by SHA-256 of the URL), so
repeated views work offline and do not repeat requests.

## Combining answers (reconciliation)

`ReconciledMetadata.reconcile` takes, for each field (title, artist, album, album artist, year,
genre, ISRC, track number), every candidate value with its source, and decides:

1. **Agreement first:** a value given by more sources wins.
2. **Then source preference** for that field (e.g. Shazam for title/artist, MusicBrainz for album
   and year, iTunes for genre).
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
per artist and **Clear Artist Information** in Settings. Optional automatic downloads (off by
default) fetch at most 25 artists per session at the MusicBrainz rate. A profile whose search result
was ambiguous is marked "may be a different artist".

## Tests

| Area | Kind | Where |
|---|---|---|
| MusicBrainz parsing, rate limiting, 503 retry, cache, offline stale fallback, User-Agent | Core (recorded responses via a fake HTTP client) | `DiscoveryTests.swift` (`OnlineSourceTests`) |
| Reconciliation, conflicts, provenance, manual edits protected | Core | `DiscoveryTests.swift` |
| Recognition flow with a simulated matcher (denied, explanation, link without duplicates, no match, network failure, cancel) | App (Simulator) | `RecognitionAppTests.swift` |
| Real ShazamKit match | **Not tested** | needs a device with the ShazamKit App Service |
| Live MusicBrainz / iTunes / Wikipedia requests | **Not tested automatically** (network) | — |
