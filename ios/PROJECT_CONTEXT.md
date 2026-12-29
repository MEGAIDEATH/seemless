# Seemless — project context for future work

Read this first. It records what has been built, how the repository and CI work, the owner's decisions
and rules, and what is still open — so a new session can continue without re-discovering anything.
Last updated: 27 December 2026 (end of the iOS 1.2.2 work).

---

## 1. The product

**Seemless** is a premium **local** music player (music the user owns — no streaming) whose defining
feature is **seamless section loops**: an internal A→B section of a song (a chorus, a drop) repeating
with no click or gap, detected automatically or set by hand, remembered permanently.

Platforms:
- **Android** (Kotlin) — the reference implementation; released up to **v1.2.1**.
- **Windows and Linux desktop** — released with 1.1.0, 1.2.0 and 1.2.1.
- **iOS** (Swift/SwiftUI, native port) — **1.00** is the current version (the owner restarted the number on 29 December 2026: it follows 1.2.2, and the app file is just `Seemless.ipa`), delivered as an **unsigned IPA
  for SideStore**. It is not on the App Store.

Owner: GitHub user **MEGAIDEATH**. Repository: **`MEGAIDEATH/seemless`**. The owner's primary
device is an **iPhone 12 Pro Max**; they install with **SideStore** and do not use Cyanide.

## 2. Owner's decisions and preferences (keep honouring these)

- Modify the existing repo; never replace it.
- **No unapproved extra features.** If you have ideas, list them separately and ask first.
- **Looping:** the owner wants **1.0-style section loops** (internal A→B). Version 2.0.0 tried
  whole-song repetition and was rejected. 1.2.0's "longest good loop" detector was replaced in
  **1.2.1 by the original 1.0 detector**. The 1.2.0 prompt's **70 % minimum loop rule was rejected**.
  The infinity indicator on the progress bar was removed in 1.2.1.
- **Home screen** (1.2.0): "Library" title with "…" for changes; icon rows Playlists / Artists /
  Albums / Songs; then "Recently Added" (new albums and playlists).
- **Overhaul (27 Dec 2026):** the owner's 26-part brief "Final product overhaul and release
  candidate" is the specification for the current work; its design references are visual targets to
  reproduce, not images to embed. Tabs are Home, New, Library, Search; Loops, Settings, Recap and
  Diagnostics live in Account (avatar on Home); Loops moved there on 29 Dec 2026.
- **Apify token (owner's choice, 27 Dec 2026):** typed in the app by the owner on each iPhone and
  kept in the Keychain; no server, never in the IPA, backups or diagnostics.
- **New** uses Apple's free iTunes Search/Lookup behind the opt-in Online Discovery setting (the paid
  Apify Actor is kept for the Metadata Fetcher).
- **Refinement cycle (27 Dec 2026):** a second long brief (Download Manager, Now Playing, New/Following, artist pages, song
  information, Rotation, Replay, Milestones, Account, sharing, sync, profile export). "Milestones" replaces "Achievements"
  everywhere. The owner asked to build everything and then test it together.
- **AutoMix (owner, 29 Dec 2026):** a rebuilt engine (`LiveMix`, AUTOMIX.md) is tried in a **separate app**, AutoMix Lab
  (`AutoMixLab/`, own target and IPA). The owner then preferred it: see the next point. No AutoMix message in the player.
- **Later on 29 Dec 2026 (owner):** the rebuilt AutoMix (`LiveMix`) replaces the old one in Seemless, also for a repeated song; several
  Rotations and mood/season mixes with their own covers (`SeemlessMix`, `MixCoverArt`, `MixShelf`; REPLAY.md); a saved mix stays a playlist and keeps
  updating (`Playlist.mix`); mixes nobody opens go away; song pictures are not synchronized (SYNC.md); Receive from Computer works in the
  background with a Live Activity (ZIP_IMPORT.md); broken songs (`Track.brokenAt`, `BrokenSongsView`).
- **Rotation (owner, 29 Dec 2026):** similar artists, similar genre and BPM **only**; about half of it songs that are not in the library,
  tracked in Missing Songs. Apple's previews may be played and used to measure BPM.
- **Android (owner, 29 Dec 2026):** when they have an Android phone they will ask for an Android version that is an exact
  copy of the iPhone app. Do not start before they ask.
