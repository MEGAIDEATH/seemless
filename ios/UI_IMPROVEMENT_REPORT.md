# Seemless iOS 1.2.1+ — UI audit and fixes

The audit was done by reading the code paths behind each reported problem, then reproducing them in
UI tests (XCUITest, `ios/SeemlessUITests`) on a seeded test library: the app launched with
`-uiTestSeed` starts from generated tones with known tags and plain coloured images marked "TEST".
All results below come from the iOS Simulator in CI. **No real iPhone was used**; see the end.

## Critical bugs

### 1. Choosing a theme, accent or artwork accent sent the user back to Home
- **Screen:** Settings › Appearance (any tab's navigation was lost too).
- **Reproduce:** open an album in Library, go to Settings, pick another theme → the app jumped to
  Library's first screen; the Library tab had lost the album page.
- **Cause:** the root view had `.id(theme.structuralKey)`; the key changed with the theme and accent, so
  SwiftUI threw the whole view tree away and rebuilt it: the tab selection went back to the first tab
  and every NavigationStack to its root. Theme bindings also called `applyLoop()` and
  `applySoundSettings()`, touching the audio engine on every colour change.
- **Fix:** no identity change any more. Every view that draws with the theme observes `ThemeState`, so it
  redraws in place; UIKit windows (tab bar, alerts, sheets) get the new tint and light/dark style
  directly. The selected tab is kept in scene storage. Appearance settings now use bindings that never
  touch the engine. Theme & Accent moved to its own screen.
- **Accent:** four modes — Seemless (the theme's accent), Custom colour (swatches plus the system colour
  picker), Artwork of the playing song, Artwork of the album you're viewing. Artwork colours are a
  weighted average of saturated pixels (not random), computed off the main thread, and lightened or
  darkened until they have at least 3:1 contrast with the background; text on accent-filled controls is
  black or white, whichever reads better. Theme and accent are saved separately.
- **Test:** `testThemeChangeKeepsTabsAndNavigation` (three themes and three accent modes; stays on the
  Theme & Accent screen and the Settings tab; Library still shows the album afterwards),
  `testThemePersistsAcrossLaunches`, core `MigrationTests.testSchema3DecodesOlderData` (old
  "accent from artwork" setting becomes the matching mode).

### 2. Tapping an album opened the first album
- **Screen:** Library home (Recently Added), also affected the habit shelf.
- **Reproduce:** tap the fourth tile in Recently Added → the first album opened.
- **Cause:** the home screen was a `List`; Recently Added was a grid of several `NavigationLink`s inside
  one list row. A List row activates its first link wherever it is tapped.
- **Fix:** the home screen is a `ScrollView` where every tile is its own control. Albums have a stable
  identifier (folded album artist + album title; unknown albums keyed by artist) instead of a
  position; every tile's link carries its own album's identifier. (A first attempt with value-based
  `NavigationLink(value:)` links did not push at all on iOS 26 in the UI tests and was replaced.)
- **Test:** `testEachAlbumOpensItself` (every position, including the fourth, opens its own album),
  `testSameTitleDifferentArtistsAreDifferentAlbums`; core `LibraryIndexTests` (same artist, different
  artists, duplicate titles, missing artwork, duplicate spellings, unknown album, identifiers unchanged
  when the library order changes).

### 3. Uneven album grid spacing
- **Screen:** Albums.
- **Cause:** adaptive grid columns with tiles fixed at 150 pt, so tiles hugged the left of wider columns.
- **Fix:** tiles fill their column; square artwork; 16 pt gaps and margins; two columns on an iPhone in
  portrait, more on wider screens.
- **Test:** `testAlbumGridIsEvenlySpaced` (equal widths, equal side margins, a gap between columns).

### 4. Mini-player covered the last tab button
- **Screen:** every tab while something is playing.
- **Cause:** the mini-player was added as a bottom safe-area inset of each tab's content; with the
  floating tab bar of iOS 26 it could sit over the tab bar.
- **Fix:** on iOS 26.1 and later it is the tab view's bottom accessory (`tabViewBottomAccessory`), the
  system's own place for it, above the tab bar. On earlier iOS it stays in the bottom safe-area inset
  of each tab (Settings included), which sits above the classic tab bar.
- **Test:** `testMiniPlayerLeavesEveryTabReachable` (no overlap with any tab button; every tab can be
  tapped and opens), `testMiniPlayerWithLargestTextSize` (Accessibility XXXL),
  `testMiniPlayerWithKeyboard` (search with the keyboard up). Screenshots are kept in CI.

### 5. Themes only reached part of the app
- **Screens:** every list and form (Songs, Settings, playlists, editors…).
- **Cause:** system lists and forms keep their own black/white backgrounds and grey cards, so with
  Midnight, Ocean, Warm Paper etc. only the accent changed there, while the new grid screens used the
  theme background — the app looked inconsistent.
- **Fix:** every List and Form uses the theme's background (and, in grouped forms, the theme's card
  colour) and redraws when the theme changes. Menu-style pickers now use the accent too (they read the
  older accent-colour setting).
