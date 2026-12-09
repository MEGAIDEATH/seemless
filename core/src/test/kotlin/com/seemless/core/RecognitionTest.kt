package com.seemless.core

import com.seemless.core.metadata.Recognition
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URLDecoder

class RecognitionTest {
    @Test
    fun musicBrainzQueryAndResults() {
        val url = Recognition.musicBrainzUrl("Song (Live)", "AC/DC", 200_000)
        val q = URLDecoder.decode(url.substringAfter("query="), "UTF-8")
        assertEquals("recording:\"Song \\(Live\\)\" AND artist:\"AC\\/DC\" AND dur:[194000 TO 206000]", q)
        val json = """{"recordings":[
            {"id":"r1","score":100,"title":"Song","length":201000,"artist-credit":[{"name":"Band","joinphrase":" feat. "},{"name":"Guest"}],
             "releases":[{"id":"rel1","title":"Album","country":"GB","date":"1999-05-01","media":[{"track":[{"number":"3"}]}]}]},
            {"id":"r2","score":90,"title":"Song","length":260000,"artist-credit":[{"name":"Other"}]}]}"""
        val m = Recognition.parseMusicBrainz(json, 200_000)
        assertEquals("r1", m[0].recordingId); assertEquals("Band feat. Guest", m[0].artist); assertEquals(1999, m[0].year); assertEquals(3, m[0].trackNumber)
        assertEquals("Album · GB · 1999-05-01", m[0].releaseInfo)
        assertTrue("a far-off length lowers the confidence", m[1].confidence < 0.9 && m[0].confidence > 0.95)
    }

    @Test
    fun acoustIdResultsAndErrors() {
        val ok = """{"status":"ok","results":[{"score":0.97,"recordings":[{"id":"rec","title":"Tune","artists":[{"name":"A"}],
            "releases":[{"id":"x","title":"LP","country":"US","date":{"year":2001},"mediums":[{"tracks":[{"position":7}]}]}]}]}]}"""
        val m = Recognition.parseAcoustId(ok)
        assertEquals(1, m.size); assertEquals("Tune", m[0].title); assertEquals(2001, m[0].year); assertEquals(7, m[0].trackNumber); assertEquals(0.97, m[0].confidence, 1e-9)
        val err = """{"status":"error","error":{"code":4,"message":"invalid API key"}}"""
        assertEquals("invalid API key", runCatching { Recognition.parseAcoustId(err) }.exceptionOrNull()?.message)
        assertEquals("AQAA" to 213, Recognition.parseFpcalc("""{"duration": 213.45, "fingerprint": "AQAA"}"""))
    }
}