- App icon: the owner's uploaded infinity/waveform image.
- Prefers short answers with no unnecessary text.
- Wants honest reports: never claim something works without real verification.

## 3. Hard rules (verbatim from the owner's prompts — still in force)

- "Work on `ios/main`. Do not modify the Android `main` branch." / "Never modify the Android main
  branch as part of iOS feature development."
- "Do not force-push or destructively rewrite Git history." "Never force-push. Never rewrite historical
  release tags. Never destroy an earlier release."
- "Never commit passwords, certificates, provisioning profiles, API secrets, tokens, signing keys or
  local credentials." Use Keychain for credentials. No secrets in release assets or test logs.
- "Never fabricate physical-device test results."
- "Do not claim ShazamKit works without actual service verification."
- "Do not claim widgets can refresh continuously."
- "Do not implement an unofficial Shazam scraping service. Do not attempt to bypass Shazam
  authentication or service restrictions."
- "Do not record and store conversations. Do not save unrelated environmental audio. Do not
  continuously listen in the background."
- "Do not upload listening history without explicit consent."
- "Do not display content that the user does not own or cannot access as though it were locally playable."
- "Do not turn Seemless into a generic streaming application."
- "Never transmit audio files or lyrics." "Do not download lyrics from online services without separate
  user approval." "Online artwork retrieval requires permission." "Never automatically delete music."
  "Never overwrite original files without user authorization."
- "Do not bundle components without understanding their licenses."
- Android signing: the keystore is **never** committed. Repo secrets `SEEMLESS_KEYSTORE_BASE64` and
  `SEEMLESS_KEYSTORE_PASSWORD` exist (the owner added them).
- **GitHub Release creation is blocked for the Claude session** (403, and a workaround was refused by
  the safety classifier). Do not work around it. iOS releases `ios-v1.2.1` / `ios-v1.2.2` have **not**
  been created; the owner can create them by hand.

## 4. Repository map

Branches:
- `main` — Android 2.0.0 (withdrawn). The released versions are the tags `v1.0.0 v1.1.0 v1.2.0 v1.2.1 v2.0.0`;
  the newest Android and desktop code (1.2.1) is on `ios/main`.
- **`ios/main`** — all iOS work. Never merge it into `main` without the owner asking.
- Only these two (owner, 29 Dec 2026). A working branch is merged into `ios/main` and then deleted.
- `refs/ci-results/*` — CI writes test logs and build outputs to these refs, which are not branches. The iOS
  results go to **`refs/ci-results/ios`**, those of a working branch to `refs/ci-results/ios-preview`.

Top level (Android/desktop): `app/` (Android app), `loopengine/` (loop engine), `core/`,
`desktop/` (+ `packaging/`), `scripts/`, `release-archive/` (per-version archives +
`release-index.json`), `.github/workflows/` (`android.yml`, `desktop.yml`, `release.yml`,
`archive.yml`, `loop-reference.yml`, `ios.yml`).

