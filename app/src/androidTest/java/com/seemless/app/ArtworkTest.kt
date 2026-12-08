package com.seemless.app

import android.graphics.BitmapFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.seemless.app.artwork.ArtworkRepository.Source
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Regression: songs of one album with different embedded covers must each show their own cover
 * (artwork used to be cached by album, so every song got the first song's picture).
 */
@RunWith(AndroidJUnit4::class)
class ArtworkTest {
    private val c get() = (Fixtures.targetContext.applicationContext as SeemlessApp).container

    private fun insert(name: String, title: String, art: Boolean) = runBlocking {
        val t = Fixtures.trackWithPlainUri(name, title).copy(
            uri = Fixtures.uri(name).toString() + "?art=" + System.nanoTime(), album = "Two Covers", artist = "Art Tests", albumArtist = "Art Tests", hasEmbeddedArt = art,
        )
        c.db.tracks().byId(c.db.tracks().insert(t))!!
    }

    /** Average colour of an image file as 0xRRGGBB. */
    private fun colour(f: File): Int {
        val b = BitmapFactory.decodeFile(f.path)
        val p = b.getPixel(b.width / 2, b.height / 2)
        return p and 0xFFFFFF
    }

    private fun close(a: Int, b: Int) = (0..2).all { k -> kotlin.math.abs(((a shr (8 * k)) and 0xFF) - ((b shr (8 * k)) and 0xFF)) <= 12 }

    @Test
    fun songsOfOneAlbumKeepTheirOwnCovers() = runBlocking {
        val a = insert("art_a.flac", "Cover a", true)
        val b = insert("art_b.flac", "Cover b", true)
        val none = insert("art_none.flac", "Cover none", false)
        // open b first, so a cache keyed by album would hand b's picture to a
        val fb = c.artwork.fileFor(b)!!
        val fa = c.artwork.fileFor(a)!!
        assertNotEquals("different covers must be different images", fa.path, fb.path)
        val ca = colour(fa); val cb = colour(fb)
        assertTrue("a is blue (${Integer.toHexString(ca)})", close(ca, 0x1E6FD9))
        assertTrue("b is green (${Integer.toHexString(cb)})", close(cb, 0x2FB344))
        assertEquals(Source.EMBEDDED, c.artwork.resolve(a).source)
        // a song without its own picture may borrow one from its album
        assertEquals(Source.ALBUM_FALLBACK, c.artwork.resolve(none).source)
        // the provider used by notifications and Android Auto serves each song's own picture
        val pa = c.artwork.fileForBlocking(c.db.tracks().byId(a.id)!!)!!
        assertEquals(fa.path, pa.path)

        // removing the picture of one song leaves the others alone
        c.artwork.removeForTrack(a)
        assertNull(c.artwork.fileFor(a)); assertEquals(Source.REMOVED, c.artwork.resolve(a).source)
        assertEquals(fb.path, c.artwork.fileFor(b)!!.path)
        c.artwork.resetTrack(a)
        assertNotNull(c.artwork.fileFor(a)); assertEquals(Source.EMBEDDED, c.artwork.resolve(a).source)
    }
}
