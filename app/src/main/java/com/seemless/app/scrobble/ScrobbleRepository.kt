package com.seemless.app.scrobble

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.seemless.app.BuildConfig
import com.seemless.app.SeemlessApp
import com.seemless.app.data.db.ScrobbleQueueEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.core.recap.ListenRecord
import com.seemless.core.scrobble.FlushReport
import com.seemless.core.scrobble.LastFmClient
import com.seemless.core.scrobble.ListenBrainzClient
import com.seemless.core.scrobble.QueuedScrobble
import com.seemless.core.scrobble.Scrobble
import com.seemless.core.scrobble.ScrobbleDispatcher
import com.seemless.core.scrobble.ScrobbleRules
import com.seemless.core.scrobble.ScrobbleService
import com.seemless.core.scrobble.ScrobbleStore
import com.seemless.core.scrobble.UrlConnectionTransport
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import java.security.KeyStore
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Secrets (Last.fm session key, ListenBrainz token, a user-supplied Last.fm API key) encrypted with
 * an AES-GCM key that never leaves the Android Keystore.
 */
class CredentialStore(context: Context) {
    private val prefs: SharedPreferences = context.getSharedPreferences("seemless_credentials", Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
        return gen.generateKey()
    }

    fun put(name: String, value: String?) {
        if (value == null) { prefs.edit().remove(name).apply(); return }
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val enc = c.doFinal(value.toByteArray(Charsets.UTF_8))
        prefs.edit().putString(name, Base64.encodeToString(c.iv + enc, Base64.NO_WRAP)).apply()
    }

    fun get(name: String): String? = runCatching {
        val raw = Base64.decode(prefs.getString(name, null) ?: return null, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw, 0, 12)) }
        String(c.doFinal(raw, 12, raw.size - 12), Charsets.UTF_8)
    }.getOrNull()

    private companion object { const val ALIAS = "seemless-credentials" }
}

data class ScrobbleAccounts(
    val lastFmUser: String? = null,
    val lastFmAvailable: Boolean = false,
    val lastFmPendingAuth: Boolean = false,
    val listenBrainzUser: String? = null,
    val lastError: String? = null,
)

/**
 * Opt-in scrobbling to Last.fm and ListenBrainz. Nothing is queued or sent for a service until the
 * user has connected it and switched it on. Eligible listens are queued in the database first and
 * sent by a WorkManager job that only runs with a network connection, so listens made offline or
 * before a crash are sent later, once.
 */