iOS (`ios/` on `ios/main`):
```
ios/
  project.yml                    XcodeGen spec (targets below). MARKETING_VERSION 1.00; raise CURRENT_PROJECT_VERSION with each delivery
  Packages/SeemlessCore/         Swift package, platform-independent (tested on Linux too)
    Sources/SeemlessCore/
      Audio/        DSP, decoding helpers, spectrum analyser
      AutoMix/      LiveMix* and SoundRoles = the new engine, used by AutoMix Lab only; AutoMix analysis, planning (TransitionPlanner, see AUTOMIX.md) and rendering
                    (has its own MixPreferences type!). MixPlanner.plan stays as Android parity.
      Discovery/    OnlineSources (MusicBrainz, iTunes Search, Wikipedia, rate limiter, cache),
                    MetadataFetcher (Apify Actor client, limits, matching), ArtistProfile,
                    Recognition (records, reconciliation), MixEngine (For You)
      History/      listen records, recaps, TextKey (history keys; "Various Artists" = placeholder)
      Library/      LibraryIndex, PrimaryArtist resolver
      LoopDetection/ 1.0 loop detector, LoopAvailability
      Lyrics/ Metadata/ Playback/ Scrobble/
      Persistence/  LibraryModels (schema 4, PlayerSettings), LibraryStore, migrations
      Portable/     LibraryBackup (full-backup ZIP), SharePackage (SHARING.md)
      Sync/         SyncEngine (merging), SyncFolder (SYNC.md)
      Visuals/      ArtworkPalette, Starfield, MotionPolicy
    Tests/SeemlessCoreTests/  19 files
  Seemless/                      the app (SwiftUI)
    App/            SeemlessApp (AppModel), RootView (tabs Home/New/Library/Search, mini-player,
                    deep links), UITestSeed
    Core/AudioEngine/
    Features/       Home (HomeView, Top Picks cards), Account (profile, statistics, Settings and
                    Diagnostics entry), Discovery (ForYou, Recognition, ArtistAbout), Player (NowPlaying, Visualizer),
                    Playlists, MusicLibrary, Recap, SavedLoops (incl. LoopAvailabilityView),
                    Search, Settings (incl. Appearance), TrackInfo, LoopEditor, LoopCandidates
    Services/       LibraryModel, PlayerController, ArtworkStore (+ArtworkLoader), RecognitionService,
                    DiscoveryServices (OnlineSources, MixService), ArtistInfoService,
                    MetadataFetcherService (the user's Apify token in the Keychain), WidgetBridge, AppShortcuts, …
    Shared/         Components (themes, ThemedList), Visuals (CosmicSky, backdrops, animation)
  WidgetShared/                  compiled into app AND widget extension:
                    WidgetSnapshot (+WidgetStore, App Group), SeemlessIntents, NowPlayingActivity
  SeemlessWidgets/               WidgetKit extension (iOS 17+): widgets, Live Activity, controls
  AutoMixLab/                    separate app to try the new AutoMix engine
  SeemlessTests/                 app tests (Simulator)
  SeemlessUITests/               UI tests (seeded library via -uiTestSeed)
  *.md                           docs (section 9)
```

## 5. How to build and test (important — no local toolchain)

There is **no Simulator in the Claude workspace**; the app, widgets and UI tests only compile in CI. The
core package can be tested locally in the `swift:5.10-jammy` Docker image (`swift build --build-tests`,
then `swift test --skip-build`; about a minute), and `swiftc -frontend -parse` finds syntax errors in app code.

- Workflow `.github/workflows/ios.yml`, triggered by pushes to `ios/main` and `claude/**` (those publish to `refs/ci-results/ios-preview`; pushes that change only
  `**/*.md` do **not** trigger it; a new push cancels the running one).
  - Job "Core package on Linux": `swift test` with Swift 5.10.
  - Four macOS jobs side by side (since 2026-12-27, on `macos-26-intel`): "Core package on macOS"; "App tests
    and unsigned IPA" (`xcodegen`, `SeemlessTests`, release build, ad-hoc entitlement signing, IPA verification,
    checksums); "UI tests" in three parts (lists, screens, rest; what has not passed runs once more in a
    restarted Simulator, see `scripts/simulator.sh`); "Small and large iPhone"
    (last items reachable).
  - Job "Publish results": collects their logs, screenshots and the IPA into `refs/ci-results/ios`, whatever failed.
    `SUMMARY.txt` names the result of each job.
- With `[compile only]`, `[tests: Target/Class/test …]` in the message also runs just the named tests.
- `[no ui tests]` in the message leaves out the UI tests and the small/large iPhone job; everything else runs, IPA included.
- A commit message with `[compile only]` only compiles the app and its tests on a Mac (and runs the Linux jobs), in its own
  queue; use it to find compile errors, then push without it for the full run.
- Commands:
  - status: `gh run list -b ios/main -L 1 --json databaseId,status,conclusion,headSha`
  - steps: `gh api repos/MEGAIDEATH/seemless/actions/runs/<id>/jobs`
  - re-run a cancelled macOS job: `gh api -X POST repos/MEGAIDEATH/seemless/actions/runs/<id>/rerun-failed-jobs`
  - results: `git fetch origin refs/ci-results/ios && git show FETCH_HEAD:SUMMARY.txt` (also `FAILURES.txt`,
    `app-tests.log`, `app-tests-ui-<part>.log`, `app-tests-background.log`, `app-tests-sizes.log`, `ipa-verify.txt`, `SHA256SUMS.txt`, `screenshots/`, the IPA).
- Repeat only UI parts (and the small and large iPhone), here on an Apple chip Mac, which is several times faster but not always free:
  `gh api -X POST repos/MEGAIDEATH/seemless/actions/workflows/ios.yml/dispatches -f ref=ios/main -f 'inputs[ui_parts]=["lists"]' -f 'inputs[mac]=macos-15'`.
  Partial runs do not publish to `refs/ci-results/ios`.
