package com.seemless.core.scrobble

import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import kotlin.math.min

enum class ScrobbleService(val title: String) { LASTFM("Last.fm"), LISTENBRAINZ("ListenBrainz") }

/** One listen to submit. [timestampSec] is when playback of the track started (UTC). */
data class Scrobble(
    val listenId: String,
    val artist: String,
    val track: String,
    val album: String?,
    val albumArtist: String?,
    val durationMs: Long,
    val trackNumber: Int?,
    val timestampSec: Long,
)

/**
 * Eligibility, as both services define it: the track is longer than 30 seconds and was played for
 * at least half its length or for 4 minutes, whichever comes first. A seamless repeat counts each
 * full pass through the song as one listen.
 */
object ScrobbleRules {
    const val MIN_TRACK_MS = 30_000L
    const val MAX_REQUIRED_MS = 240_000L

    fun eligible(durationMs: Long, listenedMs: Long): Boolean =
        durationMs > MIN_TRACK_MS && listenedMs >= min(durationMs / 2, MAX_REQUIRED_MS)

    /** Delay before retry number [attempt] (1-based): 30 s doubling up to 6 hours. */
    fun backoffMs(attempt: Int): Long = min(30_000L shl (attempt - 1).coerceIn(0, 20), 6 * 3_600_000L)
}

sealed interface SubmitResult {
    data class Accepted(val ignored: Int = 0) : SubmitResult
    /** Temporary problem (network, server, rate limit): keep queued and retry later. */
    data class RetryLater(val reason: String) : SubmitResult
    /** The service will never accept these (bad data): drop them. */
    data class Rejected(val reason: String) : SubmitResult
    /** The stored session/token is no longer valid: the user must reconnect. */
    data class AuthFailed(val reason: String) : SubmitResult
}

data class HttpResult(val code: Int, val body: String)

interface HttpTransport {
    fun request(method: String, url: String, headers: Map<String, String>, body: ByteArray?, contentType: String?): HttpResult
}

/** java.net based transport (works on Android and desktop JVMs). */
class UrlConnectionTransport(private val timeoutMs: Int = 15_000, private val userAgent: String = "Seemless") : HttpTransport {
    override fun request(method: String, url: String, headers: Map<String, String>, body: ByteArray?, contentType: String?): HttpResult {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.requestMethod = method
            c.connectTimeout = timeoutMs; c.readTimeout = timeoutMs
            c.setRequestProperty("User-Agent", userAgent)
            headers.forEach { (k, v) -> c.setRequestProperty(k, v) }
            if (body != null) {
                c.doOutput = true
                contentType?.let { c.setRequestProperty("Content-Type", it) }
                c.outputStream.use { it.write(body) }
            }
            val code = c.responseCode
            val text = (if (code >= 400) c.errorStream else c.inputStream)?.use { it.readBytes().toString(Charsets.UTF_8) }.orEmpty()
            return HttpResult(code, text)
        } finally { c.disconnect() }
    }
}

/**
 * Last.fm Scrobbling API 2.0: desktop-style web authentication (auth.getToken, the user approves
 * at last.fm, auth.getSession), track.updateNowPlaying and batched track.scrobble (50 per call).
 * Every call is signed with the API secret (md5 of the sorted parameters + secret).
 */