class ScrobbleRepository(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
    endpoints: Endpoints = Endpoints(),
) {
    data class Endpoints(val lastFm: String = "https://ws.audioscrobbler.com/2.0/", val listenBrainz: String = "https://api.listenbrainz.org")

    val credentials = CredentialStore(context)
    private val http = UrlConnectionTransport(userAgent = "Seemless/${BuildConfig.VERSION_NAME}")
    private val lb = ListenBrainzClient(http, endpoints.listenBrainz, BuildConfig.VERSION_NAME)
    private val lastFmBase = endpoints.lastFm
    private val _accounts = MutableStateFlow(load())
    val accounts: StateFlow<ScrobbleAccounts> = _accounts

    private fun lastFmKey(): Pair<String, String>? {
        val k = credentials.get(K_API_KEY) ?: BuildConfig.LASTFM_API_KEY.takeIf { it.isNotBlank() }
        val s = credentials.get(K_API_SECRET) ?: BuildConfig.LASTFM_API_SECRET.takeIf { it.isNotBlank() }
        return if (k != null && s != null) k to s else null
    }

    private fun lastFm(): LastFmClient? = lastFmKey()?.let { (k, s) -> LastFmClient(k, s, http, lastFmBase) }

    private fun load() = ScrobbleAccounts(
        lastFmUser = credentials.get(K_LASTFM_USER).takeIf { credentials.get(K_LASTFM_SESSION) != null },
        lastFmAvailable = lastFmKey() != null,
        lastFmPendingAuth = credentials.get(K_LASTFM_TOKEN) != null,
        listenBrainzUser = credentials.get(K_LB_USER).takeIf { credentials.get(K_LB_TOKEN) != null },
    )

    private fun refresh(error: String? = null) { _accounts.value = load().copy(lastError = error) }

    /** For builds without a Last.fm API key: the user's own key from last.fm/api/account/create. */
    fun setLastFmApiKey(key: String?, secret: String?) {
        credentials.put(K_API_KEY, key?.trim()?.takeIf { it.isNotEmpty() }); credentials.put(K_API_SECRET, secret?.trim()?.takeIf { it.isNotEmpty() }); refresh()
    }

    /** Step 1: returns the last.fm page where the user approves Seemless. */
    suspend fun startLastFmAuth(): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val c = lastFm() ?: error("No Last.fm API key is configured.")
            val token = c.getToken()
            credentials.put(K_LASTFM_TOKEN, token); refresh()
            c.authUrl(token)
        }.onFailure { refresh(it.message) }
    }

    /** Step 2, after approving in the browser. */
    suspend fun completeLastFmAuth(): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val c = lastFm() ?: error("No Last.fm API key is configured.")
            val token = credentials.get(K_LASTFM_TOKEN) ?: error("Start the connection first.")
            val s = c.getSession(token)
            credentials.put(K_LASTFM_SESSION, s.key); credentials.put(K_LASTFM_USER, s.userName); credentials.put(K_LASTFM_TOKEN, null)
            settings.update { it.copy(lastFmEnabled = true) }
            refresh(); s.userName
        }.onFailure { refresh(if (it is LastFmClient.ApiError && it.code == 14) "Approve Seemless on last.fm first, then try again." else it.message) }
    }

    suspend fun connectListenBrainz(token: String): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val user = lb.validateToken(token.trim()) ?: error("ListenBrainz did not accept this token.")
            credentials.put(K_LB_TOKEN, token.trim()); credentials.put(K_LB_USER, user)
            settings.update { it.copy(listenBrainzEnabled = true) }
            refresh(); user
        }.onFailure { refresh(it.message) }
    }

    /** Removes the stored session/token and the service's queued listens. */
    suspend fun disconnect(service: ScrobbleService) = withContext(Dispatchers.IO) {
        when (service) {
            ScrobbleService.LASTFM -> { credentials.put(K_LASTFM_SESSION, null); credentials.put(K_LASTFM_USER, null); credentials.put(K_LASTFM_TOKEN, null); settings.update { it.copy(lastFmEnabled = false) } }
            ScrobbleService.LISTENBRAINZ -> { credentials.put(K_LB_TOKEN, null); credentials.put(K_LB_USER, null); settings.update { it.copy(listenBrainzEnabled = false) } }
        }
        db.scrobbles().clear(service.name)
        refresh()
    }

    private suspend fun activeServices(): List<ScrobbleService> {
        val s = settings.current()
        return buildList {
            if (s.lastFmEnabled && credentials.get(K_LASTFM_SESSION) != null && lastFmKey() != null) add(ScrobbleService.LASTFM)
            if (s.listenBrainzEnabled && credentials.get(K_LB_TOKEN) != null) add(ScrobbleService.LISTENBRAINZ)
        }
    }

    /** Queues an eligible listen for every connected and enabled service. */
    suspend fun enqueue(r: ListenRecord, trackNumber: Int?) {
        if (r.artist.isNullOrBlank() || !ScrobbleRules.eligible(r.durationMs, r.listenedMs)) return
        val services = activeServices()
        if (services.isEmpty()) return
        for (s in services) db.scrobbles().enqueue(ScrobbleQueueEntity(
            service = s.name, listenId = r.id, artist = r.artist!!, track = r.title, album = r.album, albumArtist = r.albumArtist,
            durationMs = r.durationMs, trackNumber = trackNumber, timestampSec = r.startedAt / 1000,
        ))
        scheduleFlush(context)
    }

    suspend fun nowPlaying(t: TrackEntity) {
        val artist = t.artist?.takeIf { it.isNotBlank() } ?: return
        val s = Scrobble("now", artist, t.title, t.album, t.albumArtist, t.durationMs, t.trackNumber, System.currentTimeMillis() / 1000)
        for (svc in activeServices()) runCatching {
            when (svc) {
                ScrobbleService.LASTFM -> lastFm()?.updateNowPlaying(credentials.get(K_LASTFM_SESSION)!!, s)
                ScrobbleService.LISTENBRAINZ -> lb.playingNow(credentials.get(K_LB_TOKEN)!!, s)
            }
        }
    }

    private val store = object : ScrobbleStore {
        override fun due(service: ScrobbleService, nowMs: Long, limit: Int) = db.scrobbles().due(service.name, nowMs, limit).map {
            QueuedScrobble(it.id, service, Scrobble(it.listenId, it.artist, it.track, it.album, it.albumArtist, it.durationMs, it.trackNumber, it.timestampSec), it.attempts)
        }
        override fun markSent(ids: List<Long>) = db.scrobbles().markSent(ids)
        override fun markRetry(ids: List<Long>, attempts: Int, nextAttemptAt: Long, error: String) = db.scrobbles().markRetry(ids, attempts, nextAttemptAt, error)
        override fun markRejected(ids: List<Long>, error: String) = db.scrobbles().markRejected(ids, error)
    }

    /** Sends everything due. Returns the earliest time something is still waiting, or null. */
    suspend fun flushNow(): Long? = withContext(Dispatchers.IO) {
        val d = ScrobbleDispatcher(store)
        for (svc in activeServices()) {
            val report: FlushReport = when (svc) {
                ScrobbleService.LASTFM -> { val c = lastFm()!!; val sk = credentials.get(K_LASTFM_SESSION)!!; d.flush(svc, { c.scrobble(sk, it) }, 50) }
                ScrobbleService.LISTENBRAINZ -> { val tok = credentials.get(K_LB_TOKEN)!!; d.flush(svc, { lb.submit(tok, it) }, 100) }
            }
            Log.i("Scrobble", "${svc.title}: sent ${report.sent}, rejected ${report.rejected}, retrying ${report.retrying}${report.lastError?.let { " ($it)" } ?: ""}")
            if (report.authFailed) {
                // the session was revoked: keep the queue, ask the user to reconnect
                if (svc == ScrobbleService.LASTFM) { credentials.put(K_LASTFM_SESSION, null) } else credentials.put(K_LB_TOKEN, null)
                refresh("${svc.title} needs to be connected again: ${report.lastError}")
            }
        }
        db.scrobbles().pruneFinished(System.currentTimeMillis() / 1000 - 30L * 86_400)
        db.scrobbles().nextDue()
    }

    companion object {
        private const val K_API_KEY = "lastfm_api_key"
        private const val K_API_SECRET = "lastfm_api_secret"
        private const val K_LASTFM_SESSION = "lastfm_session"
        private const val K_LASTFM_USER = "lastfm_user"
        private const val K_LASTFM_TOKEN = "lastfm_token"
        private const val K_LB_TOKEN = "listenbrainz_token"
        private const val K_LB_USER = "listenbrainz_user"
        const val WORK = "seemless-scrobble"

        fun scheduleFlush(context: Context, delayMs: Long = 0) {
            val req = OneTimeWorkRequestBuilder<ScrobbleWorker>()
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInitialDelay(delayMs.coerceAtLeast(0), TimeUnit.MILLISECONDS)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            // a delayed retry uses its own name so scheduling it from inside the running job never cancels that job
            WorkManager.getInstance(context).enqueueUniqueWork(if (delayMs > 0) "$WORK-later" else WORK, if (delayMs > 0) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP, req)
        }
    }
}

/** Runs only with a network connection; reschedules itself for listens that are backing off. */
class ScrobbleWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val repo = (applicationContext as SeemlessApp).container.scrobbles
        val next = runCatching { repo.flushNow() }.getOrElse { return Result.retry() }
        if (next != null) ScrobbleRepository.scheduleFlush(applicationContext, (next - System.currentTimeMillis()).coerceAtLeast(15_000))
        return Result.success()
    }
}
