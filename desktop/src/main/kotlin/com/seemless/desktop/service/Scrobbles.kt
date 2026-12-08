package com.seemless.desktop.service

import com.seemless.core.recap.ListenRecord
import com.seemless.core.scrobble.LastFmClient
import com.seemless.core.scrobble.ListenBrainzClient
import com.seemless.core.scrobble.QueuedScrobble
import com.seemless.core.scrobble.Scrobble
import com.seemless.core.scrobble.ScrobbleDispatcher
import com.seemless.core.scrobble.ScrobbleRules
import com.seemless.core.scrobble.ScrobbleService
import com.seemless.core.scrobble.ScrobbleStore
import com.seemless.core.scrobble.UrlConnectionTransport
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Stores secrets with the operating system's protection where it is available:
 *  - Windows: DPAPI (current user), through PowerShell's ProtectedData;
 *  - Linux: the Secret Service (GNOME Keyring / KWallet) through `secret-tool` when installed;
 *  - otherwise: AES-GCM with a random key kept in a file only the user can read (this protects
 *    exported or backed-up settings, not against other programs running as the same user).
 */
class CredentialStore(private val dir: File) {
    private val cache = HashMap<String, String?>()
    val mechanism: String
    private val windows = System.getProperty("os.name").lowercase().contains("win")
    private val secretTool = !windows && runCatching { ProcessBuilder("secret-tool", "--version").redirectErrorStream(true).start().waitFor(3, TimeUnit.SECONDS) }.getOrDefault(false) &&
        System.getenv("SEEMLESS_NO_KEYRING") == null

    init {
        dir.mkdirs()
        mechanism = when { windows -> "Windows DPAPI"; secretTool -> "Secret Service (keyring)"; else -> "encrypted file (user-only permissions)" }
    }

    fun get(name: String): String? = synchronized(cache) {
        cache.getOrPut(name) { runCatching { read(name) }.getOrNull() }
    }

    fun put(name: String, value: String?) = synchronized(cache) {
        cache[name] = value
        runCatching { write(name, value) }
    }

    private fun file(name: String) = File(dir, "$name.secret")

    private fun read(name: String): String? = when {
        windows -> file(name).takeIf { it.isFile }?.readText()?.let { ps("[Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String('$it'), \$null, 'CurrentUser'))") }
        secretTool -> run(listOf("secret-tool", "lookup", "application", "seemless", "name", name))?.takeIf { it.isNotEmpty() }
        else -> file(name).takeIf { it.isFile }?.readText()?.let(::decrypt)
    }

    private fun write(name: String, value: String?) {
        if (value == null) {
            file(name).delete()
            if (secretTool) run(listOf("secret-tool", "clear", "application", "seemless", "name", name))
            return
        }
        when {
            windows -> {
                val b64 = Base64.getEncoder().encodeToString(value.toByteArray())
                ps("Add-Type -AssemblyName System.Security; [Convert]::ToBase64String([Security.Cryptography.ProtectedData]::Protect([Convert]::FromBase64String('$b64'), \$null, 'CurrentUser'))")
                    ?.let { file(name).writeText(it) }
            }
            secretTool -> {
                val p = ProcessBuilder("secret-tool", "store", "--label=Seemless $name", "application", "seemless", "name", name).start()
                p.outputStream.use { it.write(value.toByteArray()) }
                p.waitFor(5, TimeUnit.SECONDS)
            }
            else -> file(name).also { it.writeText(encrypt(value)); restrict(it) }
        }
    }

    private fun ps(script: String): String? = run(listOf("powershell", "-NoProfile", "-NonInteractive", "-Command", "Add-Type -AssemblyName System.Security; $script"))

    private fun run(cmd: List<String>): String? = runCatching {
        val p = ProcessBuilder(cmd).redirectErrorStream(false).start()
        val out = p.inputStream.bufferedReader().readText().trim()
        if (!p.waitFor(10, TimeUnit.SECONDS) || p.exitValue() != 0) null else out
    }.getOrNull()

    private fun key(): ByteArray {
        val f = File(dir, "key")
        if (!f.isFile) { f.writeBytes(ByteArray(32).also { SecureRandom().nextBytes(it) }); restrict(f) }
        return f.readBytes()
    }

    private fun restrict(f: File) = runCatching { Files.setPosixFilePermissions(f.toPath(), PosixFilePermissions.fromString("rw-------")) }

