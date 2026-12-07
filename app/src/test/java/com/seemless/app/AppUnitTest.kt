package com.seemless.app

import androidx.compose.ui.graphics.Color
import com.seemless.app.lyrics.LyricsRepository
import com.seemless.app.ui.theme.AccentPresets
import com.seemless.app.ui.theme.Contrast
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AppUnitTest {
    @Test
    fun lyricsCharsetDetection() {
        assertEquals("أهلاً", LyricsRepository.decode("أهلاً".toByteArray(Charsets.UTF_8)))
        assertEquals("Ünïcode", LyricsRepository.decode(byteArrayOf(0xFF.toByte(), 0xFE.toByte()) + "Ünïcode".toByteArray(Charsets.UTF_16LE)))
        // Windows-1256 Arabic (legacy .lrc files)
        val cp1256 = "مرحبا بالعالم".toByteArray(charset("windows-1256"))
        assertEquals("مرحبا بالعالم", LyricsRepository.decode(cp1256))
        assertEquals("café", LyricsRepository.decode("café".toByteArray(charset("windows-1252"))))
    }

    @Test
    fun everyAccentStaysReadable() {
        for (argb in AccentPresets + listOf(0xFFFFFF00.toInt(), 0xFF000080.toInt(), 0xFFFFFFFF.toInt(), 0xFF000000.toInt())) {
            val accent = Color(argb)
            for (bg in listOf(Color.White, Color.Black)) {
                assertTrue("accent ${Integer.toHexString(argb)} on $bg", Contrast.ratio(Contrast.ensure(accent, bg, 3.0), bg) >= 3.0)
            }
            assertTrue(Contrast.ratio(Contrast.onColor(accent), accent) >= 3.0)
        }
    }
}
