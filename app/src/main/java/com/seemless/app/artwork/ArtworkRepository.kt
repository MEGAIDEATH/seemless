package com.seemless.app.artwork

import androidx.core.net.toUri
import androidx.core.graphics.scale
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.util.LruCache
import com.seemless.app.SeemlessApp
import com.seemless.app.data.db.ArtworkEntity
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.ContentInput
import com.seemless.core.metadata.TagReader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest

/**
 * Album artwork: embedded pictures are extracted once, downscaled and cached as files (bitmaps are
 * never retained in memory beyond Coil's bounded cache). A manual image chosen by the user always
 * wins. Online lookup (MusicBrainz + Cover Art Archive, by album and artist name only — audio is
 * never uploaded) happens only after explicit consent, only on demand, at most once per album, and
 * misses are remembered so the same album is never searched repeatedly.
 */
class ArtworkRepository(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
) {
    private val cacheDir = File(context.cacheDir, "artwork").apply { mkdirs() }
    private val manualDir = File(context.filesDir, "artwork").apply { mkdirs() }
    private val memo = LruCache<String, String>(512) // albumKey -> path ("" = none)
    private val onlineMutex = Mutex()
    private var lastOnlineRequest = 0L

    fun providerUri(trackId: Long): Uri = "content://${context.packageName}.artwork/track/$trackId".toUri()

    fun invalidate(albumKey: String) = memo.remove(albumKey)

    /** Returns a local image file for the track's album, extracting embedded art if needed. */
    suspend fun fileFor(track: TrackEntity): File? = withContext(Dispatchers.IO) { fileForBlocking(track) }

    fun fileForBlocking(track: TrackEntity): File? {
        val key = track.albumKey
        memo.get(key)?.let { return if (it.isEmpty()) null else File(it).takeIf { f -> f.exists() } }
        val override = runBlocking { db.artwork().get(key) }
        if (override?.filePath != null && File(override.filePath).exists()) {
            memo.put(key, override.filePath); return File(override.filePath)
        }
        val cached = File(cacheDir, hash(key) + ".jpg")
        if (cached.exists()) { memo.put(key, cached.path); return cached }
        if (track.hasEmbeddedArt) {
            val ok = runCatching { extractEmbedded(track, cached) }.getOrDefault(false)
            if (ok) { memo.put(key, cached.path); return cached }
        }
        // remember "no local art" only for this process; online lookup is a separate, explicit step
        memo.put(key, "")
        return null
    }

    private fun extractEmbedded(track: TrackEntity, out: File): Boolean {
        val pic = ContentInput.open(context, track.uri.toUri()).use { TagReader.read(it, includePicture = true).picture } ?: return false
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(pic.data, 0, pic.data.size, bounds)
        if (bounds.outWidth <= 0) return false
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= MAX_PX && bounds.outHeight / (sample * 2) >= MAX_PX) sample *= 2
        val bmp = BitmapFactory.decodeByteArray(pic.data, 0, pic.data.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return false
        val scaled = if (bmp.width > MAX_PX) bmp.scale(MAX_PX, (bmp.height * MAX_PX.toFloat() / bmp.width).toInt().coerceAtLeast(1)) else bmp
        val tmp = File(out.path + ".tmp")
        tmp.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        if (scaled !== bmp) scaled.recycle()
        bmp.recycle()
        return tmp.renameTo(out)
    }

    /** Uses an image picked by the user for the whole album. */
    suspend fun setManual(track: TrackEntity, image: Uri): Boolean = withContext(Dispatchers.IO) {
        val bytes = context.contentResolver.openInputStream(image)?.use { it.readBytes() } ?: return@withContext false
        val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return@withContext false
        val scaled = if (bmp.width > MAX_PX) bmp.scale(MAX_PX, (bmp.height * MAX_PX.toFloat() / bmp.width).toInt().coerceAtLeast(1)) else bmp
        val file = File(manualDir, hash(track.albumKey) + "-" + System.currentTimeMillis() + ".jpg")
        file.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        db.artwork().get(track.albumKey)?.filePath?.let { old -> if (old.startsWith(manualDir.path)) File(old).delete() }
        db.artwork().upsert(ArtworkEntity(track.albumKey, file.path, "MANUAL", System.currentTimeMillis()))
        memo.remove(track.albumKey)
        true
    }

    suspend fun clearManual(track: TrackEntity) = withContext(Dispatchers.IO) {
        db.artwork().get(track.albumKey)?.let { e ->
            e.filePath?.let { if (it.startsWith(manualDir.path)) File(it).delete() }
            db.artwork().upsert(e.copy(filePath = null, source = "CLEARED", updatedAt = System.currentTimeMillis()))
        }
        memo.remove(track.albumKey)
    }

    /**
     * On-demand online lookup for a track without local artwork. No-op unless the user enabled
     * online artwork; each album is searched at most once (hits and misses are stored).
     */
    suspend fun fetchOnlineIfAllowed(track: TrackEntity): File? = withContext(Dispatchers.IO) {
        if (!settings.current().onlineArtwork) return@withContext null
        val album = track.album?.takeIf { it.isNotBlank() } ?: return@withContext null
        val artist = (track.albumArtist ?: track.artist)?.takeIf { it.isNotBlank() } ?: return@withContext null
        if (fileForBlocking(track) != null) return@withContext null
        val key = track.albumKey
        if (db.artwork().get(key) != null) return@withContext null // already tried (hit, miss or cleared)
        onlineMutex.withLock {
            val wait = 1100 - (System.currentTimeMillis() - lastOnlineRequest) // MusicBrainz: max 1 request/s
            if (wait > 0) kotlinx.coroutines.delay(wait)
            lastOnlineRequest = System.currentTimeMillis()
            val file = runCatching { searchCoverArt(album, artist, File(cacheDir, hash(key) + "-online.jpg")) }.getOrNull()
            db.artwork().upsert(ArtworkEntity(key, file?.path, if (file != null) "ONLINE" else "ONLINE_MISS", System.currentTimeMillis()))
            memo.remove(key)
            file
        }
    }

    private fun searchCoverArt(album: String, artist: String, out: File): File? {
        val q = "release:\"${album.replace("\"", "")}\" AND artist:\"${artist.replace("\"", "")}\""
        val url = URL("https://musicbrainz.org/ws/2/release/?fmt=json&limit=5&query=" + URLEncoder.encode(q, "UTF-8"))
        val json = http(url)?.let { String(it) } ?: return null
        val releases = JSONObject(json).optJSONArray("releases") ?: return null
        for (i in 0 until releases.length()) {
            val r = releases.getJSONObject(i)
            if (r.optInt("score", 0) < 90) continue
            val title = r.optString("title")
            if (!title.equals(album, ignoreCase = true)) continue
            val id = r.optString("id").takeIf { it.isNotBlank() } ?: continue
            val img = http(URL("https://coverartarchive.org/release/$id/front-500")) ?: continue
            out.writeBytes(img)
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(out.path, opts)
            if (opts.outWidth > 0) return out
            out.delete()
        }
        return null
    }

    private fun http(url: URL, redirects: Int = 4): ByteArray? {
        val c = url.openConnection() as HttpURLConnection
        c.connectTimeout = 8000
        c.readTimeout = 10000
        c.instanceFollowRedirects = false
        c.setRequestProperty("User-Agent", "Seemless/1.0 (Android music player; local artwork lookup)")
        try {
            val code = c.responseCode
            if (code in 300..399 && redirects > 0) {
                val loc = c.getHeaderField("Location") ?: return null
                return http(URL(url, loc), redirects - 1)
            }
            if (code != 200) return null
            return c.inputStream.use { it.readBytes() }
        } finally {
            c.disconnect()
        }
    }

    suspend fun clearOnlineCache() = withContext(Dispatchers.IO) {
        db.artwork().clearOnline()
        cacheDir.listFiles()?.filter { it.name.endsWith("-online.jpg") }?.forEach { it.delete() }
        memo.evictAll()
    }

    private fun hash(s: String): String = MessageDigest.getInstance("SHA-1").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }

    companion object {
        const val MAX_PX = 1024
    }
}

/**
 * Read-only provider that serves cached album art to system UI and Android Auto, which cannot
 * read the app's private files. Only image files produced by [ArtworkRepository] are served.
 */
class ArtworkProvider : ContentProvider() {
    override fun onCreate() = true

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("read-only")
        val segs = uri.pathSegments
        if (segs.size != 2 || segs[0] != "track") throw FileNotFoundException(uri.toString())
        val id = segs[1].toLongOrNull() ?: throw FileNotFoundException(uri.toString())
        val container = (context!!.applicationContext as SeemlessApp).container
        val track = runBlocking { container.db.tracks().byId(id) } ?: throw FileNotFoundException(uri.toString())
        val file = container.artwork.fileForBlocking(track) ?: throw FileNotFoundException("no artwork")
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri) = "image/jpeg"
    override fun query(uri: Uri, p: Array<out String>?, s: String?, a: Array<out String>?, o: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, s: String?, a: Array<out String>?) = 0
    override fun update(uri: Uri, v: ContentValues?, s: String?, a: Array<out String>?) = 0
}