- **Test:** theme screenshots in CI (`theme-*.png`).

### 6. Several buttons in one form row
- **Screens:** Theme & Accent (colour swatches), song and album editors (Photos / Files buttons).
- **Cause:** in a Form row, buttons with the default style all fire on a tap anywhere in the row.
- **Fix:** borderless buttons, each acting alone. The artist page, which put a grid of album links in
  one List row (the same cause as bug 2), is now a scrolling page.

### 7. The search keyboard could close as soon as it opened
- **Screen:** Search.
- **Reproduce:** found by `testMiniPlayerWithKeyboard`, which failed in some runs: tapping the search
  field did not leave it focused.
- **Likely cause:** the results scroll view dismissed the keyboard as soon as any scrolling started;
  focusing the field moves the content (the large title collapses), which can count as scrolling.
- **Fix:** the keyboard is dismissed only when the user drags the results; the test has passed since.
- **Test:** `testMiniPlayerWithKeyboard` (types a query, checks the result and that the mini-player is
  not under the keyboard).

## Screens redesigned
- **Library home:** shortcut rows (editable as before), Recently Played albums (real play dates only),
  Recently Added albums and playlists.
- **Album page (new):** large artwork, title, artist (opens the artist), genre and year, Play and Shuffle,
  songs by disc and track number with number, title, artist when it differs, saved-loop mark,
  favourite button, duration and a menu; song count, total minutes and favourites at the end; album
  menu with play, shuffle, play next, queue, add to playlist, favourite all, edit album info.
- **Artist page (new):** albums newest first and the most played songs.
- **Search:** opens on 8 random albums (a new handful each time Search opens), never the whole library;
  results grouped as artists, albums, songs and playlists; filters kept.
- **Loops tab:** Loop Insights (statistics) and Saved Loops.
- **Song and album editors**, **Theme & Accent**, **Backup & Restore**, **Music Folders**, **Export to Files**.

## Performance
- Albums, artists and search text are indexed once per library change (in the background above 1,500
  songs); song lookups by id are a dictionary instead of a linear search.
- Artwork in lists is decoded as thumbnails with ImageIO on a background queue (fixed sizes, a 64 MB
  cache); full-size images are only made for Now Playing and the lock screen.
- Sorting runs on a background task for lists of 2,000+ items; search waits 0.22 s after typing and
  cancels a search still running when the text changes.
- Measured in CI (Linux, debug build, 5,000 songs / 500 albums): index 0.35 s, two sorts 0.15 s,
  search 0.009 s.

## Accessibility
- Album tiles, rows and statistics tiles have combined VoiceOver labels; the favourite and menu buttons
  are labelled per song; mini-player and controls have labels and hints.
- Layouts use system text styles (Dynamic Type); the mini-player was tested at Accessibility XXXL.
  At accessibility sizes Play and Shuffle stack instead of truncating, and song titles wrap.
- Accent colours are adjusted to at least 3:1 contrast.

## Still needs a real iPhone
Simulator tests cannot show: how the bottom accessory and the lock screen look on hardware, whether
the lock-screen "like" (favourite) control appears at all (iOS decides; on iPhone it generally does
not since iOS 16, while CarPlay and some accessories may show it), real-world scan speed of iCloud
and external-drive music folders, Files app behaviour when opening a backup, and audio behaviour while
navigating with Bluetooth outputs.
