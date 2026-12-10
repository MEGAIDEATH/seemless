package com.seemless.app

import android.Manifest
import android.graphics.Bitmap
import android.os.SystemClock
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.printToString
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import com.seemless.app.data.prefs.ThemeMode
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.BeforeClass
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.runner.RunWith
import java.io.File

/**
 * Walks through the main screens with a real MediaStore library (fixtures pushed to shared storage
 * by the CI script), asserting each screen renders and saving screenshots for visual QA.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class UiTourTest {
    private val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(GrantPermissionRule.grant(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.POST_NOTIFICATIONS)).around(compose)

    private val ctx = Fixtures.targetContext
    private val c get() = (ctx.applicationContext as SeemlessApp).container

    companion object {
        @JvmStatic
        @BeforeClass
        fun prepare() {
            val c = (Fixtures.targetContext.applicationContext as SeemlessApp).container
            runBlocking {
                c.settings.setOnboarded()
                c.settings.update { it.copy(themeMode = ThemeMode.LIGHT, seamlessEnabled = false, launchPage = com.seemless.app.data.prefs.LaunchPage.HOME) }
            }
        }
    }

    private fun shot(name: String) {
        compose.waitForIdle()
        SystemClock.sleep(600)
        val bmp: Bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val dir = File(ctx.getExternalFilesDir(null), "shots").apply { mkdirs() }
        File(dir, "$name.png").outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitFor(text: String, timeout: Long = 20_000, substring: Boolean = false) =
        compose.waitUntil(timeout) { compose.onAllNodes(hasText(text, substring = substring)).fetchSemanticsNodes().isNotEmpty() }

    /** A real Back key, delivered to the focused window (e.g. a bottom sheet). */
    private fun pressBack() {
        InstrumentationRegistry.getInstrumentation().sendKeyDownUpSync(android.view.KeyEvent.KEYCODE_BACK)
        compose.waitForIdle()
    }

    private fun click(text: String) = compose.onAllNodes(hasText(text) and hasClickAction()).onFirst().performClick()

    @Test
    fun tourOfMainScreens() {
        try {
            tour()
        } catch (t: Throwable) {
            runCatching { shot("zz-failure") }
            runCatching { android.util.Log.i("SeemlessPerf", "UI tree at failure:\n" + compose.onRoot(useUnmergedTree = true).printToString(maxDepth = 30)) }
            throw t
        }
    }

    private fun tour() {
        waitFor("Library", 30_000)
        runBlocking { c.scanManager.cancel() } // nothing left over from other tests
        // the library scan of the pushed fixtures finishes in the background; if the emulator's
        // media index is not ready, add the fixtures directly (the tour is about the screens)
        runCatching { compose.waitUntil(20_000) { runBlocking { c.db.tracks().allAvailable().isNotEmpty() } } }
        if (runBlocking { c.db.tracks().allAvailable().isEmpty() }) runBlocking {
            // another test may have left this file in the table as unavailable: use a URI of its own
            c.db.tracks().insert(Fixtures.trackWithPlainUri("song.flac", "Fixture Song").let { it.copy(uri = it.uri + "?tour=" + System.nanoTime()) })
        }
        // Home: "Library" with Playlists, Artists, Albums, Songs, then Recently Added
        compose.waitUntil(20_000) { compose.onAllNodes(hasText("Songs") and hasClickAction()).fetchSemanticsNodes().isNotEmpty() }
        for (t in listOf("Playlists", "Artists", "Albums")) compose.onAllNodes(hasText(t) and hasClickAction()).onFirst().assertExists()
        shot("01-home")
        compose.onAllNodes(hasContentDescription("More")).onFirst().performClick()
        waitFor("Edit"); click("Edit"); waitFor("Edit Library"); shot("01b-home-edit")
        click("Cancel")
        click("Artists"); shot("01c-home-artists")
        pressBack()

        click("Library"); waitFor("Songs"); shot("02-library-songs")
        click("Albums"); shot("03-library-albums")
        click("Loops"); waitFor("Find loop points for your music in advance", substring = true); shot("04-loops")
        click("Search"); shot("05-search")
        click("Recap"); waitFor("Listening Recap"); shot("05b-recap-daily")
        click("Yearly"); shot("05c-recap-yearly")
        click("Statistics"); shot("05c2-statistics")
        click("Statistics")
        compose.onAllNodes(hasContentDescription("Achievements")).onFirst().performClick()
        waitFor("Achievements"); compose.waitUntil(10_000) { compose.onAllNodes(hasText("First Steps")).fetchSemanticsNodes().isNotEmpty() }
        shot("05d-achievements")
        pressBack()
        click("Library"); click("Playlists"); shot("05e-library-playlists")

        val tracks = runBlocking { c.db.tracks().allAvailable().sortedBy { it.title } }
        val flac = tracks.indexOfFirst { it.title == "Fixture Song" }.coerceAtLeast(0)
        compose.runOnUiThread { c.playback.play(tracks, flac) }
        compose.waitUntil(10_000) { compose.onAllNodes(hasContentDescription("Open player", substring = true)).fetchSemanticsNodes().isNotEmpty() }
        shot("06-mini-player")

        compose.onAllNodes(hasContentDescription("Open player", substring = true)).onFirst().performClick()
        compose.waitUntil(20_000) { compose.onAllNodes(hasContentDescription("Loop settings")).fetchSemanticsNodes().isNotEmpty() }
        // the gear sits right beside the loop button (same row, within a few dp)
        val chip = compose.onAllNodes(hasContentDescription("Smart Loop button:", substring = true)).onFirst().fetchSemanticsNode().boundsInRoot
        val gear = compose.onAllNodes(hasContentDescription("Loop settings")).onFirst().fetchSemanticsNode().boundsInRoot
        org.junit.Assert.assertTrue("gear $gear beside loop button $chip", kotlin.math.abs(gear.center.y - chip.center.y) < 8f && gear.left >= chip.right - 1f && gear.left - chip.right < 40f)
        shot("07-now-playing")

        compose.onAllNodes(hasContentDescription("Loop settings")).onFirst().performClick()
        waitFor("Loop settings")
        if (compose.onAllNodes(hasText("Find loops")).fetchSemanticsNodes().isNotEmpty()) click("Find loops")
        compose.waitUntil(60_000) { compose.onAllNodes(hasText("Recommended loops")).fetchSemanticsNodes().isNotEmpty() }
        shot("08-loop-sheet")
        click("Use this loop")
        compose.waitUntil(15_000) { compose.onAllNodes(hasText("In use")).fetchSemanticsNodes().isNotEmpty() }
        shot("09-loop-selected")
        compose.onAllNodes(hasText("Read description")).onFirst().performScrollTo().performClick()
        compose.waitUntil(5_000) { compose.onAllNodes(hasText("Hide description")).fetchSemanticsNodes().isNotEmpty() }
        shot("09a-read-description")
        pressBack()
        // with a loop in use the normal progress bar stays (no infinity indicator)
        compose.waitUntil(10_000) { compose.onAllNodes(hasContentDescription("Playback position", substring = true)).fetchSemanticsNodes().isNotEmpty() }
        assertTrue(compose.onAllNodes(hasContentDescription("Smart Loop progress:", substring = true)).fetchSemanticsNodes().isEmpty())
        shot("09b-progress-with-loop")
        compose.onAllNodes(hasContentDescription("Loop settings")).onFirst().performClick()
        waitFor("Loop settings")
        assertTrue("selection must be saved", runBlocking { c.db.loops().selection(tracks[flac].id) != null })
        pressBack()

        compose.onAllNodes(hasContentDescription("Show lyrics")).onFirst().performClick()
        shot("10-lyrics")
        compose.onAllNodes(hasContentDescription("Hide lyrics")).onFirst().performClick()

        runBlocking { c.settings.update { it.copy(themeMode = ThemeMode.DARK) } }
        shot("11-now-playing-dark")
        compose.onAllNodes(hasContentDescription("Track info")).onFirst().performClick()
        waitFor("Sample rate")
        shot("12-track-info-dark")
        pressBack()
        compose.onAllNodes(hasContentDescription("Close Now Playing")).onFirst().performClick()
        click("Home")
        compose.onAllNodes(hasContentDescription("More")).onFirst().performClick()
        waitFor("Settings"); click("Settings")
        waitFor("Theme")
        shot("13-settings-dark")
        runBlocking { c.settings.update { it.copy(themeMode = ThemeMode.LIGHT, accentColor = 0xFF0A84FF.toInt()) } }
        shot("14-settings-blue-accent")
        // colour themes: each one renders (screenshots for review), and the setting round-trips
        for (t in listOf(com.seemless.app.data.prefs.AppTheme.OLED, com.seemless.app.data.prefs.AppTheme.MIDNIGHT, com.seemless.app.data.prefs.AppTheme.WARM_PAPER, com.seemless.app.data.prefs.AppTheme.AURORA)) {
            runBlocking { c.settings.update { it.copy(appTheme = t, accentColor = 0xFFFA2D48.toInt()) } }
            compose.waitForIdle()
            assertEquals(t, runBlocking { c.settings.current().appTheme })
            shot("15-theme-${t.name.lowercase()}")
        }
        // artwork-based accent: the fixture song's cover gives an accent (analysed once, then cached)
        val id = c.playback.player.currentTrackId
        if (id != null) {
            val a1 = runBlocking { c.artworkAccent.accentFor(id) }
            val a2 = runBlocking { c.artworkAccent.accentFor(id) }
            assertEquals(a1, a2)
            runBlocking { c.settings.update { it.copy(accentFromArtwork = true) } }
            compose.waitForIdle(); shot("16-accent-from-artwork")
        }
        runBlocking { c.settings.update { it.copy(accentColor = 0xFFFA2D48.toInt(), appTheme = com.seemless.app.data.prefs.AppTheme.CLASSIC, accentFromArtwork = false) } }
        compose.runOnUiThread { c.playback.player.pause() }
    }
}