- The Intel Macs draw the Simulator without a graphics chip. The tests therefore run without the debugger (`project.yml`),
  after the app has been opened once, with time limits; read many elements with one `app.snapshot()`, never one by one.
- One run took 45–75 minutes when the macOS work was a single job. arm64 runners (`macos-latest`) are often
  unavailable and jobs get **cancelled before starting**; that is why the Intel ones are used.
- **Lesson:** read new code carefully before pushing; each compile mistake costs an hour.

Playback rules (stability stage of the overhaul; keep to them):
- Whatever decodes whole files (loop detection, loudness, AutoMix analysis) goes through
  `ResourceGovernor.shared.work` (`BackgroundWorkQueue`): one job at a time, by priority, cancelled when the
  song it is for is no longer current or next, paused when the device is hot. Automatic work waits 2 s.
- With loop features off, or for a song marked Never Loop, nothing is analysed automatically.
- The position is published by `PlayerController.clock` only. Never publish anything on
  `PlayerController` or `LibraryModel` periodically: it redraws every screen.
- Changes made by playback use `LibraryModel.updateFromPlayback`; user edits use `update`. Files are
  written on `saveQueue`; `saveNow()` is for leaving the app, backups and imports.
- The playing song's artwork comes from `PlayerController.artwork` only (`CurrentArtwork` view).
- Record failures with `Diagnostics.shared.log.record(…)`: fixed wording, ids and codes, never names or messages.
- Following songs are opened off the main thread (`PlaybackEngine.prepare`), then handed over with `setNext`.
- Continuous animation asks `MotionEnvironment.policy(…)` for permission and its `frameInterval()`.

Catalogue rules (DISCOVERY.md):
- No download manager and no open music sources: the owner had them removed (29 Dec 2026). No "Open in Apple Music" either; copy the link.
- Apple's public API and feeds only, never the web player's token. `Track.download` stays, so that songs downloaded earlier keep their origin.
- `-uiTestCatalogue` answers the catalogue from inside the app (UI tests only). Results from it are
  never to be reported as results of the real services; those come from the CI job "Catalogue services (live)".

Sync and data rules (SYNC.md):
- Anything new in the library that belongs to the user must get a name in `SyncValues` (or be listed there as local only),
  or it will silently not travel. Never apply a deletion to a song whose music is on this iPhone.
- New listens keep `device == nil`; only listens that came from elsewhere have a device.
- Add imported songs with `LibraryModel.receive`, so a listed song without music gets its file.

Swift rules learned the hard way (Swift 5 language mode):
- Don't put class-level `@MainActor` on services created in the nonisolated `AppModel` init; isolate
  individual methods or use `Task { @MainActor in }`. Same for global helpers called from views.
- Public core structs need explicit `public init`s if the app constructs them.
- Avoid ternaries containing trailing closures, and long chained `filter/map/sorted` with tuple
  comparisons — the type checker times out. Write loops / explicit comparators.
- `SeededShuffleRandom` is not a `RandomNumberGenerator`: use `nextDouble()`.
- `JSONEncoder.seemless` uses ISO-8601 → round dates down to whole seconds to round-trip equal.
- Name clash to remember: AutoMix already has `MixPreferences`; the For You type is
  `ForYouPreferences` (stored as `LibrarySnapshot.mixPreferences`).
- Simulator test builds are unsigned → the App Group is unavailable there; code must handle a nil
  container.

UI-test notes: lazy lists create rows below the screen, so "scroll to end" means scrolling until the
lowest row stops moving; look elements up by identifier again after scrolling; list cells may expose
no identifier/label (use their first static text). Useful identifiers: `miniPlayer`,
`miniPlayer.title`, `artwork` (label "Artwork for X" / "No artwork for X"), `song.<title>`,
`album…`, `playlist.<name>`, `playlistHeart.<name>`, `home.songs/albums/playlists/forYou`,
`recap.statistics`, `recap.milestones`, `account.*`, `share.*`, `import.*`, `sync.*`, `profile.*`, `replay.<id>`, `milestone.<id>`, `search.identify`, `settings.loopFeatures`,
`settings.liveActivity`, `appearance.*`, `nowPlaying.title/more/queue/lyrics`.

