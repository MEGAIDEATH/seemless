package com.seemless.app

import android.Manifest
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.rule.GrantPermissionRule
import com.seemless.app.data.prefs.LaunchPage
import kotlinx.coroutines.runBlocking
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.BeforeClass
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

/** Launch page preference, and transient Settings/search state not surviving navigation. */
@RunWith(AndroidJUnit4::class)
class NavigationTest {
    private val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(GrantPermissionRule.grant(Manifest.permission.READ_MEDIA_AUDIO, Manifest.permission.POST_NOTIFICATIONS)).around(compose)

    companion object {
        private val c get() = (Fixtures.targetContext.applicationContext as SeemlessApp).container

        @JvmStatic
        @BeforeClass
        fun prepare() = runBlocking {
            c.settings.setOnboarded()
            c.settings.update { it.copy(launchPage = LaunchPage.RECAP) }
        }

        @JvmStatic
        @AfterClass
        fun restore() = runBlocking { c.settings.update { it.copy(launchPage = LaunchPage.HOME) } }
    }

    private fun exists(text: String, substring: Boolean = false) = compose.onAllNodes(hasText(text, substring = substring)).fetchSemanticsNodes().isNotEmpty()
    private fun waitFor(text: String) = compose.waitUntil(15_000) { exists(text) }
    // Home is titled "Library" too: only the clickable bottom-bar item is a tab
    private fun tab(label: String) = compose.onAllNodes(hasText(label) and hasClickAction()).onFirst().performClick().also { compose.waitForIdle() }

    @Test
    fun launchPageSettingsAndSearchState() {
        // opens on the chosen page, and the setting is stored
        waitFor("Listening Recap")
        assertEquals(LaunchPage.RECAP, runBlocking { c.settings.current().launchPage })

        // Settings opened from Library closes when leaving the tab: coming back shows the Library
        tab("Library"); waitFor("Songs")
        compose.onAllNodes(hasContentDescription("Settings")).onFirst().performClick()
        waitFor("Open Seemless on")
        tab("Home"); tab("Library")
        compose.waitForIdle()
        assertTrue("Settings stayed open", !exists("Open Seemless on"))
        assertTrue(exists("Songs"))

        // a search typed in the Library is cleared after leaving and coming back
        compose.onAllNodes(hasContentDescription("Search")).onFirst().performClick()
        compose.waitUntil(10_000) { compose.onAllNodes(hasSetTextAction()).fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodes(hasSetTextAction()).onFirst().performTextInput("zzqq")
        compose.waitUntil(5_000) { exists("zzqq", substring = true) }
        tab("Home"); tab("Library")
        compose.waitForIdle()
        assertTrue("library search kept its query", !exists("zzqq", substring = true))
        tab("Search")
        compose.waitForIdle()
        assertTrue("search tab kept the old query", !exists("zzqq", substring = true))
    }
}
