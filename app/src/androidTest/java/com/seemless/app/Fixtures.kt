package com.seemless.app

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import com.seemless.app.data.db.TrackEntity
import java.io.File

object Fixtures {
    val targetContext: Context get() = InstrumentationRegistry.getInstrumentation().targetContext

    /** Copies a fixture from the test APK's assets into the app's cache and returns the file. */
    fun file(name: String): File {
        val out = File(targetContext.cacheDir, "fixtures/$name")
        if (!out.exists()) {
            out.parentFile!!.mkdirs()
            InstrumentationRegistry.getInstrumentation().context.assets.open(name).use { input -> out.outputStream().use { input.copyTo(it) } }
        }
        return out
    }

    fun uri(name: String): Uri = Uri.fromFile(file(name))

    fun track(name: String, title: String = name, id: Long = 0, durationMs: Long = 66_000): TrackEntity {
        val f = file(name)
        return TrackEntity(
            id = id, uri = Uri.fromFile(f).toString() + "?t=" + System.nanoTime(), mediaStoreId = null, displayName = name, folder = "Fixtures/",
            title = title, artist = "Seemless Tests", album = "Fixture Album", albumArtist = null, trackNumber = 1, discNumber = null,
            year = 2026, genre = null, composer = null, durationMs = durationMs, sizeBytes = f.length(), dateModified = f.lastModified(),
            dateAdded = System.currentTimeMillis(), mimeType = null, codec = null, sampleRate = 44100, bitDepth = 16, channels = 2,
            bitrate = null, quickHash = null, hasEmbeddedArt = false, source = "TEST",
        )
    }

    /** Same as [track] but with the plain file URI (needed when the URI itself is opened). */
    fun trackWithPlainUri(name: String, title: String = name): TrackEntity = track(name, title).copy(uri = uri(name).toString())

    fun perf(msg: String) = Log.i("SeemlessPerf", msg)

    /** Ground truth written by FixtureGenerator for a transition test song (seconds). */
    data class SongInfo(val introStart: Double, val endingStart: Double, val contentEnd: Double, val chorusStarts: List<Double>, val seconds: Double)

    fun info(song: String): SongInfo {
        val m = InstrumentationRegistry.getInstrumentation().context.assets.open("$song.txt").bufferedReader().readLines()
            .filter { '=' in it }.associate { it.substringBefore('=') to it.substringAfter('=') }
        return SongInfo(m["introStart"]!!.toDouble(), m["endingStart"]!!.toDouble(), m["contentEnd"]!!.toDouble(),
            m["chorusStarts"]!!.split(',').filter { it.isNotBlank() }.map { it.toDouble() }, m["seconds"]!!.toDouble())
    }

    /** Fixture song structure (see FixtureGenerator): 6 s intro, 3 × 16 s phrases at 120 BPM, 6 s outro. */
    const val INTRO_MS = 6_000L
    const val PHRASE_MS = 16_000L
    const val BODY_END_MS = INTRO_MS + 3 * PHRASE_MS
    const val SONG_MS = BODY_END_MS + 6_000L
}