## 6. iOS version history

- **iOS 1.2.1** — full feature parity with Android 1.2.1 plus a UX overhaul. Last green CI on commit
  d7bdb8f (core 119/119, app 17/17, UI 9/9). IPA sha256
  `95161c7d6e92d48526f71e8068bdf4fa2ace212005f29b91c0522be7864786ba`. No GitHub release.
- **iOS 1.2.2 "the personalised music experience"** (this work):
  - **Fixed — mini-player covering the last row.** Cause: SwiftUI `safeAreaInset` (and
    `tabViewBottomAccessory` on iOS 26.1) was not inherited by lists inside a `NavigationStack`.
    Fix (in `RootView.swift`): `MiniPlayerSpace` (a UIViewRepresentable probe) finds the
    `UITabBarController`, sets `additionalSafeAreaInsets.bottom` = measured mini-player height on each
    tab's view controller, reports the tab bar's top, and the mini-player is drawn in an overlay just
    above the tab bar; hidden while the keyboard is up. One architecture on every iOS version.
  - **Fixed — artwork not following automatic track changes.** `ArtworkLoader` (in
    `ArtworkStore.swift`) uses a generation counter and drops stale loads; clears the image while a new
    song loads; accessibility label names the song.
  - **Playlist favourites** (`Playlist.favoritedAt`), hearts everywhere, All/Favourite filter.
  - **Identify Song** (ShazamKit, `RecognitionService`): explained permission, 15 s max, pauses own
    playback, history (`recognitions`), links to library songs, no duplicates within 10 min.
  - **Metadata Fetcher** (after 1.2.2): Apify Actor run with the user's own token, typed in on each
    iPhone (their decision, 2026-12-27; no server). Never put a token in the IPA, repo, backups or logs.
    The Actor's artist search is broken: artists are found through album results.
  - **Online information** (opt-in, off by default): MusicBrainz (User-Agent, 1.1 s spacing, cache,
    503/429 retry), iTunes Search (artwork shown, not stored), Wikidata→Wikipedia (CC BY-SA
    attribution). Reconciliation with conflicts, provenance; manual edits never overwritten silently.
  - **Artist profiles** cached in `artist-info.json` (download/refresh/clear, optional auto, max 25 per
    session).
  - **For You** local mixes (`MixEngine`): daily, On Repeat, Rediscover, Discoveries, genre families,
    artist & similar; generated names, stable until contents change; play/shuffle/refresh/save/
    rename/remove/exclude.
  - **Loops:** "Enable Loop Features", "Never Loop This Song", six `LoopAvailability` statuses, Loop
    Availability list in Loop Insights. Saved loops never deleted.
  - **Primary artist** for collaborations (`PrimaryArtist`, "Listed Under" field); compilations under
    "Various Artists".
  - **Visuals:** Cosmic theme + starfield; Now Playing backgrounds (Static, Artwork Gradient, Animated
    Gradient, Nebula, Audio Reactive, Cosmic, Aurora Flow); artwork animation (Off, Subtle, Cinematic,
    Beat Pulse, stored as `audioReactive`); animated GIF/WebP artwork. All stop with Reduce Motion, Low
    Power Mode, off screen; frame rates halve when the device is warm.
  - **Now Playing (overhaul):** one screen with three views sharing background, progress and controls:
    artwork (artwork, title, artist, favourite, More), lyrics (small artwork at the top, sung line
    large) and queue (Shuffle / Repeat / loop / AutoMix pills, Continue Playing, reorder). Bottom row:
    Lyrics, Close, Queue. Shuffle and repeat also flank previous / play / next. Loop controls, AutoMix
    notice, visualiser and format are below the artwork view.
  - **Widgets** (extension `SeemlessWidgets`, iOS 17+, App Group `group.io.github.megaideath.seemless`,
    bundle id `io.github.megaideath.seemless.widgets`): Now Playing (S/M/L + Lock Screen), Recently
    Played, Favourite Playlists, Favourite Songs, Smart Mix, Loop, Loop Statistics, Discovery,
    Listening Statistics, Identify Song. Optional Live Activity (off by default), Control Center
    controls (iOS 18), App Shortcuts. Deep links: `seemless://nowplaying | identify | loops | recap |
    foryou | track/<id> | playlist/<id> | mix/<id>`.
  - **Data:** library **schema 4** (migration 3→4); backups add `playlistFavorites`, `recognitions`,
    `mixPreferences`, `data/artist-info.json`; formatVersion still 1; old backups restore.

