# Widgets, Live Activity, controls and Shortcuts (iOS 1.2.2)

## What there is

| Widget | Sizes | Shows | Interaction |
|---|---|---|---|
| Now Playing | small, medium, large; Lock Screen rectangular, circular, inline | artwork, title, artist, loop state, progress | play/pause, next (and previous on medium/large); tap opens Now Playing |
| Artwork | small, large | only the cover of the chosen album or playlist | hold › Edit Widget to choose; tap opens its page |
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
- **App Shortcuts / Siri** (iOS 17+): Play, Pause, Turn On Battery Saver, Turn Off Battery Saver, Play my favourites, Play my daily mix, Toggle
  loop, Identify a song (opens the screen only).

Widgets need **iOS 17** (the extension's minimum); the app itself still runs on iOS 16, where no
widgets appear.

## How data reaches widgets

- The app writes one JSON snapshot (`widgets.json`) and small JPEG artwork thumbnails into the
  **App Group** container `group.io.github.megaideath.seemless` (folder `Widgets/`). Widgets only read.
- The snapshot is rebuilt 1 second after something widgets show changes (song, play/pause, loop,
  library, playlists, loops, history, settings, For You), and when the app goes to the background.
- The **Artwork** widget has its own folder `Widgets/Covers/`: the list of albums and playlists (`covers.json`), a 360-pixel cover of each
  (made while Seemless is open, at most 1,500), and a 1,080-pixel one for those on the Home Screen (`WidgetCoverBridge`).
- Only the widget kinds whose content changed are asked to reload
  (`WidgetCenter.reloadTimelines(ofKind:)`); the snapshot comparison ignores the playback position
  moving on normally.
- Playback progress is drawn by the system from a start time (`ProgressView(timerInterval:)`), so it
  advances without any refresh while a song plays; it is still while paused or looping.
- Buttons use `AudioPlaybackIntent`, which iOS runs in the **app's** process (launching it in the
  background if needed); the widget extension never plays audio.
- Thumbnails no longer referenced are deleted. No credentials, history records or file paths are
  written to the shared container — only titles, artists, counts and thumbnails.

## Empty frames (fixed after 1.2.2, still to be confirmed on the iPhone)

Found by reading the code and reports from other sideloaded apps; it could not be reproduced here, because the
simulator builds have no App Group.

1. **The extension did not find the renamed App Group.** Signing tools write the new name (`ALTAppGroups`) to
   the app's Info.plist, not always to the extension's. The app then wrote its data to one place while widgets
   looked in another. `AppGroup` now looks, on both sides and in the same order, in the app's Info.plist, the
   extension's, and the provisioning profiles, and uses the first group iOS grants.
2. **Lock Screen sizes had no layout for "no data".** The message was a two-line stack, which an inline widget
   does not draw at all and a circular one has no room for. Each size now has its own message.
3. **Artwork on a tinted Home Screen** was painted as one plain block. It now keeps its colours (iOS 18+).
4. **Data could be unreadable just after a restart**, and the timeline never asked again. Files are now readable
   while the iPhone is locked (after the first unlock), and a widget without data tries again after 15 minutes.

The views are in `WidgetShared/WidgetViews.swift`, and `WidgetRenderingTests` draws all 25 combinations of widget
and size in five states and fails if one is blank. The extension notes when it last read the data; Diagnostics
shows it, so an installation where widgets cannot reach the data can be recognised.

## Limitations (please read)

- **Widgets do not refresh continuously.** iOS decides when a requested reload happens and limits how
  often; a widget can show a state that is minutes old, especially when the app is not running.
- A timeline names one later moment: the end of the playing song, or just after midnight (when "minutes
  today" starts again), or 15 minutes later when the data could not be read. iOS may be late.
- **App Group under SideStore/AltStore.** The IPA carries an ad-hoc signature only so the App Group
  entitlement is visible to the signing tool, which then renames the group (it appends the team id). See
  "Empty frames" below. If an installation ends up without a working App Group, widgets say so, and
  Settings › About › Diagnostics › Widgets shows "Not available". **Not verified on a device.**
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
| Finding a renamed App Group; no widget is ever blank | App (Simulator) `WidgetRenderingTests.swift` |
| Identify command only navigates | App (Simulator) |
| Widget extension builds and is embedded in the IPA | CI (IPA verification step) |
| Widgets on a Home Screen, Lock Screen, Dynamic Island, Control Center | **Not tested** (needs a device) |