class LastFmClient(
    private val apiKey: String,
    private val apiSecret: String,
    private val http: HttpTransport,
    private val base: String = "https://ws.audioscrobbler.com/2.0/",
) {
    data class Session(val userName: String, val key: String)

    fun getToken(): String {
        val r = call("auth.getToken", emptyMap(), post = false)
        return r.str("token") ?: throw IOException("Last.fm did not return a token")
    }

    fun authUrl(token: String) = "https://www.last.fm/api/auth/?api_key=${enc(apiKey)}&token=${enc(token)}"

    /** Fails (error 14) until the user has approved the token in the browser. */
    fun getSession(token: String): Session {
        val s = call("auth.getSession", mapOf("token" to token), post = false).obj("session") ?: throw IOException("Last.fm did not return a session")
        return Session(s.str("name") ?: "", s.str("key") ?: throw IOException("Last.fm session has no key"))
    }

    fun updateNowPlaying(sessionKey: String, s: Scrobble): SubmitResult = submit {
        call("track.updateNowPlaying", buildMap {
            put("sk", sessionKey); put("artist", s.artist); put("track", s.track)
            s.album?.let { put("album", it) }; s.albumArtist?.let { put("albumArtist", it) }
            if (s.durationMs > 0) put("duration", (s.durationMs / 1000).toString())
            s.trackNumber?.let { put("trackNumber", it.toString()) }
        }, post = true)
        SubmitResult.Accepted()
    }

    fun scrobble(sessionKey: String, batch: List<Scrobble>): SubmitResult {
        require(batch.size in 1..50)
        val p = HashMap<String, String>()
        p["sk"] = sessionKey
        batch.forEachIndexed { i, s ->
            p["artist[$i]"] = s.artist; p["track[$i]"] = s.track; p["timestamp[$i]"] = s.timestampSec.toString()
            s.album?.let { p["album[$i]"] = it }; s.albumArtist?.let { p["albumArtist[$i]"] = it }
            if (s.durationMs > 0) p["duration[$i]"] = (s.durationMs / 1000).toString()
            s.trackNumber?.let { p["trackNumber[$i]"] = it.toString() }
        }
        return submit {
            val r = call("track.scrobble", p, post = true)
            val ignored = r.obj("scrobbles")?.obj("@attr")?.int("ignored") ?: 0
            SubmitResult.Accepted(ignored)
        }
    }

    class ApiError(val code: Int, message: String) : IOException(message)

    private inline fun submit(block: () -> SubmitResult): SubmitResult = try { block() } catch (e: ApiError) {
        when (e.code) {
            9, 4, 14 -> SubmitResult.AuthFailed(e.message ?: "Authentication failed")
            11, 16, 29, 8 -> SubmitResult.RetryLater(e.message ?: "Last.fm is temporarily unavailable")
            else -> SubmitResult.Rejected(e.message ?: "Rejected by Last.fm")
        }
    } catch (e: IOException) { SubmitResult.RetryLater(e.message ?: "Network error") }

    /** md5 over the parameters sorted by name (each name followed by its value) and the secret. */
    fun signature(params: Map<String, String>): String {
        val sb = StringBuilder()
        for (k in params.keys.sorted()) if (k != "format" && k != "callback") sb.append(k).append(params[k])
        sb.append(apiSecret)
        return MessageDigest.getInstance("MD5").digest(sb.toString().toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    @Suppress("UNCHECKED_CAST")
    private fun call(method: String, params: Map<String, String>, post: Boolean): JsonObj {
        val all = LinkedHashMap(params); all["method"] = method; all["api_key"] = apiKey
        all["api_sig"] = signature(all); all["format"] = "json"
        val form = all.entries.joinToString("&") { "${enc(it.key)}=${enc(it.value)}" }
        val res = if (post) http.request("POST", base, emptyMap(), form.toByteArray(Charsets.UTF_8), "application/x-www-form-urlencoded; charset=utf-8")
        else http.request("GET", "$base?$form", emptyMap(), null, null)
        val json = (runCatching { Json.parse(res.body) }.getOrNull() as? Map<String, Any?>)?.let(::JsonObj)
        val err = json?.int("error")
        if (err != null) throw ApiError(err, json.str("message") ?: "Last.fm error $err")
        if (res.code >= 500) throw ApiError(16, "Last.fm server error ${res.code}")
        if (res.code >= 400 || json == null) throw ApiError(-res.code, "Last.fm HTTP ${res.code}")
        return json
    }

    private fun enc(s: String) = URLEncoder.encode(s, "UTF-8")
}

/** ListenBrainz API: user token authentication, submit-listens (single, import, playing_now). */
class ListenBrainzClient(
    private val http: HttpTransport,
    private val base: String = "https://api.listenbrainz.org",
    private val clientVersion: String = "1.1.0",
) {
    /** Returns the user name for a valid token, null for an invalid one; throws on network errors. */
    @Suppress("UNCHECKED_CAST")
    fun validateToken(token: String): String? {
        val r = http.request("GET", "$base/1/validate-token", mapOf("Authorization" to "Token $token"), null, null)
        if (r.code >= 500) throw IOException("ListenBrainz server error ${r.code}")
        val o = (runCatching { Json.parse(r.body) }.getOrNull() as? Map<String, Any?>)?.let(::JsonObj) ?: return null
        return if (o.bool("valid") == true) o.str("user_name") else null
    }

    fun playingNow(token: String, s: Scrobble): SubmitResult = post(token, "playing_now", listOf(s), withTimestamp = false)

    /** Up to 1000 listens per call; a single listen uses listen_type "single". */
    fun submit(token: String, batch: List<Scrobble>): SubmitResult {
        require(batch.size in 1..1000)
        return post(token, if (batch.size == 1) "single" else "import", batch, withTimestamp = true)
    }

    fun payload(type: String, batch: List<Scrobble>, withTimestamp: Boolean): String = Json.write(linkedMapOf(
        "listen_type" to type,
        "payload" to batch.map { s ->
            linkedMapOf<String, Any?>().apply {
                if (withTimestamp) put("listened_at", s.timestampSec)
                put("track_metadata", linkedMapOf<String, Any?>(
                    "artist_name" to s.artist, "track_name" to s.track,
                ).apply {
                    s.album?.let { put("release_name", it) }
                    put("additional_info", linkedMapOf<String, Any?>(
                        "media_player" to "Seemless", "submission_client" to "Seemless", "submission_client_version" to clientVersion,
                    ).apply {
                        if (s.durationMs > 0) put("duration_ms", s.durationMs)
                        s.trackNumber?.let { put("tracknumber", it) }
                        s.albumArtist?.let { put("release_artist_name", it) }
                    })
                })
            }
        },
    ), indent = null)

    private fun post(token: String, type: String, batch: List<Scrobble>, withTimestamp: Boolean): SubmitResult = try {
        val r = http.request("POST", "$base/1/submit-listens", mapOf("Authorization" to "Token $token"),
            payload(type, batch, withTimestamp).toByteArray(Charsets.UTF_8), "application/json")
        when {
            r.code in 200..299 -> SubmitResult.Accepted()
            r.code == 401 -> SubmitResult.AuthFailed("ListenBrainz rejected the token")
            r.code == 429 || r.code >= 500 -> SubmitResult.RetryLater("ListenBrainz HTTP ${r.code}")
            else -> SubmitResult.Rejected("ListenBrainz HTTP ${r.code}: ${r.body.take(200)}")
        }
    } catch (e: IOException) { SubmitResult.RetryLater(e.message ?: "Network error") }
}

/** A queued listen in the platform's database. */
data class QueuedScrobble(val id: Long, val service: ScrobbleService, val scrobble: Scrobble, val attempts: Int)

/** Persistent queue operations (Room on Android, SQLite on desktop). */
interface ScrobbleStore {
    fun due(service: ScrobbleService, nowMs: Long, limit: Int): List<QueuedScrobble>
    fun markSent(ids: List<Long>)
    fun markRetry(ids: List<Long>, attempts: Int, nextAttemptAt: Long, error: String)
    fun markRejected(ids: List<Long>, error: String)
}

data class FlushReport(val sent: Int, val rejected: Int, val retrying: Int, val authFailed: Boolean, val lastError: String?)

/**
 * Sends due listens in batches. Each listen keeps its original timestamp, so a batch that reached the
 * service before the connection dropped is recognised as a duplicate when it is sent again (both
 * services de-duplicate on track + timestamp), and nothing is ever counted twice.
 */
class ScrobbleDispatcher(private val store: ScrobbleStore, private val clock: () -> Long = System::currentTimeMillis) {
    fun flush(service: ScrobbleService, send: (List<Scrobble>) -> SubmitResult, batchSize: Int): FlushReport {
        var sent = 0; var rejected = 0; var retrying = 0; var lastError: String? = null
        while (true) {
            val due = store.due(service, clock(), batchSize)
            if (due.isEmpty()) break
            when (val r = send(due.map { it.scrobble })) {
                is SubmitResult.Accepted -> { store.markSent(due.map { it.id }); sent += due.size }
                is SubmitResult.Rejected -> {
                    if (due.size > 1) {
                        // find the bad one: send individually
                        for (q in due) when (val one = send(listOf(q.scrobble))) {
                            is SubmitResult.Accepted -> { store.markSent(listOf(q.id)); sent++ }
                            is SubmitResult.Rejected -> { store.markRejected(listOf(q.id), one.reason); rejected++ }
                            is SubmitResult.RetryLater -> { retry(listOf(q), one.reason); retrying++; return FlushReport(sent, rejected, retrying, false, one.reason) }
                            is SubmitResult.AuthFailed -> return FlushReport(sent, rejected, retrying, true, one.reason)
                        }
                    } else { store.markRejected(due.map { it.id }, r.reason); rejected += due.size }
                    lastError = r.reason
                }
                is SubmitResult.RetryLater -> { retry(due, r.reason); retrying += due.size; return FlushReport(sent, rejected, retrying, false, r.reason) }
                is SubmitResult.AuthFailed -> return FlushReport(sent, rejected, retrying, true, r.reason)
            }
        }
        return FlushReport(sent, rejected, retrying, false, lastError)
    }

    private fun retry(items: List<QueuedScrobble>, reason: String) {
        val attempts = (items.maxOfOrNull { it.attempts } ?: 0) + 1
        store.markRetry(items.map { it.id }, attempts, clock() + ScrobbleRules.backoffMs(attempts), reason)
    }
}