App bundle id `io.github.megaideath.seemless`, minimum iOS 16.0, arm64, background audio.

## 7. Current state (27 Dec 2026, overhaul)

- The overhaul (report §9c to §9l) and the refinement cycle (§9m, §9n) are on `ios/main`. Read `refs/ci-results/ios` (SUMMARY.txt,
  FAILURES.txt) for the latest full run before anything else; do not push while a full macOS run is executing.
- Verified on 28 Dec 2026 as listed in report §9n. Nothing from either has been tested on a physical iPhone.

**28 Dec 2026, evening:** release monitoring, Artist Page and Artists Profile as two pages, similar artists, genre-true Rotation, playlist
rows, You Might Also Like, new Search. Read `DISCOVERY.md` first. MusicKit does not work with SideStore's free signing.

## 8. Not verified / outstanding

**Nothing in iOS 1.2.2 has been tested on a physical iPhone.** Outstanding device checks
(also in `IOS_MIGRATION_REPORT.md` §9b):
1. Mini-player and last rows on the iPhone 12 Pro Max in every section (playing/paused, keyboard,
   largest text, several themes).
2. Artwork during gapless/AutoMix transitions and rapid skipping with real music.
3. ShazamKit — needs the **ShazamKit App Service** on the App ID, which SideStore-signed builds normally
   lack (expect `SHError.matchAttemptFailed`, code 202, and the app's explanation). Never verified.
4. Live MusicBrainz / iTunes / Wikipedia requests.
5. Widgets, App Group under SideStore (Settings › Widgets › Widget data), interactive buttons, Live
   Activity, Control Center controls, Shortcuts. Free Apple IDs: the extension is a second App ID.
6. Battery/heat of animated backgrounds and starfield; Low Power Mode and Reduce Motion fallbacks.
7. Animated GIF/WebP artwork from real files (decoding is unit-tested with real tiny files).
8. Upgrade from an installed 1.2.1 library and restore of a 1.2.1 backup on the device.

Other open items: GitHub releases for iOS not created (blocked for Claude); `PRODUCT_ROADMAP.md`
"Next" list (device verification, loop sharing, sleep timer / loop for N minutes, For You feedback) —
these need the owner's approval before building.

## 9. Documentation in `ios/`

| File | What |
|---|---|
| `README.md` | overview, structure, install |
| `BUILD.md` | targets, XcodeGen, building the IPA, SideStore notes |
| `FEATURE_PARITY.md` | feature-by-feature status vs Android, plus the 1.2.2 table |
| `IOS_MIGRATION_REPORT.md` | architecture, decisions, verification by kind (§9b = 1.2.2) |
| `DATA_BACKUP_FORMAT.md` | backup ZIP, manifest, schema 4 additions, what is never exported |
| `RECOGNITION_AND_METADATA.md` | Identify Song, online sources and their rules, reconciliation |
| `ZIP_IMPORT.md` | songs from ZIP files, Receive from Computer (browser over Wi-Fi), songs in Files as Artist/Album (`Track.fileName` may be a path: use `library.fileURL`) |
| `SHARING.md`, `SYNC.md`, `REPLAY.md`, `MILESTONES.md` | the features of the refinement cycle |
| `DISCOVERY.md` | releases, artist pages, Auto Fix Tags, Animated Artwork, catalogue rules |
| `WIDGETS.md` | widgets, Live Activity, controls, Shortcuts, limitations |
| `PRODUCT_ROADMAP.md` | audience, needs, principles, roadmap, non-goals |
| `RELEASE_NOTES.md` | per-version notes (1.2.2 on top) |
| `PROJECT_CONTEXT.md` | this file |

## 10. How to start the next session

1. Clone/fetch `MEGAIDEATH/seemless`, check out `ios/main` (`git fetch origin ios/main`).
2. Read this file, then the doc relevant to the task.
3. Check the latest CI (`gh run list -b ios/main -L 1`) and `refs/ci-results/ios`.
4. Make changes on `ios/main`, commit in small steps, push, wait for CI, read `FAILURES.txt`.
5. Report results separated by kind: core unit, Simulator app/UI, CI build, physical device (only what
   the owner actually tested).
