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
    private func tab(_ label: String) -> XCUIElement { app.tabBars.buttons[label].firstMatch }

    private func openAlbums() {
        let link = app.buttons["home.albums"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(app.navigationBars["Albums"].waitForExistence(timeout: 15))
    }

    /// Taps the page's back button (labelled with the previous page's title, or "Back").
    private func goBack(from title: String, to previous: String) {
        let bar = app.navigationBars[title].firstMatch
        let back = [bar.buttons[previous], bar.buttons["Back"], app.navigationBars.buttons[previous]].first { $0.exists } ?? bar.buttons.element(boundBy: 0)
        back.tap()
        if !app.navigationBars[previous].waitForExistence(timeout: 15) {
            // fall back to the edge-swipe gesture
            let w = app.windows.firstMatch
            w.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        }
        XCTAssertTrue(app.navigationBars[previous].waitForExistence(timeout: 15), "back to \(previous)")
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
        let expected = ["Alpha Album", "Bravo Album", "Charlie Album", "Delta Album", "Echo Album", "Greatest Hits", "Greatest Hits"]
        XCTAssertTrue(albumCells.firstMatch.waitForExistence(timeout: 15))
        XCTAssertEqual(albumCells.count, expected.count)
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

    // MARK: theme

    /// Changing the theme and accent keeps the current tab and screen (it used to jump to Library's
    /// first screen) and keeps another tab's navigation.
    func testThemeChangeKeepsTabsAndNavigation() {
        launch()
        openAlbums()
        albumCells.element(boundBy: 3).tap()
        XCTAssertTrue(albumPage("Delta Album").waitForExistence(timeout: 15))

        tab("Settings").tap()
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
            XCTAssertTrue(tab("Settings").isSelected, "still on the Settings tab after choosing \(theme)")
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
        tab("Settings").tap()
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
        tab("Settings").tap()
        let summary = app.descendants(matching: .any)["settings.appearance"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        XCTAssertTrue(summary.label.contains("Ocean"), summary.label)
        XCTAssertTrue(summary.label.contains("Custom colour"), summary.label)
    }

    // MARK: mini-player

    private func startPlaying() {
        let songs = app.buttons["home.songs"].firstMatch
        XCTAssertTrue(songs.waitForExistence(timeout: 10))
        songs.tap()
        let first = app.staticTexts["Alpha One"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        first.tap()
        XCTAssertTrue(app.descendants(matching: .any)["miniPlayer"].firstMatch.waitForExistence(timeout: 10))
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
        for (name, nav) in [("Settings", "Settings"), ("Loops", nil), ("Recap", nil), ("Search", "Search"), ("Library", nil)] as [(String, String?)] {
            let t = tab(name)
            XCTAssertTrue(t.isHittable, "\(name) tab can be tapped")
            t.tap()
            XCTAssertTrue(t.isSelected, "\(name) tab opened")
            if let nav { XCTAssertTrue(app.navigationBars[nav].waitForExistence(timeout: 15)) }
        }
    }

    func testMiniPlayerWithLargestTextSize() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        startPlaying()
        assertMiniPlayerClearOfTabBar("accessibility-xxxl")
        tab("Settings").tap()
        XCTAssertTrue(tab("Settings").isSelected)
    }

    func testMiniPlayerWithKeyboard() {
        launch()
        startPlaying()
        tab("Search").tap()
        let field = app.searchFields.firstMatch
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
            if mini.exists { XCTAssertFalse(mini.frame.intersects(app.keyboards.firstMatch.frame), "the mini-player is not under the keyboard") }
        }
    }

    // MARK: search

    /// Search opens on a handful of albums, not the whole library.
    func testSearchLandingShowsAFewAlbums() {
        launch()
        tab("Search").tap()
        XCTAssertTrue(albumCells.firstMatch.waitForExistence(timeout: 15))
        XCTAssertLessThanOrEqual(albumCells.count, 8)
        XCTAssertFalse(app.staticTexts["Alpha One"].exists, "no song list on the landing page")
        shot("search-landing")
    }
}
