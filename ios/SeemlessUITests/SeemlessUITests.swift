import XCTest

/// End-to-end checks of the bugs fixed in the 1.2.1+ overhaul, on a seeded test library
/// (`-uiTestSeed`: generated tones and plain "TEST" images; see UITestSeed in the app).
/// Screenshots go into the test results and, in CI, into SCREENSHOT_DIR.
final class SeemlessUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiTestSeed", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    }

    private func launch(extra: [String] = []) {
        app.launchArguments += extra
        app.launch()
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !dir.isEmpty {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    // Waits are generous (15 s): CI simulators are sometimes slow to settle after a tap.
    /// On Search the tabs are folded into one button, which brings them back first.
    private func tab(_ label: String) -> XCUIElement {
        let back = app.buttons["search.back"].firstMatch
        if label != "Search", back.exists { back.tap(); _ = app.tabBars.buttons[label].firstMatch.waitForExistence(timeout: 10) }
        return app.tabBars.buttons[label].firstMatch
    }

    /// Home › avatar › Account (Recap and Settings live there since the overhaul).
    private func openAccount() {
        tab("Home").tap()
        let avatar = app.buttons["home.account"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 15), "the avatar on Home exists")
        avatar.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 15), "Account opened")
    }

    private func openFromAccount(_ id: String, title: String) {
        openAccount()
        let row = app.buttons[id].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "\(id) exists")
        for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
        row.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 15), "\(title) opened")
    }

    private func openSettings() { openFromAccount("account.settings", title: "Settings") }

    private func openAlbums() {
        tab("Library").tap()
        let link = app.buttons["home.albums"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        let hittable = NSPredicate(format: "isHittable == true")
        _ = XCTWaiter.wait(for: [expectation(for: hittable, evaluatedWith: link)], timeout: 5)
        link.tap()
        XCTAssertTrue(app.navigationBars["Albums"].waitForExistence(timeout: 15))
    }

    /// Taps the page's back button (labelled with the previous page's title, or "Back").
    private func goBack(from title: String, to previous: String) {
        let bar = app.navigationBars[title].firstMatch
        let back = [bar.buttons["BackButton"], bar.buttons[previous], bar.buttons["Back"], app.navigationBars.buttons["BackButton"], app.navigationBars.buttons[previous]]
            .first { $0.exists } ?? bar.buttons.element(boundBy: 0)
        back.tap()
        // a tap that lands while the mini-player is still animating in can be dropped: retry a few times
        for _ in 0..<3 where !app.navigationBars[previous].waitForExistence(timeout: 4) {
            sleep(1)
            let again = [bar.buttons["BackButton"], bar.buttons[previous], bar.buttons["Back"]].first { $0.exists }
            again?.tap()
        }
        if !app.navigationBars[previous].waitForExistence(timeout: 5) {
            // fall back to the edge-swipe gesture
            let w = app.windows.firstMatch
            w.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        }
        // the Library home is recognised by its content too (its title bar can be collapsed at the largest text sizes)
        let arrived = app.navigationBars[previous].waitForExistence(timeout: 15)
            || (previous == "Library" && app.buttons["home.songs"].firstMatch.exists)
        if !arrived { shot("goBack-failed-\(title)") }
        XCTAssertTrue(arrived, "back to \(previous)")
    }

    /// The album page shows the album's title in its navigation bar.
    private func albumPage(_ title: String) -> XCUIElement { app.navigationBars[title].firstMatch }

    private var albumCells: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.'")) }

    // MARK: albums

    /// Tapping the n-th album opens that album, for every position (the old Library home always
    /// opened the first one).
    func testEachAlbumOpensItself() {
        launch()
        openAlbums()
        shot("albums-grid")
        // the first seven albums by title (filler "Zeta Album" entries follow)
        let expected = ["Alpha Album", "Bravo Album", "Charlie Album", "Delta Album", "Echo Album", "Greatest Hits", "Greatest Hits"]
        XCTAssertTrue(albumCells.firstMatch.waitForExistence(timeout: 15))
        for (i, title) in expected.enumerated() {
            let cell = albumCells.element(boundBy: i)
            if !cell.isHittable { app.swipeUp() }
            XCTAssertTrue(cell.label.hasPrefix(title), "cell \(i) is \(cell.label)")
            cell.tap()
            if i == 0 { sleep(1); shot("album-detail-first") }
            XCTAssertTrue(albumPage(title).waitForExistence(timeout: 15), "position \(i + 1) did not open \(title)")
            if i == 3 { shot("album-detail-fourth") }
            goBack(from: title, to: "Albums")
        }
    }

    /// The two albums named "Greatest Hits" (different artists) stay separate and open their own songs.
    func testSameTitleDifferentArtistsAreDifferentAlbums() {
        launch()
        openAlbums()
        let hits = albumCells.matching(NSPredicate(format: "label BEGINSWITH 'Greatest Hits'"))
        XCTAssertEqual(hits.count, 2)
        app.swipeUp()
        hits.element(boundBy: 1).tap()
        XCTAssertTrue(albumPage("Greatest Hits").waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Eve Hit"].waitForExistence(timeout: 15) || app.staticTexts["Dee Hit"].waitForExistence(timeout: 1))
        let songsShown = ["Eve Hit", "Dee Hit"].filter { app.staticTexts[$0].exists }
        XCTAssertEqual(songsShown.count, 1, "one album's songs only")
    }

    /// Album tiles are evenly spaced: equal widths, and the gaps on both sides of the grid match.
    func testAlbumGridIsEvenlySpaced() {
        launch()
        openAlbums()
        let a = albumCells.element(boundBy: 0).frame, b = albumCells.element(boundBy: 1).frame
        let window = app.windows.firstMatch.frame
        XCTAssertEqual(a.width, b.width, accuracy: 1)
        XCTAssertEqual(a.minY, b.minY, accuracy: 1, "two per row on an iPhone")
        XCTAssertEqual(a.minX - window.minX, window.maxX - b.maxX, accuracy: 2, "margins match")
        XCTAssertGreaterThan(b.minX - a.maxX, 8, "there is a gap between columns")
    }

    // MARK: album and artist pages

    /// The album page shows its facts, Play and numbered songs; its artist link opens the artist page with
    /// Play and Follow, and following is remembered.
    func testAlbumPageLeadsToArtistPageWithFollow() {
        launch()
        openAlbums()
        albumCells.element(boundBy: 3).tap()
        XCTAssertTrue(albumPage("Delta Album").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["albumDetail.play"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Delta Two"].exists)
        shot("album-page")
        app.buttons["Cy Artist"].firstMatch.tap()
        let follow = app.buttons["artist.follow"].firstMatch
        XCTAssertTrue(follow.waitForExistence(timeout: 15), "the artist page opened")
        XCTAssertTrue(app.buttons["artist.play"].exists)
        shot("artist-page")
        follow.tap()
        XCTAssertEqual(follow.label, "Unfollow Cy Artist", "following is shown at once")
        follow.tap()
        XCTAssertEqual(follow.label, "Follow Cy Artist")
    }

    // MARK: playlist sharing

    /// Share Playlist offers information only or with audio, shows the size first, and makes the package.
    func testSharePlaylistShowsSizeAndBothMethods() {
        launch()
        tab("Library").tap()
        openFromHome("home.playlists", title: "Playlists")
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'playlist.'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        first.tap()
        let menu = app.buttons["playlist.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        app.buttons["playlist.share"].firstMatch.tap()
        let size = app.descendants(matching: .any)["share.size"].firstMatch
        XCTAssertTrue(app.buttons["share.withAudio"].firstMatch.waitForExistence(timeout: 20))
        scrollTo(size, "the size, before exporting,")
        func shown() -> String { size.label + " " + ((size.value as? String) ?? "") }
        let infoSize = shown()
        app.buttons["share.withAudio"].firstMatch.tap()
        XCTAssertNotEqual(shown(), infoSize, "the size includes the audio when chosen")
        shot("share-playlist")
        scrollTo(app.buttons["share.export"].firstMatch, "Share")
        app.buttons["share.export"].firstMatch.tap()
        // the system share sheet opens with the package
        let sheet = app.otherElements["ActivityListView"]
        let opened = sheet.waitForExistence(timeout: 30) || app.staticTexts["AirDrop"].exists || app.cells["Save to Files"].exists
        XCTAssertTrue(opened, "the share sheet opened")
    }

    // MARK: theme

    /// Changing the theme and accent keeps the current tab and screen (it used to jump to Library's
    /// first screen) and keeps another tab's navigation.
    func testThemeChangeKeepsTabsAndNavigation() {
        launch()
        openAlbums()
        albumCells.element(boundBy: 3).tap()
        XCTAssertTrue(albumPage("Delta Album").waitForExistence(timeout: 15))

        openSettings()
        let appearance = app.descendants(matching: .any)["settings.appearance"].firstMatch
        XCTAssertTrue(appearance.waitForExistence(timeout: 15))
        appearance.tap()
        XCTAssertTrue(app.navigationBars["Theme & Accent"].waitForExistence(timeout: 15))

        for theme in ["Midnight", "Warm Paper", "OLED Black"] {
            app.buttons["appearance.theme"].firstMatch.tap()
            let option = app.buttons[theme].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 15))
            option.tap()
            XCTAssertTrue(app.navigationBars["Theme & Accent"].waitForExistence(timeout: 3), "still on Theme & Accent after choosing \(theme)")
            XCTAssertTrue(tab("Home").isSelected, "still on the Home tab (where Settings is) after choosing \(theme)")
            shot("theme-\(theme.replacingOccurrences(of: " ", with: "-"))")
        }
        for accent in ["Custom colour", "Artwork of the playing song", "Seemless (default)"] {
            let option = app.buttons[accent].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 15))
            option.tap()
            XCTAssertTrue(app.navigationBars["Theme & Accent"].exists, "still on Theme & Accent after accent \(accent)")
        }

        tab("Library").tap()
        XCTAssertTrue(albumPage("Delta Album").waitForExistence(timeout: 15), "the Library tab kept its album page")
    }

    /// The theme survives a restart.
    func testThemePersistsAcrossLaunches() {
        launch()
        openSettings()
        let appearance = app.descendants(matching: .any)["settings.appearance"].firstMatch
        XCTAssertTrue(appearance.waitForExistence(timeout: 15))
        appearance.tap()
        app.buttons["appearance.theme"].firstMatch.tap()
        app.buttons["Ocean"].firstMatch.tap()
        app.buttons["Custom colour"].firstMatch.tap()
        sleep(1) // settings are written shortly after the last change
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)"] // relaunch without reseeding
        app.launch()
        openSettings()
        let summary = app.descendants(matching: .any)["settings.appearance"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        XCTAssertTrue(summary.label.contains("Ocean"), summary.label)
        XCTAssertTrue(summary.label.contains("Custom colour"), summary.label)
    }

    // MARK: mini-player

    private func startPlaying() {
        tab("Library").tap()
        let songs = app.buttons["home.songs"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 40))
        songs.tap()
        let first = app.staticTexts["Alpha One"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 40))
        first.tap()
        XCTAssertTrue(app.descendants(matching: .any)["miniPlayer"].firstMatch.waitForExistence(timeout: 40))
        goBack(from: "Songs", to: "Library")
    }

    private func assertMiniPlayerClearOfTabBar(_ label: String) {
        let mini = app.descendants(matching: .any)["miniPlayer"].firstMatch
        XCTAssertTrue(mini.exists)
        let buttons = app.tabBars.buttons
        XCTAssertGreaterThan(buttons.count, 0)
        for i in 0..<buttons.count {
            let b = buttons.element(boundBy: i)
            XCTAssertFalse(mini.frame.intersects(b.frame), "\(label): the mini-player covers the “\(b.label)” tab (\(mini.frame) vs \(b.frame))")
        }
        shot("miniplayer-\(label)")
    }

    func testMiniPlayerLeavesEveryTabReachable() {
        launch()
        startPlaying()
        assertMiniPlayerClearOfTabBar("default")
        for (name, nav) in [("Home", "Home"), ("New", "New"), ("Search", "Search"), ("Library", nil)] as [(String, String?)] {
            let t = tab(name)
            XCTAssertTrue(t.isHittable, "\(name) tab can be tapped")
            t.tap()
            if name == "Search" {
                let field = el("search.field"), back = app.buttons["search.back"].firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 15) && back.isHittable, "the search bar takes the place of the tabs")
                XCTAssertFalse(miniPlayer.frame.intersects(field.frame) || miniPlayer.frame.intersects(back.frame), "the mini-player is above the search bar")
                XCTAssertEqual(back.label, "Back to New"); sleep(1); shot("search-bar")
            } else { XCTAssertTrue(t.isSelected, "\(name) tab opened") }
            if let nav { XCTAssertTrue(app.navigationBars[nav].waitForExistence(timeout: 15)) }
        }
    }

    func testMiniPlayerWithLargestTextSize() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        startPlaying()
        assertMiniPlayerClearOfTabBar("accessibility-xxxl")
        tab("Home").tap()
        XCTAssertTrue(tab("Home").isSelected)
    }

    func testMiniPlayerWithKeyboard() {
        launch()
        startPlaying()
        tab("Search").tap()
        let field = el("search.field")
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        // the tab switch can still be animating: tap until the field has the keyboard focus
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 {
            field.tap()
            if XCTWaiter.wait(for: [expectation(for: focused, evaluatedWith: field)], timeout: 3) == .completed { break }
        }
        field.typeText("Delta")
        XCTAssertTrue(app.staticTexts["Delta One"].waitForExistence(timeout: 15), "search finds the song")
        shot("search-keyboard")
        if app.keyboards.firstMatch.exists {
            let mini = app.descendants(matching: .any)["miniPlayer"].firstMatch
            XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY + 1, "the search bar stands on the keyboard")
            if mini.exists { XCTAssertFalse(mini.frame.intersects(app.keyboards.firstMatch.frame), "the mini-player is not under the keyboard") }
        }
        el("search.clear").tap()
        XCTAssertTrue(app.buttons["genre.test"].firstMatch.waitForExistence(timeout: 15), "the tiles are back")
        XCTAssertTrue(el("search.identify").exists)
    }

    // MARK: search

    /// Search opens on a handful of albums, not the whole library.
    func testSearchLandingShowsAFewAlbums() {
        launch()
        tab("Search").tap()
        XCTAssertTrue(app.buttons["genre.test"].firstMatch.waitForExistence(timeout: 15), "the genres of the library come first")
        for _ in 0..<6 where !albumCells.firstMatch.exists { app.swipeUp() }
        XCTAssertTrue(albumCells.firstMatch.waitForExistence(timeout: 15))
        XCTAssertLessThanOrEqual(albumCells.count, 8)
        XCTAssertFalse(app.staticTexts["Alpha One"].exists, "no song list on the landing page")
        shot("search-landing")
    }

    /// Search lists the library's own genres as pictured tiles that open the genre's songs.
    func testSearchGenreTilesOpenTheirSongs() {
        launch()
        tab("Search").tap()
        let tile = app.buttons["genre.test"].firstMatch
        for _ in 0..<6 where !tile.exists { app.swipeUp() }
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "the seeded genre has a tile")
        shot("search-genres")
        tile.tap()
        XCTAssertTrue(app.navigationBars["Test"].waitForExistence(timeout: 15), "the tile opens the genre's songs")
    }

    // MARK: last item reachable with the mini-player (1.2.2)

    private var miniPlayer: XCUIElement { app.descendants(matching: .any)["miniPlayer"].firstMatch }

    /// Scrolls to the real end of the list (until the lowest item stops moving), takes the lowest element
    /// whose identifier starts with `prefix`, checks it is entirely above the mini-player and the tab bar,
    /// and that it can be tapped. `expectLabel` (when given) must be part of that last item's label.
    /// Elements are always looked up again: lazy lists create and drop rows while scrolling.
    @discardableResult
    private func assertLastItemReachable(_ prefix: String, expectLabel: String?, shotName: String) -> XCUIElement {
        let items = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        // rows at the bottom of a long list are only created once scrolled near: look for them while scrolling
        var found = items.firstMatch.waitForExistence(timeout: 8)
        for _ in 0..<12 where !found { app.swipeUp(); found = items.firstMatch.waitForExistence(timeout: 2) }
        XCTAssertTrue(found, "\(prefix) items exist")
        // One picture of the whole screen: asking for each row by itself takes a slow Simulator most of a minute.
        func visible() -> [(id: String, frame: CGRect)] {
            guard let root = try? app.snapshot() else { return [] }
            var result: [(id: String, frame: CGRect)] = [], open: [XCUIElementSnapshot] = [root]
            while let e = open.popLast() {
                // buttons in the bar stay where they are: they say nothing about the end of the list
                if e.elementType == .navigationBar { continue }
                if e.identifier.hasPrefix(prefix), e.frame.height > 1 { result.append((e.identifier, e.frame)) }
                open += e.children
            }
            return result
        }
        func lowest() -> (id: String, maxY: CGFloat)? {
            visible().max { $0.frame.maxY < $1.frame.maxY }.map { ($0.id, $0.frame.maxY) }
        }
        var previous: (id: String, maxY: CGFloat)?, still = 0
        for _ in 0..<30 {
            app.swipeUp(velocity: .fast)
            usleep(800_000)
            guard let now = lowest() else { continue }
            // the end: nothing moves on two swipes in a row (a busy simulator can swallow a single one)
            if let p = previous, p.id == now.id, abs(p.maxY - now.maxY) < 1 { still += 1; if still == 2 { break } } else { still = 0 }
            previous = now
        }
        guard let end = lowest() else {
            shot("no-items-\(shotName)")
            XCTFail("no \(prefix) item; screen: \(app.debugDescription.prefix(3000))"); return app
        }
        let item = app.descendants(matching: .any)[end.id].firstMatch
        XCTAssertTrue(item.exists, "last item \(end.id) exists")
        if let expectLabel { XCTAssertTrue(item.label.contains(expectLabel), "scrolled to the end: last is \(item.label)") }
        let f = item.frame
        if miniPlayer.exists {
            XCTAssertLessThanOrEqual(f.maxY, miniPlayer.frame.minY + 1, "\(end.id) ends at \(f.maxY), the mini-player starts at \(miniPlayer.frame.minY)")
        }
        let bar = app.tabBars.firstMatch
        if bar.exists { XCTAssertLessThanOrEqual(f.maxY, bar.frame.minY + 1, "\(end.id) is above the tab bar") }
        XCTAssertTrue(item.isHittable, "\(end.id) can be tapped")
        shot(shotName)
        return item
    }

    private func openFromHome(_ id: String, title: String) {
        let link = app.buttons[id].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "\(id) exists")
        // a page that is still moving is not hittable yet: wait before scrolling it away
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: link)], timeout: 10)
        for _ in 0..<6 where !link.isHittable { app.swipeUp(velocity: .slow) }
        link.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 15), "\(title) opened")
    }

    private func checkEverySection(_ tag: String) {
        // Songs
        tab("Library").tap()
        openFromHome("home.songs", title: "Songs")
        assertLastItemReachable("song.", expectLabel: "Zulu 25", shotName: "last-song-\(tag)").tap()
        let art = miniPlayer.descendants(matching: .any)["artwork"].firstMatch
        let playing = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "label ENDSWITH %@", "Zulu 25"), evaluatedWith: art)], timeout: 15) == .completed
        XCTAssertTrue(playing, "tapping the last song plays it (mini-player shows “\(art.exists ? art.label : "nothing")”)")
        goBack(from: "Songs", to: "Library")
        // Albums
        openFromHome("home.albums", title: "Albums")
        assertLastItemReachable("album.", expectLabel: "Zeta Album 12", shotName: "last-album-\(tag)").tap()
        XCTAssertTrue(albumPage("Zeta Album 12").waitForExistence(timeout: 15))
        goBack(from: "Zeta Album 12", to: "Albums")
        goBack(from: "Albums", to: "Library")
        // Playlists (the link can be below the For You shelf: scroll to it first)
        openFromHome("home.playlists", title: "Playlists")
        // whatever the playlists' sort order, the last one must be reachable and open. Playlists are a grid
        // by default since the overhaul (smart playlists are listed apart), so cells are found by identifier.
        let lastPlaylist = assertLastItemReachable("playlist.", expectLabel: nil, shotName: "last-playlist-\(tag)")
        lastPlaylist.tap()
        // tapping the last playlist leaves the Playlists page
        let left = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: left, evaluatedWith: app.navigationBars["Playlists"])], timeout: 15), .completed, "the last playlist opened")
        let opened = app.navigationBars.firstMatch.identifier
        goBack(from: opened, to: "Playlists")
        goBack(from: "Playlists", to: "Library")
        // Recap (Home › Account › Listening Recap)
        openFromAccount("account.recap", title: "Recap")
        assertLastItemReachable("recap.", expectLabel: "Milestones", shotName: "last-recap-\(tag)").tap()
        XCTAssertTrue(app.navigationBars["Milestones"].waitForExistence(timeout: 15))
    }

    func testLastItemsReachableWhilePlaying() {
        launch()
        startPlaying()
        checkEverySection("playing")
    }

    func testLastItemsReachablePausedWithLargestText() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        startPlaying()
        let pause = miniPlayer.buttons["Pause"]
        if pause.waitForExistence(timeout: 10) { pause.tap() }
        XCTAssertTrue(miniPlayer.buttons["Play"].waitForExistence(timeout: 10), "paused")
        checkEverySection("paused-xxxl")
    }

    func testLastItemsReachableWithoutMiniPlayer() {
        launch()
        checkEverySection("no-miniplayer")
    }

    // MARK: artwork follows the playing song (1.2.2)

    /// The mini-player's title and artwork label at one moment.
    private func miniPlayerNow() -> (title: String, artwork: String)? {
        guard miniPlayer.exists, let root = try? miniPlayer.snapshot() else { return nil }
        var title: String?, artwork: String?, open: [XCUIElementSnapshot] = [root]
        while let e = open.popLast() {
            if e.identifier == "miniPlayer.title", !e.label.isEmpty { title = title ?? e.label }   // the part that measures a long name has no words
            if e.identifier == "artwork" { artwork = artwork ?? e.label }
            open += e.children
        }
        guard let title, let artwork else { return nil }
        return (title, artwork)
    }

    /// Songs play on by themselves (3-second test tones): same album, different album, and a song
    /// without artwork. The mini-player's artwork must always be the playing song's.
    func testArtworkFollowsAutomaticTrackChanges() {
        launch()
        tab("Library").tap()
        let songs = app.buttons["home.songs"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 15))
        songs.tap()
        let start = app.buttons["song.Delta One"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()
        let art = miniPlayer.descendants(matching: .any)["artwork"].firstMatch
        // Whatever order the queue follows, every song that starts by itself must show its own artwork
        // (or "No artwork for <its title>") within a few seconds.
        var seen: [String] = []
        let deadline = Date().addingTimeInterval(70)
        while Date() < deadline && seen.count < 4 {
            let titleText = miniPlayer.staticTexts["miniPlayer.title"].firstMatch
            guard titleText.exists else { usleep(300_000); continue }
            let title = titleText.label
            if !title.isEmpty && seen.last != title {
                // Title and artwork are taken from one snapshot of the mini-player: read one after the other, a
                // slow simulator reads the title of one song and the artwork of the next.
                var ok = false, now = title, shown = ""
                let until = Date().addingTimeInterval(15)
                while !ok && Date() < until {
                    if let pair = miniPlayerNow() { (now, shown) = pair }
                    ok = shown == "Artwork for \(now)" || shown == "No artwork for \(now)"
                    if !ok { usleep(200_000) }
                }
                XCTAssertTrue(ok, "while \(now) plays the artwork reads “\(shown)”")
                if art.exists && art.label.hasPrefix("No artwork") { shot("artwork-missing") }
                seen.append(title)
            }
            usleep(300_000)
        }
        XCTAssertGreaterThanOrEqual(seen.count, 3, "songs played on by themselves: \(seen); mini player: \(miniPlayer.exists ? miniPlayer.debugDescription.replacingOccurrences(of: "\n", with: " | ") : "none")")
        // skipping quickly ends on the right artwork (start again: the queue may have played out)
        if !miniPlayer.buttons["Next song"].exists { start.tap() }
        XCTAssertTrue(miniPlayer.buttons["Next song"].waitForExistence(timeout: 10))
        for _ in 0..<3 { miniPlayer.buttons["Next song"].tap() }
        sleep(2)
        // the mini-player's title is the first text in it; the artwork must name the same song
        let titleElement = miniPlayer.staticTexts["miniPlayer.title"].firstMatch
        XCTAssertTrue(titleElement.waitForExistence(timeout: 5), "the mini-player shows a title")
        let title = titleElement.label
        XCTAssertTrue(art.label.hasSuffix(title), "after skipping, artwork “\(art.label)” matches “\(title)”")
    }

    // MARK: full-screen player

    /// The player covers the whole screen, its artist name offers the artist and the album, loop controls have
    /// a button of their own, More has five entries, and closing it (or going to a page) leaves the music playing.
    func testFullScreenPlayer() {
        launch()
        startPlaying()
        miniPlayer.tap()
        let title = app.staticTexts["nowPlaying.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Now Playing opened")
        XCTAssertFalse(tab("Library").isHittable, "the tab bar is covered")
        XCTAssertFalse(app.staticTexts["nowPlaying.album"].firstMatch.exists, "only the artist is under the title")
        XCTAssertFalse(app.buttons["Loop Candidates"].exists || app.buttons["Edit Loop"].exists, "no loop section under the song")
        for id in ["nowPlaying.lyrics", "nowPlaying.queue", "nowPlaying.output"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.isHittable, "\(id) is on screen without scrolling")
        }

        pauseInNowPlaying()
        el("nowPlaying.more").tap()
        checkMenu(["Add to Playlist", "Dislike", "Mark as Broken", "Fetch Metadata…", "Share Song…"], without: ["Edit Song Info…", "Add to Favourites", "Song Info", "Rate", "Loop Candidates…"])
        shot("player-menu")
        closeMenu(); shot("player-menu-closed")
        let loop = el("nowPlaying.loop")
        XCTAssertTrue(loop.waitForExistence(timeout: 10) && loop.isHittable, "Loop is beside the heart")
        loop.tap()
        XCTAssertTrue(app.buttons["Loop Candidates…"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Edit Loop…"].firstMatch.exists && app.buttons["Saved Loops…"].firstMatch.exists)
        shot("player-loop-menu")
        app.buttons["Saved Loops…"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Saved Loops"].firstMatch.waitForExistence(timeout: 10))
        app.swipeDown(velocity: .fast)

        let artist = app.descendants(matching: .any)["nowPlaying.artist"].firstMatch
        XCTAssertTrue(artist.waitForExistence(timeout: 10))
        artist.tap()
        XCTAssertTrue(app.buttons["Go to Album"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Go to Artist"].firstMatch.exists)
        shot("player-artist-menu")
        app.buttons["Go to Artist"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["artist.name"].firstMatch.waitForExistence(timeout: 15), "the artist page opened")
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 10), "the player closed")

        miniPlayer.tap()
        XCTAssertTrue(artist.waitForExistence(timeout: 15))
        artist.tap()
        app.buttons["Go to Album"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["albumDetail.title"].firstMatch.waitForExistence(timeout: 15), "the album page opened")
        let play = miniPlayer.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), "the song is still there, paused as before"); play.tap()
        XCTAssertTrue(miniPlayer.buttons["Pause"].waitForExistence(timeout: 10), "it plays on")

        miniPlayer.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        shot("player-pull-before"); from.press(forDuration: 0.05, thenDragTo: to)
        // on a slow machine a drag can be over before the app sees it
        if !title.waitForNonExistence(timeout: 10) { shot("player-pull-again"); from.press(forDuration: 0.2, thenDragTo: to) }
        XCTAssertTrue(tab("Library").waitForExistence(timeout: 10) && title.waitForNonExistence(timeout: 10), "pulling down closes the player")
    }

    /// The entries of the open menu stand in this order, and the others are not there.
    private func checkMenu(_ entries: [String], without others: [String]) {
        XCTAssertTrue(app.buttons[entries[0]].firstMatch.waitForExistence(timeout: 15), "the menu has \(entries[0])")
        var last: CGFloat = 0
        for name in entries {
            let entry = app.buttons[name].firstMatch
            XCTAssertTrue(entry.exists, "the menu has \(name)")
            XCTAssertGreaterThan(entry.frame.midY, last, "\(name) is under the one before")
            last = entry.frame.midY
        }
        for name in others { XCTAssertFalse(app.buttons[name].firstMatch.exists, "\(name) is not in the menu") }
    }

    /// A tap beside the menu closes it: below the status bar, where taps belong to iOS.
    private func closeMenu() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.1)).tap()
        sleep(1)
    }

    /// Long names move along slowly in the player and in the mini player.
    func testLongNamesAndThePlayersCover() {
        launch(extra: ["-uiTestMarquee"])
        openAlbums()
        let album = app.staticTexts["Long Names"].firstMatch
        scrollTo(album, "Long Names"); album.tap()
        XCTAssertTrue(el("albumDetail.play").waitForExistence(timeout: 15)); el("albumDetail.play").tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 20)); shot("mini-long-name")
        miniPlayer.tap()
        XCTAssertTrue(el("nowPlaying.title").waitForExistence(timeout: 20)); shot("player-long-name-start")
        sleep(5); shot("player-long-name-later")
    }

    /// Pauses before a menu is opened: a Simulator without a graphics chip draws the menu's glass over the moving
    /// background so slowly that it stops answering. (Nothing is said here about an iPhone.)
    private func pauseInNowPlaying() {
        let pause = app.buttons["Pause"].firstMatch
        if pause.exists && pause.isHittable { pause.tap() }
        _ = app.buttons["Play"].firstMatch.waitForExistence(timeout: 10)
    }

    /// Back works everywhere in the Library while a song plays, also from pages the player opened.
    func testBackWorksInTheLibraryAndFromPagesThePlayerOpened() {
        launch()
        startPlaying()
        tab("Library").tap()
        let songs = app.buttons["home.songs"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 15))
        songs.tap()
        XCTAssertTrue(app.navigationBars["Songs"].waitForExistence(timeout: 15))
        goBack(from: "Songs", to: "Library")
        for (item, shown) in [("Go to Artist", "artist.name"), ("Go to Album", "albumDetail.title")] {
            songs.tap()
            XCTAssertTrue(app.navigationBars["Songs"].waitForExistence(timeout: 15))
            miniPlayer.tap()
            let artist = app.descendants(matching: .any)["nowPlaying.artist"].firstMatch
            XCTAssertTrue(artist.waitForExistence(timeout: 15))
            pauseInNowPlaying()
            artist.tap()
            let go = app.buttons[item].firstMatch
            XCTAssertTrue(go.waitForExistence(timeout: 10))
            go.tap()
            let name = app.staticTexts[shown].firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 15), "\(item) opened its page on this tab")
            shot("back-\(shown)")
            // one or two steps back, depending on whether Songs is still below
            for _ in 0..<3 where !songs.isHittable {
                app.navigationBars.buttons.firstMatch.tap()
                sleep(2)
            }
            XCTAssertTrue(songs.waitForExistence(timeout: 10) && songs.isHittable, "Back leads to the Library")
        }
    }

    // MARK: redesigned screens (compared by eye with the design references)

    /// Opens every redesigned screen with real checks of what each must show, and photographs it.
    func testRedesignedScreensShowTheirParts() {
        launch()
        tab("Home").tap()
        XCTAssertTrue(app.buttons["home.account"].firstMatch.waitForExistence(timeout: 15), "Home shows the avatar")
        XCTAssertTrue(app.staticTexts["Top Picks for You"].firstMatch.waitForExistence(timeout: 15) || app.buttons["home.recentlyPlayed"].firstMatch.exists,
                      "Home shows its shelves")
        shot("redesign-home")

        openAccount()
        XCTAssertTrue(app.buttons["account.edit"].firstMatch.waitForExistence(timeout: 15), "Account shows Edit")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'This Week'")).firstMatch.waitForExistence(timeout: 15),
                      "Account shows the week's listening")
        shot("redesign-account")
        goBack(from: "Account", to: "Home")

        startPlaying()
        miniPlayer.tap()
        let title = app.staticTexts["nowPlaying.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Now Playing opened")
        XCTAssertTrue(app.descendants(matching: .any)["nowPlaying.output"].firstMatch.exists, "Now Playing has the audio output button")
        XCTAssertTrue(app.buttons["nowPlaying.lyrics"].firstMatch.exists && app.buttons["nowPlaying.queue"].firstMatch.exists, "Lyrics and Queue buttons")
        sleep(1)
        shot("redesign-now-playing")

        app.buttons["nowPlaying.lyrics"].firstMatch.tap()
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'test' OR label CONTAINS 'tone' OR label CONTAINS 'lyrics'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15) || app.descendants(matching: .any)["lyrics.empty"].firstMatch.exists, "the Lyrics pane opened")
        shot("redesign-lyrics")

        app.buttons["nowPlaying.queue"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["queue.list"].firstMatch.waitForExistence(timeout: 15), "the Queue pane opened")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch.exists, "no red delete buttons in the queue")
        shot("redesign-queue")
        app.descendants(matching: .any)["nowPlaying.close"].firstMatch.tap()
        XCTAssertTrue(tab("Library").waitForExistence(timeout: 10))

        tab("Library").tap()
        openFromHome("home.playlists", title: "Playlists")
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'playlist.'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        first.tap()
        let menu = app.buttons["playlist.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        XCTAssertTrue(app.buttons["playlist.edit"].firstMatch.waitForExistence(timeout: 10)); shot("playlist-menu")
        let add = app.buttons["playlist.addMusic"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["addToPlaylist.done"].firstMatch.waitForExistence(timeout: 15), "Add to Playlist opened")
        shot("redesign-add-to-playlist")
    }

    // MARK: refinement (Account, Replay, Milestones, Rotation, sharing, sync, export)

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// An entry of the three dots of a Library page.
    private func option(_ page: String, _ entry: String) {
        el("\(page).menu").tap()
        let e = el("\(page).\(entry)")
        XCTAssertTrue(e.waitForExistence(timeout: 10), "\(entry) is in the menu of \(page)"); shot("menu-\(page)"); e.tap()
    }
    /// An entry of a menu that may still be opening: until it stands still it has no point to tap.
    private func tapEntry(_ e: XCUIElement) {
        XCTAssertTrue(e.waitForExistence(timeout: 15))
        _ = XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: e)], timeout: 15)
        e.tap()
    }
    private func scrollTo(_ e: XCUIElement, _ what: String) {
        _ = e.waitForExistence(timeout: 15)
        for _ in 0..<10 where !(e.exists && e.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(e.exists && e.isHittable, "\(what) can be reached")
    }

    /// Account holds the whole personal side, in the order of the design, and each part opens.
    func testAccountIsTheCentreOfThePersonalLibrary() {
        launch()
        openAccount()
        XCTAssertTrue(el("account.edit").waitForExistence(timeout: 15))
        let replay = app.staticTexts["Replay"].firstMatch, listening = app.staticTexts["Listening Statistics"].firstMatch
        XCTAssertTrue(replay.waitForExistence(timeout: 15) && listening.waitForExistence(timeout: 15))
        XCTAssertLessThan(replay.frame.minY, listening.frame.minY, "Replay comes before the statistics")
        XCTAssertTrue(app.staticTexts["Your Milestones"].firstMatch.exists)
        sleep(2)
        shot("account-top")
        app.swipeUp(); sleep(1); shot("account-middle"); app.swipeUp(); sleep(1); shot("account-end")
        scrollTo(el("account.sync"), "Sync")
        el("account.sync").tap()
        XCTAssertTrue(app.navigationBars["Sync"].waitForExistence(timeout: 15))
        XCTAssertTrue(el("sync.choose").exists, "sync starts with choosing a folder")
        XCTAssertFalse(el("sync.status").exists, "no status is claimed before sync was set up")
        shot("sync-start")
        goBack(from: "Sync", to: "Account")
        scrollTo(el("account.export"), "Export")
        el("account.export").tap()
        XCTAssertTrue(app.navigationBars["Export Profile"].waitForExistence(timeout: 15))
        shot("profile-export")
        scrollTo(el("profile.size"), "the size")
        let small = el("profile.size").label + ((el("profile.size").value as? String) ?? "")
        app.switches["profile.audio"].firstMatch.switches.firstMatch.tap()
        XCTAssertNotEqual(el("profile.size").label + ((el("profile.size").value as? String) ?? ""), small, "music files change the size")
    }

    func testReplayAndMilestones() {
        launch()
        openAccount()
        let replay = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'replay.'")).firstMatch
        scrollTo(replay, "a Replay")
        replay.tap()
        XCTAssertTrue(el("replay.share").waitForExistence(timeout: 15), "the Replay opened")
        sleep(1)
        shot("replay")
        el("replay.share").tap()
        XCTAssertTrue(el("share.card").waitForExistence(timeout: 15))
        shot("share-replay")
        app.buttons["Close"].firstMatch.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 15))
        app.staticTexts["Your Milestones"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Milestones"].waitForExistence(timeout: 15))
        shot("milestones")
        let badge = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'milestone.'")).firstMatch
        scrollTo(badge, "a milestone")
        badge.tap()
        sleep(1)
        shot("milestone-detail")
    }

    /// Home › For You: the mixes are there and nowhere in the Library.
    private func openRotation() {
        tab("Home").tap()
        let card = el("home.mix.rotation")
        XCTAssertTrue(card.waitForExistence(timeout: 30), "Rotation is made from the listening history")
        scrollTo(card, "Rotation"); shot("home-rotation"); card.tap()
    }

    func testRotationOpensAndPlays() {
        launch()
        openRotation()
        XCTAssertTrue(app.navigationBars["Rotation"].waitForExistence(timeout: 15))
        sleep(1)
        shot("rotation")
        app.buttons["Play"].firstMatch.tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 15))
    }

    func testRotationHasSongsNotInTheLibrary() {
        launch(extra: ["-uiTestCatalogue"])
        openRotation()
        XCTAssertTrue(app.navigationBars["Rotation"].waitForExistence(timeout: 15))
        XCTAssertTrue(el("rotation.missing").waitForExistence(timeout: 240), "songs from outside arrive while the page is open")
        sleep(2); shot("rotation-mixed")
        scrollTo(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'missing.'")).firstMatch, "a song that is not here")
        shot("rotation-missing")
        for _ in 0..<12 where !el("rotation.missing").isHittable { app.swipeDown() }
        el("rotation.missing").tap()
        sleep(2); shot("missing-songs")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'missing.'")).firstMatch.waitForExistence(timeout: 15), "they are listed")
    }

    /// The mixes with their covers; a saved mix is a playlist that says it updates.
    func testMixesHaveCoversAndASavedMixStays() {
        launch()
        tab("Library").tap()
        openFromHome("home.playlists", title: "Playlists"); sleep(2)
        XCTAssertFalse(app.staticTexts["Made for You"].exists, "the mixes are on Home only")
        shot("playlists-without-mixes")
        tab("Home").tap()
        let first = el("home.mix.rotation")
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        scrollTo(first, "the mixes"); sleep(3); shot("home-mixes")
        XCTAssertGreaterThan(first.frame.width, 200, "a mix is larger than an album")
        let mix = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home.mix.' AND label ENDSWITH ' songs' AND NOT identifier BEGINSWITH 'home.mix.rotation'")).firstMatch
        for _ in 0..<6 where !mix.isHittable { first.exists && first.isHittable ? first.swipeLeft() : app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home.mix.'")).element(boundBy: 1).swipeLeft() }
        XCTAssertTrue(mix.waitForExistence(timeout: 10), "there are mixes beside Rotation"); mix.tap()
        XCTAssertTrue(el("mix.title").waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Add to Playlists"].exists, "the page has no button for it")
        sleep(2); shot("mix-page")
        el("mix.menu").tap()
        XCTAssertTrue(app.buttons["Add to Playlists"].firstMatch.waitForExistence(timeout: 10), "it is in the three dots"); shot("mix-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9)).tap(); sleep(1)
        // holding a mix offers it too, and the playlist it becomes has the same large picture
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(mix.waitForExistence(timeout: 15))
        mix.press(forDuration: 1.2)
        let add = app.buttons["Add to Playlists"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10)); add.tap()
        tab("Library").tap(); sleep(1); shot("playlists-with-saved-mix")
    }

    private func organizeLibrary() {
        app.navigationBars["Library"].buttons["More"].firstMatch.tap()
        let organize = el("library.organize")
        tapEntry(organize)
        XCTAssertTrue(app.buttons["library.done"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Organize: sections are added, removed, resized, moved and given another picture and colour, right on the page.
    func testLibraryTilesCanBeOrganized() {
        launch()
        tab("Library").tap()
        let songs = app.buttons["home.songs"].firstMatch, albums = app.buttons["home.albums"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 15)); sleep(1); shot("library-tiles")
        XCTAssertGreaterThan(songs.frame.width, albums.frame.width * 1.5, "Songs is wide, Albums small")
        XCTAssertFalse(app.buttons["home.favorites"].exists)
        organizeLibrary()
        XCTAssertFalse(app.buttons["Add Listening Recap"].exists); XCTAssertFalse(app.buttons["Add Milestones"].exists)
        for _ in 0..<2 {
            let add = el("homeEditor.add.genres")
            scrollTo(add, "the section to add"); add.tap()
            let remove = el("homeEditor.remove.genres")
            XCTAssertTrue(remove.waitForExistence(timeout: 10), "an added section has its remove button at once")
            scrollTo(remove, "its remove button"); remove.tap()
            XCTAssertTrue(add.waitForExistence(timeout: 10), "and goes back below")
        }
        for _ in 0..<3 where !el("tile.size.albums").isHittable { app.swipeDown() }
        let small = el("tile.albums").frame.width
        el("tile.size.albums").tap(); sleep(1)
        XCTAssertGreaterThan(el("tile.albums").frame.width, small * 1.5, "the arrows make it wide")
        el("tile.albums").tap()
        XCTAssertTrue(el("tile.earlier").waitForExistence(timeout: 10)); sleep(1); shot("library-organize")
        el("tile.earlier").tap(); sleep(1)
        XCTAssertLessThan(el("tile.albums").frame.minY, el("tile.playlists").frame.minY, "Albums is first now")
        el("tile.picture.record").tap(); el("tile.color.2f9a63").tap(); sleep(1); shot("library-organize-record")
        el("tile.close").tap()
        XCTAssertTrue(el("tile.close").waitForNonExistence(timeout: 10))
        app.buttons["library.done"].firstMatch.tap()
        XCTAssertTrue(albums.waitForExistence(timeout: 10)); sleep(1); shot("library-tiles-changed")
        openFromHome("home.albums", title: "Albums")
    }

    /// The heart of an album makes the album a favourite, not its songs; Favourites shows both, as a list or a grid.
    func testFavouriteAlbumsAreApartFromFavouriteSongs() {
        launch()
        tab("Library").tap()
        openFromHome("home.albums", title: "Albums")
        XCTAssertTrue(app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 10)); shot("albums-play")
        app.buttons["Shuffle"].firstMatch.tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 15), "all albums play")
        let album = el("album.Alpha Album")
        scrollTo(album, "an album"); album.tap()
        el("albumDetail.menu").tap()
        let make = app.buttons["Add Album to Favourites"].firstMatch
        XCTAssertTrue(make.waitForExistence(timeout: 15)); shot("album-menu"); tapEntry(make); sleep(1)
        app.navigationBars.buttons.firstMatch.tap()
        goBack(from: "Albums", to: "Library")
        organizeLibrary()
        let favourites = el("homeEditor.add.favorites")
        scrollTo(favourites, "Favourites among the sections to add"); favourites.tap()
        app.buttons["library.done"].firstMatch.tap()
        openFromHome("home.favorites", title: "Favourites")
        XCTAssertTrue(app.staticTexts["No favourite songs yet. Hold a song and add it to your favourites."].waitForExistence(timeout: 10), "its songs are no favourites")
        XCTAssertFalse(app.segmentedControls.firstMatch.exists, "songs only"); shot("favourites")
        goBack(from: "Favourites", to: "Library")
        openFromHome("home.albums", title: "Albums"); option("albums", "layout"); sleep(1); shot("albums-list")
        XCTAssertTrue(app.buttons["Shuffle"].firstMatch.exists)
        option("albums", "filter")
        XCTAssertTrue(el("album.Alpha Album").waitForExistence(timeout: 10)); sleep(1); shot("albums-favourite")
        XCTAssertEqual(albumCells.count, 1, "only the album chosen")
        goBack(from: "Albums", to: "Library")
        openFromHome("home.artists", title: "Artists"); option("artists", "layout")
        XCTAssertTrue(el("artist.Ada Artist").waitForExistence(timeout: 10)); sleep(1); shot("artists-grid")
        el("artist.Ada Artist").press(forDuration: 1.2)
        let heart = app.buttons["Add Artist to Favourites"].firstMatch
        XCTAssertTrue(heart.waitForExistence(timeout: 10)); heart.tap()
        option("artists", "filter")
        XCTAssertTrue(el("artist.Ada Artist").waitForExistence(timeout: 10)); sleep(1); shot("artists-favourite")
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'artist.'")).count, 1, "only the artist chosen")
    }

    /// Several albums, then several songs, are ticked and handled together.
    func testSelectingSeveralSongsAndAlbums() {
        launch()
        tab("Library").tap()
        openFromHome("home.albums", title: "Albums"); option("albums", "select")
        for a in ["select.Alpha Album", "select.Bravo Album"] { let c = el(a); scrollTo(c, a); c.tap() }
        shot("select-albums"); el("selection.favourite").tap(); sleep(1); if el("selection.done").exists { el("selection.done").tap() }
        goBack(from: "Albums", to: "Library")
        openFromHome("home.songs", title: "Songs"); option("songs", "select")
        let one = el("select.Alpha One"); scrollTo(one, "a song"); one.tap()
        shot("select-songs"); el("selection.delete").tap()
        app.buttons["Delete 1 Song"].firstMatch.tap()
        XCTAssertTrue(one.waitForNonExistence(timeout: 10)); XCTAssertFalse(el("song.Alpha One").exists)
    }

    /// Picture, name, description and songs of a new playlist are on one page.
    func testNewPlaylistPage() {
        launch()
        tab("Library").tap()
        openFromHome("home.playlists", title: "Playlists")
        el("playlists.menu").tap(); app.buttons["New Playlist"].firstMatch.tap()
        let name = el("newPlaylist.name")
        XCTAssertTrue(name.waitForExistence(timeout: 15)); sleep(1); shot("new-playlist-empty")
        let add = el("newPlaylist.addSongs"); scrollTo(add, "Add Songs"); add.tap()
        let song = app.staticTexts["Alpha One"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 15)); song.tap(); app.buttons["Add"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove Alpha One"].firstMatch.waitForExistence(timeout: 10))
        el("newPlaylist.choose").tap()
        XCTAssertTrue(app.buttons["Photos"].firstMatch.waitForExistence(timeout: 10) && app.buttons["Files"].firstMatch.exists, "one button offers both"); shot("new-playlist-picture")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap(); sleep(1)
        name.tap(); name.typeText("Evening Drive"); sleep(1); shot("new-playlist-filled")
        el("newPlaylist.create").tap()
        let made = el("playlist.Evening Drive")
        XCTAssertTrue(made.waitForExistence(timeout: 10))
    }

    /// Every rule of a smart playlist is chosen, none is typed.
    func testSmartPlaylistIsMadeByChoosing() {
        launch()
        tab("Library").tap()
        openFromHome("home.playlists", title: "Playlists")
        el("playlists.menu").tap()
        app.buttons["New Smart Playlist"].firstMatch.tap()
        XCTAssertTrue(el("smart.field.ARTIST").waitForExistence(timeout: 15)); sleep(1); shot("smart-start")
        el("smart.field.ARTIST").tap()
        let ada = el("smart.choice.Ada Artist")
        XCTAssertTrue(ada.waitForExistence(timeout: 15), "the library's artists are listed"); ada.tap()
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'smart.choice.' AND identifier != 'smart.choice.Ada Artist'")).firstMatch.tap()
        shot("smart-artists"); el("smart.choices.done").tap()
        XCTAssertTrue(el("smart.count").waitForExistence(timeout: 15)); sleep(2); shot("smart-one-rule")
        let add = el("smart.addRule"); scrollTo(add, "Add a Rule"); add.tap()
        let plays = el("smart.field.PLAY_COUNT")
        XCTAssertTrue(plays.waitForExistence(timeout: 15)); shot("smart-add-rule"); plays.tap()
        let condition = el("smart.condition.PLAY_COUNT")
        XCTAssertTrue(condition.waitForExistence(timeout: 15)); sleep(1); condition.tap()
        app.buttons["at most"].firstMatch.tap()
        sleep(2); shot("smart-two-rules")
        scrollTo(add, "Add a Rule"); add.tap()
        XCTAssertFalse(el("smart.field.RATING").exists, "there are no ratings")
        let loops = el("smart.field.LOOP_STATUS"); scrollTo(loops, "Loop"); loops.tap()
        let first = el("smart.pick.LOOP_STATUS.LOOPABLE"), third = el("smart.pick.LOOP_STATUS.AWAITING")
        scrollTo(first, "loop choices"); if !first.isSelected { first.tap() }
        // the choices are a row that moves sideways; drag by the row's height, since the first choice leaves the screen
        let height = (first.frame.midY - app.frame.minY) / app.frame.height
        for _ in 0..<6 where !third.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: height)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: height)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(third.isHittable, "a choice further along can be reached"); if !third.isSelected { third.tap() }
        XCTAssertTrue(first.isSelected && third.isSelected, "several choices in one rule")
        sleep(1); shot("smart-several-choices"); app.swipeUp(); sleep(1); shot("smart-songs")
        el("smart.save").tap()
        app.segmentedControls.buttons["Smart Playlists"].firstMatch.tap()
        let made = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'smartPlaylist.Ada Artist'")).firstMatch
        XCTAssertTrue(made.waitForExistence(timeout: 10), "saved under the suggested name")
    }

    /// Account › Following: the wall of followed artists, and the table of songs that are not here.
    func testFollowedArtistsWall() {
        launch(extra: ["-uiTestCatalogue"])
        tab("New").tap()
        let release = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'release.'")).firstMatch
        _ = release.waitForExistence(timeout: 60)
        scrollTo(release, "a release"); release.tap()
        let follow = app.buttons["Follow Ada Artist"].firstMatch
        XCTAssertTrue(follow.waitForExistence(timeout: 15)); follow.tap()
        openAccount()
        el("account.following").tap()
        XCTAssertTrue(el("followed.Ada Artist").waitForExistence(timeout: 15))
        sleep(3); shot("followed-wall"); app.swipeUp(); sleep(1); shot("followed-wall-below"); app.swipeDown()
        scrollTo(el("followed.missing"), "Songs You Don't Have"); el("followed.missing").tap()
        XCTAssertTrue(el("followed.find").waitForExistence(timeout: 15)); el("followed.find").tap()
        XCTAssertTrue(el("followed.export").waitForExistence(timeout: 60), "songs were found")
        shot("followed-missing")
        el("followed.export").tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 30), "the table reaches the share sheet")
    }

    /// With 11,000 songs the pages of the Library open with their lists, and nothing takes much longer than with the few
    /// songs of the other tests. (The Simulator has no graphics chip, and looking for elements costs the app time as well:
    /// only the comparison says something about the app.)
    func testLargeLibraryDoesNotLag() {
        let few = standstills("few", many: false), many = standstills("many", many: true)
        var report: [String] = [], slow: [String] = []
        for (f, m) in zip(few, many) {
            let line = "\(m.what): \(f.ms.max() ?? 0) ms with 50 songs, \(m.ms.max() ?? 0) ms with 11,000 (\(f.ms) \(m.ms))"
            report.append(line)
            if (m.ms.max() ?? 0) > (f.ms.max() ?? 0) + 1_500 { slow.append(line) }
        }
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !dir.isEmpty {
            try? report.joined(separator: "\n").write(toFile: dir + "/stalls.txt", atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(slow.isEmpty, slow.joined(separator: " | "))
    }

    private func standstills(_ tag: String, many: Bool) -> [(what: String, ms: [Int])] {
        app.launchArguments.removeAll { $0.hasPrefix("-uiTestMany") || $0 == "-uiTestStalls" }
        launch(extra: many ? ["-uiTestMany"] : ["-uiTestStalls"])
        tab("Library").tap()
        let note = app.buttons["stalls"].firstMatch, songs = app.buttons["home.songs"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 60)); XCTAssertTrue(note.waitForExistence(timeout: 15))
        sleep(20) // the lists are made in the background
        var out: [(what: String, ms: [Int])] = []
        func place(_ e: XCUIElement) -> XCUICoordinate {
            let f = e.frame
            return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY))
        }
        /// Nothing is looked for while it is measured: that would keep the app busy too.
        func measure(_ what: String, _ act: () -> Void) {
            place(note).tap(); sleep(2)
            act(); sleep(5)
            out.append((what, note.label.split(separator: " ").compactMap { Int($0) }))
        }
        func open(_ what: String, _ button: XCUIElement) { let p = place(button); measure(what) { p.tap() } }
        open("open Songs", songs); shot("\(tag)-songs")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'song.'")).firstMatch.exists, "Songs opens with its list")
        measure("scroll Songs") { for _ in 0..<4 { app.swipeUp(velocity: .fast) } }
        shot("\(tag)-songs-scrolled")
        goBack(from: "Songs", to: "Library")
        open("open Songs again", songs)
        goBack(from: "Songs", to: "Library")
        open("open Albums", app.buttons["home.albums"].firstMatch); shot("\(tag)-albums")
        goBack(from: "Albums", to: "Library")
        open("open Home", tab("Home")); shot("\(tag)-home")
        open("open Search", tab("Search"))
        app.terminate()
        return out
    }

    /// A song marked as broken is listed in Account and can be deleted there.
    func testBrokenSongIsListedAndDeleted() {
        launch()
        tab("Library").tap()
        openFromHome("home.songs", title: "Songs")
        let song = app.buttons["song.Alpha One"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 15))
        song.tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 20)); miniPlayer.tap()
        XCTAssertTrue(el("nowPlaying.title").waitForExistence(timeout: 15))
        pauseInNowPlaying()
        // the test songs last 3 seconds, so another one may be playing by now
        let marked = app.staticTexts["nowPlaying.title"].firstMatch.label
        el("nowPlaying.more").tap()
        let mark = app.buttons["Mark as Broken"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 10)); mark.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        XCTAssertTrue(el("nowPlaying.title").waitForNonExistence(timeout: 10), "the player closed")
        openAccount()
        scrollTo(el("account.broken"), "Broken Songs"); shot("account-broken"); el("account.broken").tap()
        XCTAssertTrue(app.navigationBars["Broken Songs"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts[marked].firstMatch.waitForExistence(timeout: 10), "\(marked) is listed")
        shot("broken-songs")
        el("broken.deleteAll").tap()
        let yes = app.buttons["Delete"].firstMatch
        XCTAssertTrue(yes.waitForExistence(timeout: 10)); yes.tap()
        XCTAssertTrue(app.staticTexts["No Broken Songs"].firstMatch.waitForExistence(timeout: 10))
    }

    /// A release and a song that New shows are on the artist's profile, also when the profile's own answer lacks them.
    func testWhatNewFoundIsOnTheArtistsProfile() {
        launch(extra: ["-uiTestCatalogue"])
        tab("New").tap()
        let release = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'release.'")).firstMatch
        _ = release.waitForExistence(timeout: 60)
        scrollTo(release, "a release"); release.tap()
        XCTAssertTrue(app.buttons["Ada Artist"].firstMatch.waitForExistence(timeout: 15)); app.buttons["Ada Artist"].firstMatch.tap()
        let newest = el("artistsProfile.newest")
        XCTAssertTrue(newest.waitForExistence(timeout: 60)); sleep(3); shot("profile-newest")
        XCTAssertTrue(newest.label.contains("Fresh Paint"), "the newest release is the one New found: \(newest.label)")
        scrollTo(app.staticTexts["Latest Songs"].firstMatch, "Latest Songs")
        app.swipeUp(); sleep(1); shot("profile-latest-songs")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Fresh Paint'")).firstMatch.exists)
    }

    func testFollowedAndSimilarArtists() {
        launch(extra: ["-uiTestCatalogue"])
        tab("New").tap()
        let release = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'release.'")).firstMatch
        _ = release.waitForExistence(timeout: 60)  // a restarted Simulator is slow
        scrollTo(release, "a release"); release.tap()
        XCTAssertTrue(el("release.title").waitForExistence(timeout: 15))
        let follow = app.buttons["Follow Ada Artist"].firstMatch
        XCTAssertTrue(follow.waitForExistence(timeout: 15)); follow.tap()
        app.buttons["Ada Artist"].firstMatch.tap()
        scrollTo(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'similar.'")).firstMatch, "similar artists")
        sleep(2); shot("similar-artists")
        app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1)
        app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1)
        for _ in 0..<6 where !app.buttons["Following"].firstMatch.isHittable { app.swipeDown() }
        app.buttons["Following"].firstMatch.tap()
        XCTAssertTrue(el("following.artist.Ada Artist").waitForExistence(timeout: 15), "the followed artist is in the orbit")
        sleep(3); shot("following"); app.swipeUp(); sleep(1); shot("following-below")
    }

    func testPlaylistEditorKeepsNameAndDescription() {
        launch()
        tab("Library").tap()
        openFromHome("home.playlists", title: "Playlists")
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'playlist.'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        first.tap()
        XCTAssertTrue(app.buttons["playlist.menu"].firstMatch.waitForExistence(timeout: 15))
        // the artwork goes from edge to edge, under the status bar; the length is at the end of the list
        let art = el("playlist.artwork").frame, screen = app.frame
        XCTAssertEqual(art.width, screen.width, accuracy: 1); XCTAssertEqual(art.minY, 0, accuracy: 1)
        XCTAssertTrue(art.contains(el("playlist.title").frame), "the name \(el("playlist.title").frame) is over the artwork \(art)")
        sleep(1); shot("playlist-page")
        scrollTo(el("playlist.length"), "number of songs and length")
        XCTAssertTrue(el("playlist.length").label.contains("song"), el("playlist.length").label)
        app.buttons["playlist.menu"].firstMatch.tap()
        app.buttons["playlist.edit"].firstMatch.tap()
        let name = app.textFields["playlistEditor.name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        shot("playlist-editor")
        name.tap(); name.typeText(" Edited"); app.swipeUp()
        let songs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'playlistEditor.song.'"))
        scrollTo(songs.firstMatch, "the songs are on the same page"); shot("playlist-editor-songs")
        scrollTo(el("playlistEditor.addSongs"), "Add Songs"); el("playlistEditor.addSongs").tap()
        XCTAssertTrue(app.buttons["Add"].firstMatch.waitForExistence(timeout: 15), "songs can be added here"); app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(songs.firstMatch.waitForExistence(timeout: 10))
        el("playlistEditor.save").tap()
        XCTAssertTrue(app.navigationBars.matching(NSPredicate(format: "identifier CONTAINS 'Edited'")).firstMatch.waitForExistence(timeout: 15), "the new name is shown")
    }

    /// Every kind of thing can be shared, as a picture or a file.
    func testSharingFromSongAlbumArtistAndStatistics() {
        launch()
        openAlbums()
        albumCells.element(boundBy: 3).press(forDuration: 1.2)
        let album = app.buttons["Share Album…"].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10)); album.tap()
        XCTAssertTrue(el("share.card").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["share.withAudio"].firstMatch.exists, "an album can be shared with its music")
        sleep(1); shot("share-album")
        app.buttons["Close"].firstMatch.tap()
        albumCells.element(boundBy: 3).tap()
        XCTAssertTrue(albumPage("Delta Album").waitForExistence(timeout: 15))
        app.buttons["Cy Artist"].firstMatch.tap()
        XCTAssertTrue(el("artist.share").waitForExistence(timeout: 15)); el("artist.share").tap()
        XCTAssertTrue(el("artist.share.music").waitForExistence(timeout: 10), "all music can be shared")
        el("artist.share.artist").tap()
        XCTAssertTrue(el("share.card").waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["share.withAudio"].firstMatch.exists, "the artist alone comes without music")
        shot("share-artist")
        app.buttons["Close"].firstMatch.tap()
        openFromAccount("account.statistics", title: "Statistics")
        el("statistics.share").tap()
        XCTAssertTrue(el("share.card").waitForExistence(timeout: 15))
        sleep(1); shot("share-statistics")
        scrollTo(app.buttons["share.export"].firstMatch, "Share")
        app.buttons["share.export"].firstMatch.tap()
        let opened = app.otherElements["ActivityListView"].waitForExistence(timeout: 30) || app.staticTexts["AirDrop"].exists || app.cells["Save to Files"].exists
        XCTAssertTrue(opened, "the picture reaches the share sheet")
    }

    func testFollowingAndReleasePages() {
        launch(extra: ["-uiTestCatalogue"])
        tab("New").tap()
        XCTAssertTrue(app.buttons["Following"].firstMatch.waitForExistence(timeout: 15))
        sleep(2); shot("new-discover")
        app.buttons["Following"].firstMatch.tap()
        sleep(1); shot("new-following-empty")
        app.buttons["Discover"].firstMatch.tap()
        let release = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'release.'")).firstMatch
        scrollTo(release, "a release")
        release.tap()
        XCTAssertTrue(el("release.title").waitForExistence(timeout: 15), "the release page opened")
        sleep(1); shot("release-page")
        XCTAssertTrue(el("release.links").waitForExistence(timeout: 15)); el("release.links").tap()
        XCTAssertTrue(el("links.export").waitForExistence(timeout: 20), "its links can be exported")
        shot("links-page")
        el("links.export").tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 30), "the table reaches the share sheet")
    }

    func testSongInformation() {
        launch()
        tab("Library").tap()
        openFromHome("home.songs", title: "Songs")
        let song = app.buttons["song.Alpha One"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 15))
        song.press(forDuration: 1.2)
        checkMenu(["Add to Favourites", "Add to Playlist", "Dislike", "Edit Song Info…", "Share Song…", "Song Info"], without: ["Mark as Broken", "Fetch Metadata…", "Rate", "Remove from Seemless", "Play Next"])
        shot("song-menu")
        app.buttons["Song Info"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Song Info"].waitForExistence(timeout: 15))
        shot("song-info")
    }

    /// The new pages at the largest text size, in light and in dark.
    func testNewPagesWithLargestText() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        openAccount()
        sleep(1); shot("account-xxxl")
        scrollTo(el("account.sync"), "Sync")
        el("account.sync").tap()
        XCTAssertTrue(app.navigationBars["Sync"].waitForExistence(timeout: 15))
        scrollTo(el("sync.choose"), "Choose Folder")
        shot("sync-xxxl")
    }

    /// Account › Auto Fix Tags: songs the catalogue knows are marked, the rest stay as they are.
    func testAutoFixTags() {
        launch(extra: ["-uiTestCatalogue"])
        openFromAccount("account.tagfix", title: "Auto Fix Tags")
        XCTAssertTrue(el("tagfix.start").waitForExistence(timeout: 15)); shot("tagfix-before")
        el("tagfix.start").tap()
        let two = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'tagfix.count' AND label BEGINSWITH '2 of'")).firstMatch
        XCTAssertTrue(two.waitForExistence(timeout: 60), "both songs of the album are fixed")
        app.buttons["Fixed"].firstMatch.tap(); sleep(1); shot("tagfix-fixed")
    }

    /// Account › Animated Artwork: a clip is saved and moves on the album, on the artist and in the player.
    func testAnimatedArtwork() {
        launch(extra: ["-uiTestCatalogue"])
        openFromAccount("account.motion", title: "Animated Artwork")
        XCTAssertTrue(el("motion.start").waitForExistence(timeout: 15)); el("motion.start").tap()
        let two = app.staticTexts.matching(NSPredicate(format: "identifier == 'motion.count' AND label == '2'")).firstMatch
        XCTAssertTrue(two.waitForExistence(timeout: 90), "one of the album, one of the artist"); shot("motion-page")
        openAlbums()
        app.staticTexts["Alpha Album"].firstMatch.tap()
        XCTAssertTrue(el("albumDetail.play").waitForExistence(timeout: 15))
        sleep(2); shot("motion-album-1"); usleep(700_000); shot("motion-album-2")
        app.buttons["Ada Artist"].firstMatch.tap()
        XCTAssertTrue(el("artist.name").waitForExistence(timeout: 15)); sleep(2); shot("motion-artist")
        goBack(from: "Ada Artist", to: "Alpha Album")
        el("albumDetail.play").tap()
        let mini = el("miniPlayer"); XCTAssertTrue(mini.waitForExistence(timeout: 20)); mini.tap()
        sleep(2); shot("motion-player")
    }

    /// Apple's own playlists in New: large cards, the page with the songs that are here and those that are not.
    func testApplePlaylists() {
        launch(extra: ["-uiTestCatalogue"])
        tab("New").tap()
        let card = app.buttons["applePlaylist.Test Hits"].firstMatch
        scrollTo(card, "a playlist by Apple Music"); sleep(2); shot("apple-playlists")
        card.tap()
        XCTAssertTrue(el("applePlaylist.count").waitForExistence(timeout: 30), "its songs are loaded")
        sleep(3); shot("apple-playlist-page"); app.swipeUp(); sleep(1); shot("apple-playlist-songs")
    }

    /// Melting artwork on a page and the page without it, and the player: playing, paused, with the queue and the lyrics.
    func testMeltingArtworkCanBeTurnedOff() {
        launch()
        func look(_ name: String) {
            openAlbums(); let delta = app.staticTexts["Delta Album"].firstMatch   // its songs have covers and are long enough to be seen
            scrollTo(delta, "Delta Album"); delta.tap()
            XCTAssertTrue(el("albumDetail.play").waitForExistence(timeout: 15)); sleep(2); shot("album-\(name)")
            el("albumDetail.play").tap()
            let mini = el("miniPlayer"); XCTAssertTrue(mini.waitForExistence(timeout: 20)); mini.tap()
            sleep(2); shot("player-\(name)")
        }
        look("melting")
        pauseInNowPlaying(); sleep(1); shot("player-paused")
        let title = el("nowPlaying.title"), pause = app.buttons["Play"].firstMatch.frame
        el("nowPlaying.queue").tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10)); sleep(1); shot("player-queue")
        XCTAssertEqual(app.buttons["Play"].firstMatch.frame.midY, pause.midY, accuracy: 1, "the controls stay where they are")
        el("nowPlaying.lyrics").tap(); sleep(1); shot("player-lyrics")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 58, dy: app.descendants(matching: .any)["nowPlaying.close"].firstMatch.frame.maxY + 32)).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10), "a tap on the small cover brings the large one back")
        app.terminate()
        launch(extra: ["-melt.pages", "NO"])
        look("plain")
    }

    /// A tall picture and a video of the user's own on their playlists' pages.
    func testOwnArtworkKeepsItsShape() {
        launch(extra: ["-uiTestOwnArtwork"])
        tab("Library").tap()
        openFromHome("home.playlists", title: "Playlists")
        for (name, tall) in [("Playlist 20", true), ("Playlist 19", false)] {
            let cell = app.staticTexts[name].firstMatch
            scrollTo(cell, name); cell.tap()
            XCTAssertTrue(app.buttons["playlist.menu"].firstMatch.waitForExistence(timeout: 15)); sleep(2)
            let art = el("playlist.artwork").frame
            if tall { XCTAssertGreaterThan(art.height, art.width * 1.6, "the whole tall picture has room") }
            shot(tall ? "own-tall" : "own-clip")
            goBack(from: name, to: "Playlists")
        }
    }

    /// Words brighten one after the other while the line is sung.
    func testLyricsFollowTheWords() {
        launch()
        openAlbums(); let delta = app.staticTexts["Delta Album"].firstMatch
        scrollTo(delta, "Delta Album"); delta.tap()
        XCTAssertTrue(el("albumDetail.play").waitForExistence(timeout: 15))
        XCTAssertEqual(el("albumDetail.play").frame.width, el("albumDetail.shuffle").frame.width, accuracy: 1); shot("album-page"); el("albumDetail.play").tap()
        let mini = el("miniPlayer"); XCTAssertTrue(mini.waitForExistence(timeout: 20)); mini.tap()
        let lyrics = app.buttons["nowPlaying.lyrics"].firstMatch
        XCTAssertTrue(lyrics.waitForExistence(timeout: 15)); lyrics.tap()
        for i in 1...6 { usleep(600_000); shot("lyrics-words-\(i)") }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'word has its time' OR label CONTAINS 'brightens when sung'")).firstMatch.waitForExistence(timeout: 10))
    }
}
