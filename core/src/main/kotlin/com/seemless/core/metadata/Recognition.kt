package com.seemless.core.metadata

import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlin.math.abs

/** One possible identification of a song, from one provider. The user chooses; nothing is applied automatically. */
data class RecognitionMatch(
    val provider: String,
    val title: String,
    val artist: String?,
    val album: String?,
    val year: Int?,
    val trackNumber: Int?,
    /** MusicBrainz recording id. */
    val recordingId: String,
    val releaseId: String?,
    /** Release, country and date, for telling releases apart. */
    val releaseInfo: String?,
    /** 0..1. */
    val confidence: Double,
)

/** What a provider will send, so the app can show it before asking for consent. */
data class RecognitionRequest(val provider: String, val sends: String)

/**
 * Song identification without uploading audio: MusicBrainz text search (title, artist, length) and,
 * where a Chromaprint fingerprint is available and the user has entered an AcoustID API key, an
 * AcoustID fingerprint lookup. Results are only suggestions for the metadata editor.
 */
object Recognition {
    const val USER_AGENT = "Seemless/1.2 ( https://github.com/MEGAIDEATH/seemless )"

    fun musicBrainzRequest(title: String?, artist: String?) =
        RecognitionRequest("MusicBrainz", "the song's title" + (if (!artist.isNullOrBlank()) " and artist" else "") + " and its length, as text")

    fun acoustIdRequest() = RecognitionRequest("AcoustID", "an acoustic fingerprint (a short code computed from the sound, not the audio itself), the song's length and your AcoustID key")

    // ------------------------------------------------------------------ MusicBrainz

    fun musicBrainzUrl(title: String, artist: String?, durationMs: Long?): String {
        fun esc(s: String) = s.replace(Regex("""([+\-&|!(){}\[\]^"~*?:\\/])"""), "\\\\$1")
        val q = buildString {
            append("recording:\"").append(esc(title)).append('"')
            if (!artist.isNullOrBlank()) append(" AND artist:\"").append(esc(artist)).append('"')
            if (durationMs != null && durationMs > 0) append(" AND dur:[").append(durationMs - 6000).append(" TO ").append(durationMs + 6000).append(']')
        }
        return "https://musicbrainz.org/ws/2/recording/?fmt=json&limit=10&query=" + URLEncoder.encode(q, "UTF-8")
    }

    @Suppress("UNCHECKED_CAST")
    fun parseMusicBrainz(json: String, durationMs: Long?): List<RecognitionMatch> {
        val root = JsonObj(Json.parse(json) as Map<String, Any?>)
        val out = ArrayList<RecognitionMatch>()
        for (r in root.objects("recordings")) {
            val id = r.str("id") ?: continue
            val title = r.str("title") ?: continue
            val artist = r.objects("artist-credit").joinToString("") { (it.str("name") ?: it.obj("artist")?.str("name") ?: "") + (it.str("joinphrase") ?: "") }.ifBlank { null }
            var score = (r.int("score") ?: 0) / 100.0
            val len = r.long("length")
            if (durationMs != null && durationMs > 0 && len != null) score *= (1 - (abs(len - durationMs) / 30_000.0).coerceIn(0.0, 0.5))
            val releases = r.objects("releases").ifEmpty { listOf(JsonObj(emptyMap())) }
            for (rel in releases.take(3)) {
                val date = rel.str("date")
                val track = rel.objects("media").firstOrNull()?.objects("track")?.firstOrNull()?.str("number")?.toIntOrNull()
                out += RecognitionMatch(
                    "MusicBrainz", title, artist, rel.str("title"), date?.take(4)?.toIntOrNull(), track, id, rel.str("id"),
                    listOfNotNull(rel.str("title"), rel.str("country"), date).joinToString(" · ").ifBlank { null }, score,
                )
            }
        }
        return out.sortedByDescending { it.confidence }.distinctBy { it.recordingId + "|" + it.releaseId }.take(12)
    }

    // ------------------------------------------------------------------ AcoustID

    const val ACOUSTID_URL = "https://api.acoustid.org/v2/lookup"

    fun acoustIdBody(clientKey: String, fingerprint: String, durationSec: Int): String =
        "client=" + URLEncoder.encode(clientKey, "UTF-8") + "&meta=recordings+releases+compress&duration=$durationSec&fingerprint=" + URLEncoder.encode(fingerprint, "UTF-8")

    @Suppress("UNCHECKED_CAST")
    fun parseAcoustId(json: String): List<RecognitionMatch> {
        val root = JsonObj(Json.parse(json) as Map<String, Any?>)
        if (root.str("status") != "ok") throw IllegalStateException(root.obj("error")?.str("message") ?: "AcoustID lookup failed")
        val out = ArrayList<RecognitionMatch>()
        for (res in root.objects("results")) {
            val score = res.double("score") ?: 0.0
            for (rec in res.objects("recordings")) {
                val id = rec.str("id") ?: continue
                val title = rec.str("title") ?: continue
                val artist = rec.objects("artists").joinToString("") { (it.str("name") ?: "") + (it.str("joinphrase") ?: "") }.ifBlank { null }
                val releases = rec.objects("releases").ifEmpty { listOf(JsonObj(emptyMap())) }
                for (rel in releases.take(3)) {
                    val d = rel.obj("date")
                    val year = d?.int("year")
                    val track = rel.objects("mediums").firstOrNull()?.objects("tracks")?.firstOrNull()?.int("position")
                    out += RecognitionMatch("AcoustID", title, artist, rel.str("title"), year, track, id, rel.str("id"),
                        listOfNotNull(rel.str("title"), rel.str("country"), year?.toString()).joinToString(" · ").ifBlank { null }, score)
                }
            }
        }
        return out.sortedByDescending { it.confidence }.distinctBy { it.recordingId + "|" + it.releaseId }.take(12)
    }

    /** Parses `fpcalc -json` output (Chromaprint's command-line tool) into fingerprint and seconds. */
    @Suppress("UNCHECKED_CAST")
    fun parseFpcalc(json: String): Pair<String, Int>? = runCatching {
        val o = JsonObj(Json.parse(json) as Map<String, Any?>)
        (o.str("fingerprint") ?: return null) to (o.double("duration") ?: return null).toInt()
    }.getOrNull()

    // ------------------------------------------------------------------ network (only when the user asks)

    private var lastMusicBrainz = 0L

    /** GET (or POST with [form]) and the response text; MusicBrainz requests are spaced 1.1 s apart. */
    @Synchronized
    fun fetch(url: String, form: String? = null): String {
        if ("musicbrainz.org" in url) {
            val wait = 1100 - (System.currentTimeMillis() - lastMusicBrainz)
            if (wait > 0) Thread.sleep(wait)
            lastMusicBrainz = System.currentTimeMillis()
        }
        val c = URL(url).openConnection() as HttpURLConnection
        c.setRequestProperty("User-Agent", USER_AGENT)
        c.setRequestProperty("Accept", "application/json")
        c.connectTimeout = 10_000; c.readTimeout = 15_000
        if (form != null) {
            c.requestMethod = "POST"; c.doOutput = true
            c.setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
            c.outputStream.use { it.write(form.toByteArray()) }
        }
        val code = c.responseCode
        val text = (if (code in 200..299) c.inputStream else c.errorStream)?.use { it.readBytes().toString(Charsets.UTF_8) } ?: ""
        if (code !in 200..299 && !text.trimStart().startsWith("{")) throw IllegalStateException("HTTP $code")
        return text
    }
}