    private fun encrypt(v: String): String {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, SecretKeySpec(key(), "AES"), GCMParameterSpec(128, iv)) }
        return Base64.getEncoder().encodeToString(iv + c.doFinal(v.toByteArray()))
    }

    private fun decrypt(s: String): String {
        val raw = Base64.getDecoder().decode(s)
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, SecretKeySpec(key(), "AES"), GCMParameterSpec(128, raw, 0, 12)) }
        return String(c.doFinal(raw, 12, raw.size - 12))
    }
}

/** Opt-in Last.fm and ListenBrainz scrobbling on the desktop (same rules and queue as Android). */
class Scrobbles(private val db: Database, val credentials: CredentialStore, lastFmBase: String = "https://ws.audioscrobbler.com/2.0/", lbBase: String = "https://api.listenbrainz.org") {
    private val http = UrlConnectionTransport(userAgent = "Seemless/1.1.0 (desktop)")
    private val lb = ListenBrainzClient(http, lbBase, "1.1.0")
    private val lfBase = lastFmBase
    private val exec = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "SeemlessScrobble").apply { isDaemon = true } }
    @Volatile var lastError: String? = null; private set

    init { exec.scheduleWithFixedDelay({ runCatching { flushNow() } }, 30, 60, TimeUnit.SECONDS) }

    var lastFmEnabled: Boolean
        get() = db.flag("lastfm_enabled", false)
        set(v) = db.setSetting("lastfm_enabled", v.toString())
    var listenBrainzEnabled: Boolean
        get() = db.flag("listenbrainz_enabled", false)
        set(v) = db.setSetting("listenbrainz_enabled", v.toString())

    val lastFmUser get() = credentials.get("lastfm_user").takeIf { credentials.get("lastfm_session") != null }
    val listenBrainzUser get() = credentials.get("listenbrainz_user").takeIf { credentials.get("listenbrainz_token") != null }
    val lastFmPending get() = credentials.get("lastfm_token") != null

    private fun key(): Pair<String, String>? {
        val k = credentials.get("lastfm_api_key") ?: System.getenv("SEEMLESS_LASTFM_API_KEY") ?: BuildKeys.lastFmKey
        val s = credentials.get("lastfm_api_secret") ?: System.getenv("SEEMLESS_LASTFM_API_SECRET") ?: BuildKeys.lastFmSecret
        return if (!k.isNullOrBlank() && !s.isNullOrBlank()) k to s else null
    }
    val lastFmAvailable get() = key() != null
    private fun lastFm() = key()?.let { (k, s) -> LastFmClient(k, s, http, lfBase) }

    fun setLastFmApiKey(k: String, s: String) { credentials.put("lastfm_api_key", k.trim()); credentials.put("lastfm_api_secret", s.trim()) }

    fun startLastFmAuth(): Result<String> = runCatching {
        val c = lastFm() ?: error("No Last.fm API key is configured.")
        val t = c.getToken(); credentials.put("lastfm_token", t); c.authUrl(t)
    }.onFailure { lastError = it.message }

    fun completeLastFmAuth(): Result<String> = runCatching {
        val c = lastFm() ?: error("No Last.fm API key is configured.")
        val s = c.getSession(credentials.get("lastfm_token") ?: error("Start the connection first."))
        credentials.put("lastfm_session", s.key); credentials.put("lastfm_user", s.userName); credentials.put("lastfm_token", null)
        lastFmEnabled = true; lastError = null; s.userName
    }.onFailure { lastError = if (it is LastFmClient.ApiError && it.code == 14) "Approve Seemless on last.fm first." else it.message }

    fun connectListenBrainz(token: String): Result<String> = runCatching {
        val u = lb.validateToken(token.trim()) ?: error("ListenBrainz did not accept this token.")
        credentials.put("listenbrainz_token", token.trim()); credentials.put("listenbrainz_user", u); listenBrainzEnabled = true; lastError = null; u
    }.onFailure { lastError = it.message }

    fun disconnect(s: ScrobbleService) {
        when (s) {
            ScrobbleService.LASTFM -> { credentials.put("lastfm_session", null); credentials.put("lastfm_user", null); credentials.put("lastfm_token", null); lastFmEnabled = false }
            ScrobbleService.LISTENBRAINZ -> { credentials.put("listenbrainz_token", null); credentials.put("listenbrainz_user", null); listenBrainzEnabled = false }
        }
        db.update("DELETE FROM scrobble_queue WHERE service = ?", s.name)
    }

    private fun active(): List<ScrobbleService> = buildList {
        if (lastFmEnabled && credentials.get("lastfm_session") != null && key() != null) add(ScrobbleService.LASTFM)
        if (listenBrainzEnabled && credentials.get("listenbrainz_token") != null) add(ScrobbleService.LISTENBRAINZ)
    }

    fun enqueue(r: ListenRecord, trackNumber: Int?) {
        if (r.artist.isNullOrBlank() || !ScrobbleRules.eligible(r.durationMs, r.listenedMs)) return
        val services = active()
        for (s in services) db.update("INSERT OR IGNORE INTO scrobble_queue(service, listenId, artist, track, album, albumArtist, durationMs, trackNumber, timestampSec) VALUES (?,?,?,?,?,?,?,?,?)",
            s.name, r.id, r.artist, r.title, r.album, r.albumArtist, r.durationMs, trackNumber, r.startedAt / 1000)
        if (services.isNotEmpty()) exec.execute { runCatching { flushNow() } }
    }

    fun nowPlaying(t: DTrack) {
        val a = t.artist?.takeIf { it.isNotBlank() } ?: return
        val s = Scrobble("now", a, t.title, t.album, t.albumArtist, t.durationMs, t.trackNumber, System.currentTimeMillis() / 1000)
        exec.execute {
            for (svc in active()) runCatching {
                when (svc) {
                    ScrobbleService.LASTFM -> lastFm()?.updateNowPlaying(credentials.get("lastfm_session")!!, s)
                    ScrobbleService.LISTENBRAINZ -> lb.playingNow(credentials.get("listenbrainz_token")!!, s)
                }
            }
        }
    }

    fun pending(s: ScrobbleService): Int = db.one("SELECT COUNT(*) FROM scrobble_queue WHERE service = ? AND state = 0", s.name) { it.getInt(1) } ?: 0

    private val store = object : ScrobbleStore {
        override fun due(service: ScrobbleService, nowMs: Long, limit: Int) = db.query(
            "SELECT id, listenId, artist, track, album, albumArtist, durationMs, trackNumber, timestampSec, attempts FROM scrobble_queue WHERE service = ? AND state = 0 AND nextAttemptAt <= ? ORDER BY timestampSec LIMIT ?",
            service.name, nowMs, limit) {
            QueuedScrobble(it.getLong(1), service, Scrobble(it.getString(2), it.getString(3), it.getString(4), it.getString(5), it.getString(6), it.getLong(7),
                it.getInt(8).takeIf { _ -> !it.wasNull() }, it.getLong(9)), it.getInt(10))
        }
        override fun markSent(ids: List<Long>) { ids.forEach { db.update("UPDATE scrobble_queue SET state = 1, lastError = NULL WHERE id = ?", it) } }
        override fun markRetry(ids: List<Long>, attempts: Int, nextAttemptAt: Long, error: String) { ids.forEach { db.update("UPDATE scrobble_queue SET attempts = ?, nextAttemptAt = ?, lastError = ? WHERE id = ?", attempts, nextAttemptAt, error, it) } }
        override fun markRejected(ids: List<Long>, error: String) { ids.forEach { db.update("UPDATE scrobble_queue SET state = 2, lastError = ? WHERE id = ?", error, it) } }
    }

    @Synchronized
    fun flushNow() {
        val d = ScrobbleDispatcher(store)
        for (svc in active()) {
            val r = when (svc) {
                ScrobbleService.LASTFM -> { val c = lastFm()!!; val sk = credentials.get("lastfm_session")!!; d.flush(svc, { c.scrobble(sk, it) }, 50) }
                ScrobbleService.LISTENBRAINZ -> { val tok = credentials.get("listenbrainz_token")!!; d.flush(svc, { lb.submit(tok, it) }, 100) }
            }
            if (r.authFailed) {
                if (svc == ScrobbleService.LASTFM) credentials.put("lastfm_session", null) else credentials.put("listenbrainz_token", null)
                lastError = "${svc.title} needs to be connected again: ${r.lastError}"
            } else if (r.lastError != null) lastError = r.lastError
        }
    }

    fun shutdown() = exec.shutdownNow()
}

/** Last.fm API credentials injected at build time (never stored in the repository). */
object BuildKeys {
    val lastFmKey: String? = BuildKeys::class.java.getResourceAsStream("/lastfm.properties")?.use { java.util.Properties().apply { load(it) }.getProperty("key") }
    val lastFmSecret: String? = BuildKeys::class.java.getResourceAsStream("/lastfm.properties")?.use { java.util.Properties().apply { load(it) }.getProperty("secret") }
}
