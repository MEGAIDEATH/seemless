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
    /** Extracted embedded pictures, named by the SHA-1 of the picture data (shared by identical covers only). */
    private val imgDir = File(cacheDir, "img").apply { mkdirs() }
    /** One small file per track file version (uri, size, mtime): the hash of its embedded picture, or empty. */
    private val refDir = File(cacheDir, "refs").apply { mkdirs() }
    private val manualDir = File(context.filesDir, "artwork").apply { mkdirs() }
    private val memo = LruCache<Long, Resolved>(1024) // trackId -> what is shown
    private val onlineMutex = Mutex()
    private var lastOnlineRequest = 0L

    /** Where a track's picture comes from, for display. */
    enum class Source(val label: String) {
        TRACK_MANUAL("Your image for this song"),
        ALBUM_MANUAL("Your image for this album"),
        EMBEDDED("Embedded in this file"),
        ALBUM_FALLBACK("Embedded in another song of this album"),
        ONLINE("Cover Art Archive (online)"),
        REMOVED("Removed by you"),
        NONE("No artwork"),
    }

    data class Resolved(val file: File?, val source: Source)

    private val _version = kotlinx.coroutines.flow.MutableStateFlow(0)
    /** Bumped whenever a choice changes what some track shows (screens reload their artwork). */
    val version: kotlinx.coroutines.flow.StateFlow<Int> = _version
    private fun changed() { _version.value++ }

    fun providerUri(trackId: Long): Uri = "content://${context.packageName}.artwork/track/$trackId".toUri()

    fun invalidate(albumKey: String) = memo.evictAll()
    fun invalidateTrack(trackId: Long) = memo.remove(trackId)

    /** The image file shown for this track, extracting its embedded art if needed. */
    suspend fun fileFor(track: TrackEntity): File? = withContext(Dispatchers.IO) { fileForBlocking(track) }

    fun fileForBlocking(track: TrackEntity): File? = resolveBlocking(track).file

    suspend fun resolve(track: TrackEntity): Resolved = withContext(Dispatchers.IO) { resolveBlocking(track) }

    /**
     * Per track, in this order: the user's image for this song, the user's image for the album, the
     * picture embedded in this file, a picture embedded in another song of the same album (only for
     * songs without their own), then online artwork. Songs of one album with different embedded
     * covers each keep their own.
     */
    fun resolveBlocking(track: TrackEntity): Resolved {
        memo.get(track.id)?.let { r -> if (r.file == null || r.file.exists()) return r }
        val r = compute(track)
        memo.put(track.id, r)
        return r
    }

    private fun compute(track: TrackEntity): Resolved {
        val own = runBlocking { db.artwork().get(trackKey(track.id)) }
        if (own != null) {
            if (own.source == "REMOVED") return Resolved(null, Source.REMOVED)
            if (own.source == "MANUAL" && own.filePath != null && File(own.filePath).exists()) return Resolved(File(own.filePath), Source.TRACK_MANUAL)
        }
        val album = runBlocking { db.artwork().get(track.albumKey) }
        if (album?.source == "MANUAL" && album.filePath != null && File(album.filePath).exists()) return Resolved(File(album.filePath), Source.ALBUM_MANUAL)
        embedded(track)?.let { return Resolved(it, Source.EMBEDDED) }
        if (!track.album.isNullOrBlank()) {
            val siblings = runBlocking { db.tracks().withEmbeddedArtInAlbum(track.album!!) }.filter { it.id != track.id && it.albumKey == track.albumKey }
            for (sib in siblings.take(3)) embedded(sib)?.let { return Resolved(it, Source.ALBUM_FALLBACK) }
        }
        if (album?.source == "ONLINE" && album.filePath != null && File(album.filePath).exists()) return Resolved(File(album.filePath), Source.ONLINE)
        if (own?.source == "ONLINE" && own.filePath != null && File(own.filePath).exists()) return Resolved(File(own.filePath), Source.ONLINE)
        return Resolved(null, Source.NONE)
    }

    /** This file's own embedded picture (cached by picture content, looked up per file version). */
    private fun embedded(track: TrackEntity): File? {
        if (!track.hasEmbeddedArt) return null
        val ref = File(refDir, hash("${track.uri}|${track.sizeBytes}|${track.dateModified}"))
        if (ref.exists()) {
            val h = ref.readText()
            if (h.isEmpty()) return null
            File(imgDir, "$h.jpg").takeIf { it.exists() }?.let { return it }
        }
        val pic = runCatching { ContentInput.open(context, track.uri.toUri()).use { TagReader.read(it, includePicture = true).picture } }.getOrNull()
        if (pic == null) { ref.writeText(""); return null }
        val h = MessageDigest.getInstance("SHA-1").digest(pic.data).joinToString("") { "%02x".format(it) }
        val out = File(imgDir, "$h.jpg")
        if (!out.exists() && !runCatching { writeScaled(pic.data, out) }.getOrDefault(false)) { ref.writeText(""); return null }
        ref.writeText(h)
        return out
    }

    private fun writeScaled(data: ByteArray, out: File): Boolean {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        if (bounds.outWidth <= 0) return false
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= MAX_PX && bounds.outHeight / (sample * 2) >= MAX_PX) sample *= 2
        val bmp = BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return false
        val scaled = if (bmp.width > MAX_PX) bmp.scale(MAX_PX, (bmp.height * MAX_PX.toFloat() / bmp.width).toInt().coerceAtLeast(1)) else bmp
        val tmp = File(out.path + ".tmp")
        tmp.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        if (scaled !== bmp) scaled.recycle()
        bmp.recycle()
        return tmp.renameTo(out)
    }

    private fun trackKey(id: Long) = "track:$id"

    private fun saveManualImage(image: Uri, name: String): File? {
        val bytes = context.contentResolver.openInputStream(image)?.use { it.readBytes() } ?: return null
        val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
        val scaled = if (bmp.width > MAX_PX) bmp.scale(MAX_PX, (bmp.height * MAX_PX.toFloat() / bmp.width).toInt().coerceAtLeast(1)) else bmp
        val file = File(manualDir, hash(name) + "-" + System.currentTimeMillis() + ".jpg")
        file.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        return file
    }

    /** Uses an image picked by the user for the whole album (songs with their own manual image keep it). */
    suspend fun setManual(track: TrackEntity, image: Uri): Boolean = withContext(Dispatchers.IO) {
        val file = saveManualImage(image, track.albumKey) ?: return@withContext false
        db.artwork().get(track.albumKey)?.filePath?.let { old -> if (old.startsWith(manualDir.path)) File(old).delete() }
        db.artwork().upsert(ArtworkEntity(track.albumKey, file.path, "MANUAL", System.currentTimeMillis()))
        memo.evictAll()
        changed()
        true
    }

    suspend fun clearManual(track: TrackEntity) = withContext(Dispatchers.IO) {
        db.artwork().get(track.albumKey)?.let { e ->
            e.filePath?.let { if (it.startsWith(manualDir.path)) File(it).delete() }
            db.artwork().upsert(e.copy(filePath = null, source = "CLEARED", updatedAt = System.currentTimeMillis()))
        }
        memo.evictAll()
        changed()
    }

    /** Uses an image picked by the user for this song only. */
    suspend fun setManualForTrack(track: TrackEntity, image: Uri): Boolean = withContext(Dispatchers.IO) {
        val file = saveManualImage(image, trackKey(track.id)) ?: return@withContext false
        db.artwork().get(trackKey(track.id))?.filePath?.let { old -> if (old.startsWith(manualDir.path)) File(old).delete() }
        db.artwork().upsert(ArtworkEntity(trackKey(track.id), file.path, "MANUAL", System.currentTimeMillis()))
        memo.remove(track.id)
        changed()
        true
    }

    /** Shows no artwork for this song (until reset). */
    suspend fun removeForTrack(track: TrackEntity) = withContext(Dispatchers.IO) {
        db.artwork().get(trackKey(track.id))?.filePath?.let { if (it.startsWith(manualDir.path)) File(it).delete() }
        db.artwork().upsert(ArtworkEntity(trackKey(track.id), null, "REMOVED", System.currentTimeMillis()))
        memo.remove(track.id)
        changed()
    }

    /** Forgets this song's own choice (manual image or removal) and re-reads its embedded art. */
    suspend fun resetTrack(track: TrackEntity) = withContext(Dispatchers.IO) {
        db.artwork().get(trackKey(track.id))?.filePath?.let { if (it.startsWith(manualDir.path)) File(it).delete() }
        db.artwork().delete(trackKey(track.id))
        File(refDir, hash("${track.uri}|${track.sizeBytes}|${track.dateModified}")).delete()
        memo.remove(track.id)
        changed()
    }

    /**
     * On-demand online lookup for a track without local artwork. No-op unless the user enabled
     * online artwork. Searches by album and artist, or by title and artist when there is no album;
     * each album is searched at most once (hits and misses are stored).
     */
    suspend fun fetchOnlineIfAllowed(track: TrackEntity): File? = withContext(Dispatchers.IO) {
        if (!settings.current().onlineArtwork) return@withContext null
        val artist = (track.albumArtist ?: track.artist)?.takeIf { it.isNotBlank() } ?: return@withContext null
        val r = resolveBlocking(track)
        if (r.file != null || r.source == Source.REMOVED) return@withContext null
        val album = track.album?.takeIf { it.isNotBlank() }
        val key = album?.let { track.albumKey } ?: trackKey(track.id)
        if (db.artwork().get(key) != null) return@withContext null // already tried (hit, miss or cleared)
        onlineMutex.withLock {
            val wait = 1100 - (System.currentTimeMillis() - lastOnlineRequest) // MusicBrainz: max 1 request/s
            if (wait > 0) kotlinx.coroutines.delay(wait)
            lastOnlineRequest = System.currentTimeMillis()
            val out = File(cacheDir, hash(key) + "-online.jpg")
            val file = runCatching {
                if (album != null) searchCoverArt(album, artist, out) else searchByRecording(track.title, (track.artist ?: artist), out)
            }.getOrNull()
            db.artwork().upsert(ArtworkEntity(key, file?.path, if (file != null) "ONLINE" else "ONLINE_MISS", System.currentTimeMillis()))
            memo.remove(track.id)
            if (file != null) changed()
            file
        }
    }

    /** A recording search (title and artist) for songs without album information. */
    private fun searchByRecording(title: String, artist: String, out: File): File? {
        val q = "recording:\"${title.replace("\"", "")}\" AND artist:\"${artist.replace("\"", "")}\""
        val url = URL("https://musicbrainz.org/ws/2/recording/?fmt=json&limit=5&query=" + URLEncoder.encode(q, "UTF-8"))
        val json = http(url)?.let { String(it) } ?: return null
        val recs = JSONObject(json).optJSONArray("recordings") ?: return null
        for (i in 0 until recs.length()) {
            val r = recs.getJSONObject(i)
            if (r.optInt("score", 0) < 90 || !r.optString("title").equals(title, ignoreCase = true)) continue
            val releases = r.optJSONArray("releases") ?: continue
            for (j in 0 until minOf(3, releases.length())) {
                val id = releases.getJSONObject(j).optString("id").takeIf { it.isNotBlank() } ?: continue
                val img = http(URL("https://coverartarchive.org/release/$id/front-500")) ?: continue
                out.writeBytes(img)
                val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(out.path, opts)
                if (opts.outWidth > 0) return out
                out.delete()
            }
        }
        return null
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
        changed()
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
