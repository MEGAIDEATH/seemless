package com.seemless.app

import android.Manifest
import android.graphics.Bitmap
import android.os.SystemClock
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.printToString
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import com.seemless.app.data.prefs.ThemeMode
import kotlinx.coroutines.runBlocking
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
                c.settings.update { it.copy(themeMode = ThemeMode.LIGHT, seamlessEnabled = false) }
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

    private fun click(text: String) = compose.onAllNodes(hasText(text)).onFirst().performClick()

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
        runBlocking { c.scanManager.cancel() } // nothing left over from other tests
        waitFor("Listen Now", 30_000)
        // the library scan of the pushed fixtures finishes in the background; if the emulator's
        // media index is not ready, add the fixtures directly (the tour is about the screens)
        runCatching { compose.waitUntil(20_000) { runBlocking { c.db.tracks().allAvailable().isNotEmpty() } } }
        if (runBlocking { c.db.tracks().allAvailable().isEmpty() }) runBlocking {
            c.db.tracks().insert(Fixtures.trackWithPlainUri("song.flac", "Fixture Song"))
            c.db.tracks().insert(Fixtures.trackWithPlainUri("t_pop_fade_out.flac", "t_pop_fade_out").copy(displayName = "t_pop_fade_out.flac", durationMs = 60_000))
        }
        compose.waitUntil(30_000) { runBlocking { c.db.tracks().allAvailable().isNotEmpty() } }
        waitFor("Scan Library for Transitions")
        shot("01-listen-now")

        click("Library"); waitFor("Songs"); shot("02-library-songs")
        click("Albums"); shot("03-library-albums")
        // the bottom-bar tab (the lowest clickable "Seamless" on screen)
        val tabs = compose.onAllNodes(hasText("Seamless") and hasClickAction())
        val lowest = tabs.fetchSemanticsNodes().withIndex().maxByOrNull { it.value.boundsInRoot.top }!!.index
        tabs[lowest].performClick()
        waitFor("Scan Library for Transitions"); shot("04-seamless-scan")
        click("Search"); shot("05-search")
        click("Recap"); waitFor("Listening Recap"); shot("05b-recap-daily")
        click("Yearly"); shot("05c-recap-yearly")
        compose.onAllNodes(hasContentDescription("Achievements")).onFirst().performClick()
        waitFor("Achievements"); compose.waitUntil(10_000) { compose.onAllNodes(hasText("First Hour")).fetchSemanticsNodes().isNotEmpty() }
        shot("05d-achievements")
        pressBack()
        click("Library"); click("Playlists"); shot("05e-library-playlists")

        val tracks = runBlocking { c.db.tracks().allAvailable().sortedBy { it.title } }
        val flac = tracks.indexOfFirst { it.displayName.startsWith("t_pop_fade_out") }.coerceAtLeast(0)
        compose.runOnUiThread { c.playback.play(tracks, flac) }
        compose.waitUntil(10_000) { compose.onAllNodes(hasContentDescription("Open player", substring = true)).fetchSemanticsNodes().isNotEmpty() }
        shot("06-mini-player")

        compose.onAllNodes(hasContentDescription("Open player", substring = true)).onFirst().performClick()
        compose.waitUntil(20_000) { compose.onAllNodes(hasContentDescription("Seamless repeat options")).fetchSemanticsNodes().isNotEmpty() }
        shot("07-now-playing")

        compose.onAllNodes(hasContentDescription("Seamless repeat options")).onFirst().performClick()
        waitFor("Seamless Repeat")
        if (compose.onAllNodes(hasText("Find transitions")).fetchSemanticsNodes().isNotEmpty()) click("Find transitions")
        compose.waitUntil(60_000) { compose.onAllNodes(hasText("Recommended")).fetchSemanticsNodes().isNotEmpty() }
        shot("08-transition-sheet")
        click("Use")
        compose.waitUntil(15_000) { compose.onAllNodes(hasText("In use")).fetchSemanticsNodes().isNotEmpty() }
        shot("09-transition-selected")
        compose.onAllNodes(hasText("Read description")).onFirst().performScrollTo().performClick()
        compose.waitUntil(5_000) { compose.onAllNodes(hasText("Seemless plays the whole song", substring = true)).fetchSemanticsNodes().isNotEmpty() }
        shot("09a-read-description")
        assertTrue("selection must be saved", runBlocking { c.db.loops().selection(tracks[flac].id) != null })
        compose.onAllNodes(hasText("Edit transition")).onFirst().performScrollTo().performClick()
        waitFor("Edit Transition")
        compose.waitUntil(10_000) { compose.onAllNodes(hasText("Save transition")).fetchSemanticsNodes().isNotEmpty() }
        shot("09b-transition-editor")
        pressBack()
        compose.waitUntil(10_000) { compose.onAllNodes(hasContentDescription("Show lyrics")).fetchSemanticsNodes().isNotEmpty() }
        shot("09c-now-playing-with-transition")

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
        compose.onAllNodes(hasContentDescription("Settings")).onFirst().performClick()
        waitFor("Theme")
        shot("13-settings-dark")
        runBlocking { c.settings.update { it.copy(themeMode = ThemeMode.LIGHT, accentColor = 0xFF0A84FF.toInt()) } }
        shot("14-settings-blue-accent")
        runBlocking { c.settings.update { it.copy(accentColor = 0xFFFA2D48.toInt()) } }
        compose.runOnUiThread { c.playback.player.pause() }
    }
}
