# Widgets, Live Activity, controls and Shortcuts (iOS 1.2.2)

## What there is

| Widget | Sizes | Shows | Interaction |
|---|---|---|---|
| Now Playing | small, medium, large; Lock Screen rectangular, circular, inline | artwork, title, artist, loop state, progress | play/pause, next (and previous on medium/large); tap opens Now Playing |
| Recently Played | small, medium, large | latest songs | tap a song to play it |
| Favourite Playlists | small, medium, large | hearted playlists with song counts | tap to play |
| Favourite Songs | medium, large | latest favourites | Play button (all favourites) |
| Smart Mix | small, medium | today's For You mix | Play button; tap opens the mix |
| Loop | small | playing song's loop state | turn loop playback on/off |
| Loop Statistics | small, medium | minutes looped and passes this week, saved loops, top loop | tap opens Loops |
| Discovery | small, medium | last identified song, artists new to you | tap opens For You |
| Listening Statistics | small, medium | minutes today/this week, top artist, last 7 days chart | tap opens Recap |
| Identify Song | small, Lock Screen circular | shortcut | **opens** Identify Song; never starts the microphone |

Also:

- **Live Activity / Dynamic Island** for the playing song (Settings › Widgets › Live Activity, **off by
  default** because iOS already shows playback controls on the Lock Screen). Play/pause button.
- **Control Center controls** (iOS 18+): Play or Pause, Identify Song (opens the screen only).
- **App Shortcuts / Siri** (iOS 17+): Play or pause, Play my favourites, Play my daily mix, Toggle
  loop, Identify a song (opens the screen only).

Widgets need **iOS 17** (the extension's minimum); the app itself still runs on iOS 16, where no
widgets appear.

## How data reaches widgets

- The app writes one JSON snapshot (`widgets.json`) and small JPEG artwork thumbnails into the
  **App Group** container `group.io.github.megaideath.seemless` (folder `Widgets/`). Widgets only read.
- The snapshot is rebuilt 1 second after something widgets show changes (song, play/pause, loop,
  library, playlists, loops, history, settings, For You), and when the app goes to the background.
- Only the widget kinds whose content changed are asked to reload
  (`WidgetCenter.reloadTimelines(ofKind:)`); the snapshot comparison ignores the playback position
  moving on normally.
- Playback progress is drawn by the system from a start time (`ProgressView(timerInterval:)`), so it
  advances without any refresh while a song plays; it is still while paused or looping.
- Buttons use `AudioPlaybackIntent`, which iOS runs in the **app's** process (launching it in the
  background if needed); the widget extension never plays audio.
- Thumbnails no longer referenced are deleted. No credentials, history records or file paths are
  written to the shared container — only titles, artists, counts and thumbnails.

## Limitations (please read)

- **Widgets do not refresh continuously.** iOS decides when a requested reload happens and limits how
  often; a widget can show a state that is minutes old, especially when the app is not running.
- Timelines use the `.never` policy: nothing is refreshed on a schedule. Statistics such as "minutes
  today" update when the app writes a new snapshot, not at midnight.
- **App Group under SideStore/AltStore.** The IPA carries an ad-hoc signature only so the App Group
  entitlement is visible to the signing tool. If the tool renames the group, Seemless also looks for
  identifiers listed in `ALTAppGroups` in Info.plist. If the installation ends up without a working App
  Group, **Settings › Widgets › Widget data** says "Not available" and widgets show "Open Seemless to
  set up widgets". **Not verified on a device.**
- **Free Apple IDs:** a widget extension is a second App ID. Free accounts can register only a few App
  IDs per week (SideStore shows the current limit); installing Seemless with its widgets uses two.
- Interactive buttons, Live Activities and controls depend on the system running the intent in the
  app; this has **not been verified on a physical device**.
- Simulator test builds are unsigned, so the App Group is unavailable there; widget data logic is tested
  with a temporary folder instead.

## Tests

| What | Kind |
|---|---|
| Snapshot contents: favourites order, playlist artwork, links, now playing | App (Simulator) `WidgetTests.swift` |
| Listening and loop statistics in the user's calendar, week boundary | App (Simulator) |
| Reload decisions (position drift ignored, seek and pause reload only playback widgets) | App (Simulator) |
| Shared file round trip, missing App Group handled | App (Simulator) |
| Identify command only navigates | App (Simulator) |
| Widget extension builds and is embedded in the IPA | CI (IPA verification step) |
| Widgets on a Home Screen, Lock Screen, Dynamic Island, Control Center | **Not tested** (needs a device) |
