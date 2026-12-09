package com.seemless.core

import com.seemless.loopengine.ByteArrayInput
import com.seemless.core.metadata.EmbeddedPicture
import com.seemless.core.metadata.TagField
import com.seemless.core.metadata.TagReader
import com.seemless.core.metadata.TagWriter
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class TagWriterTest {
    private val audio = ByteArray(5000) { (it * 31 + 7).toByte() }

    private fun tmp(bytes: ByteArray, ext: String) = File.createTempFile("tagw", ext).apply { deleteOnExit(); writeBytes(bytes) }

    @Test
    fun flacEditKeepsOtherTagsLyricsPictureAndAudio() {
        val meta = TagFixtures.flac(listOf("TITLE=Old", "ARTIST=Band", "LYRICS=Line one", "REPLAYGAIN_TRACK_GAIN=-3 dB", "CUSTOM=kept"), byteArrayOf(1, 2, 3))
        // the fixture ends with 64 bytes after the last block: treat them as the first audio bytes
        val src = tmp(meta + audio, ".flac")
        val out = File.createTempFile("tagw-out", ".flac").apply { deleteOnExit() }
        TagWriter.write(src, out, mapOf(TagField.TITLE to "Nouveau — عنوان", TagField.ALBUM to "New Album", TagField.YEAR to "2024", TagField.ARTIST to null))
        val t = TagReader.read(ByteArrayInput(out.readBytes()), includePicture = true)
        assertEquals("Nouveau — عنوان", t.title); assertEquals("New Album", t.album); assertEquals(2024, t.year); assertNull(t.artist)
        assertEquals(1, t.lyrics.size); assertEquals(-3.0, t.replayGain!!.trackGainDb!!, 1e-9)
        assertArrayEquals(byteArrayOf(1, 2, 3), t.picture!!.data)
        assertTrue(String(out.readBytes(), Charsets.UTF_8).contains("CUSTOM=kept"))
        val o = out.readBytes()
        assertArrayEquals(audio, o.copyOfRange(o.size - audio.size, o.size))
        assertTrue(src.readBytes().contentEquals(meta + audio)) // the source is untouched
        // a new cover replaces the old one
        val out2 = File.createTempFile("tagw-out2", ".flac").apply { deleteOnExit() }
        TagWriter.write(out, out2, emptyMap(), EmbeddedPicture("image/png", byteArrayOf(9, 8, 7)))
        assertArrayEquals(byteArrayOf(9, 8, 7), TagReader.read(ByteArrayInput(out2.readBytes()), includePicture = true).picture!!.data)
        assertEquals("Nouveau — عنوان", TagReader.read(ByteArrayInput(out2.readBytes())).title)
    }

    @Test
    fun id3v24AndV23EditsKeepUnrelatedFrames() {
        val uslt = byteArrayOf(3) + "eng".toByteArray() + byteArrayOf(0) + "Some lyrics".toByteArray()
        for (v in listOf(4, 3)) {
            val frames = listOf("TIT2" to TagFixtures.text("Old", if (v == 4) 3 else 1), "TPE1" to TagFixtures.text("Band", if (v == 4) 3 else 1), "USLT" to uslt)
            val tag = if (v == 4) TagFixtures.id3v24(frames) else TagFixtures.id3v23(frames)
            val mpeg = byteArrayOf(0xFF.toByte(), 0xFB.toByte(), 0x90.toByte(), 0x64) + audio
            val src = tmp(tag + mpeg, ".mp3")
            val out = File.createTempFile("tagw-out", ".mp3").apply { deleteOnExit() }
            TagWriter.write(src, out, mapOf(TagField.TITLE to "Neu", TagField.COMPOSER to "Someone", TagField.TRACK to "4/10", TagField.YEAR to "1999"))
            val t = TagReader.read(ByteArrayInput(out.readBytes()))
            assertEquals("v$v", "Neu", t.title); assertEquals("Band", t.artist); assertEquals("Someone", t.composer); assertEquals(4, t.trackNumber); assertEquals(1999, t.year)
            assertEquals(1, t.lyrics.size)
            val o = out.readBytes()
            assertEquals(v, o[3].toInt())
            assertArrayEquals(mpeg, o.copyOfRange(o.size - mpeg.size, o.size))
        }
        // a file without a tag gets a new ID3v2.4 tag in front of the audio
        val bare = byteArrayOf(0xFF.toByte(), 0xFB.toByte(), 0x90.toByte(), 0x64) + audio
        val out = File.createTempFile("tagw-bare", ".mp3").apply { deleteOnExit() }
        TagWriter.write(tmp(bare, ".mp3"), out, mapOf(TagField.TITLE to "Fresh"))
        assertEquals("Fresh", TagReader.read(ByteArrayInput(out.readBytes())).title)
        val o = out.readBytes(); assertArrayEquals(bare, o.copyOfRange(o.size - bare.size, o.size))
    }

    @Test
    fun otherFormatsAreRefused() {
        val f = tmp("OggS".toByteArray() + ByteArray(100), ".ogg")
        assertTrue(!TagWriter.canWrite(f))
        assertTrue(runCatching { TagWriter.write(f, File.createTempFile("tagw-ogg", ".ogg"), mapOf(TagField.TITLE to "x")) }.exceptionOrNull() is TagWriter.UnsupportedFormat)
    }
}
