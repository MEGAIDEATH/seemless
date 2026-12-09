package com.seemless.app.library

import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlinx.coroutines.Job
import kotlinx.coroutines.CoroutineScope
import android.os.Looper
import android.os.Handler
import android.database.ContentObserver
import androidx.core.net.toUri
import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import androidx.room.withTransaction
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.loop.LoopRepository
import com.seemless.app.playback.engine.ContentInput
import com.seemless.core.identity.FileIdentity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import kotlin.math.abs

data class DiscoveredFile(
    val uri: String,
    val mediaStoreId: Long?,
    val displayName: String,
    val folder: String,
    val size: Long,
    val modifiedMs: Long,
    val addedMs: Long,
    val mime: String?,
    val msTitle: String?,
    val msArtist: String?,
    val msAlbum: String?,
    val msDurationMs: Long?,
    val source: String,
)

sealed interface LibraryScanState {
    data object Idle : LibraryScanState
    data class Scanning(val found: Int, val processed: Int, val current: String?) : LibraryScanState
    data class Done(val total: Int, val added: Int, val updated: Int, val removed: Int, val reconnected: Int, val unplayable: Int) : LibraryScanState
    data object NoPermission : LibraryScanState
    data class Error(val message: String) : LibraryScanState
}

/**
 * Discovers music (MediaStore and/or user-chosen folders via the Storage Access Framework) and keeps
 * the track table in sync. Discovery is separate from loop analysis: a newly found track starts as
 * "Not analyzed" and is only analysed by an explicit loop scan or when the user asks for loops.
 *
 * Incremental: unchanged files (same URI, size and modification time) are skipped without reading
 * them. Files that vanished are marked unavailable rather than deleted, and a new file with the same
 * size and content hash (or matching size + name/tags when no hash is stored) is treated as the old
 * track moved or renamed, so its saved loops, playlists and statistics are kept.
 */
class LibraryScanner(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
    private val loops: LoopRepository,
    /** Called after a scan, e.g. so album gain and ReplayGain see new tags. */
    private val afterScan: suspend () -> Unit = {},
) {
    private val extractor = MetadataExtractor(context)
    private val mutex = Mutex()
    private val _state = MutableStateFlow<LibraryScanState>(LibraryScanState.Idle)
    val state: StateFlow<LibraryScanState> = _state.asStateFlow()

    fun hasAudioPermission(): Boolean {
        val perm = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO else Manifest.permission.READ_EXTERNAL_STORAGE
        return ContextCompat.checkSelfPermission(context, perm) == PackageManager.PERMISSION_GRANTED
    }

    @Volatile private var rescanRequested = false
    private var observer: ContentObserver? = null
    private var pendingRescan: Job? = null

    /**
     * Rescans (incrementally) when MediaStore's audio collection changes — music copied to the
     * device, downloaded or deleted while Seemless is running. Changes are batched for 2 s.
     */
    fun watchMediaStore(scope: CoroutineScope) {
        if (observer != null) return
        val o = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                pendingRescan?.cancel()
                pendingRescan = scope.launch {
                    delay(2_000)
                    if (hasAudioPermission() && settings.current().useMediaStore) scan()
                }
            }
        }
        context.contentResolver.registerContentObserver(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, true, o)
        observer = o
    }

    suspend fun scan(): LibraryScanState = withContext(Dispatchers.IO) {
        if (mutex.isLocked) {
            // a scan is running; run once more afterwards so nothing that changed meanwhile is missed
            rescanRequested = true
            return@withContext _state.value
        }
        val result = mutex.withLock {
            rescanRequested = false
            try {
                doScan().also { _state.value = it }
            } catch (e: SecurityException) {
                LibraryScanState.NoPermission.also { _state.value = it }
            } catch (e: Exception) {
                LibraryScanState.Error(e.message ?: e.javaClass.simpleName).also { _state.value = it }
            }
        }
        if (rescanRequested) scan() else result
    }

    private suspend fun doScan(): LibraryScanState {
        val prefs = settings.current()
        val useMs = prefs.useMediaStore && hasAudioPermission()
        val trees = prefs.libraryFolders.filter { t -> context.contentResolver.persistedUriPermissions.any { it.uri.toString() == t && it.isReadPermission } }
        if (!useMs && trees.isEmpty()) return LibraryScanState.NoPermission
        _state.value = LibraryScanState.Scanning(0, 0, null)

        val found = LinkedHashMap<String, DiscoveredFile>()
        if (useMs) queryMediaStore().forEach { found[it.uri] = it }
        for (t in trees) walkTree(t.toUri()).forEach { found.putIfAbsent(it.uri, it) }

        val existing = db.tracks().allIncludingMissing()
        val byUri = existing.associateBy { it.uri }
        val vanished = existing.filter { it.uri !in found }.toMutableList()
        var added = 0; var updated = 0; var reconnected = 0; var unplayable = 0; var processed = 0
        val now = System.currentTimeMillis()
        val batch = ArrayList<suspend () -> Unit>()

        suspend fun flush() {
            if (batch.isEmpty()) return
            db.withTransaction { for (op in batch) op() }
            batch.clear()
        }

        for (f in found.values) {
            processed++
            if (processed % 25 == 0) {
                _state.value = LibraryScanState.Scanning(found.size, processed, f.displayName)
                yield()
            }
            val old = byUri[f.uri]
            if (old != null && old.sizeBytes == f.size && old.dateModified == f.modifiedMs) {
                if (!old.available) batch += { db.tracks().update(old.copy(available = true)) }
                if (!old.playable) unplayable++
                continue
            }
            val meta = extractor.extract(f.uri.toUri(), f.msDurationMs)
            if (!meta.playable) unplayable++
            if (meta.durationMs in 1 until MIN_DURATION_MS) continue
            if (old != null) {
                // same location, new content or tags
                val newHash = quickHash(f.uri)
                val contentChanged = old.quickHash == null || newHash == null || newHash != old.quickHash
                val entity = buildEntity(f, meta, old.id, newHash, now).copy(
                    skipCount = old.skipCount, playCount = old.playCount, lastPlayedAt = old.lastPlayedAt,
                    preferredLyricsSource = old.preferredLyricsSource, dateAdded = old.dateAdded,
                    // the user's own marks are never reset by a rescan
                    unloopable = old.unloopable, favorite = old.favorite, rating = old.rating, disliked = old.disliked,
                )
                batch += { db.tracks().update(entity) }
                if (contentChanged) batch += { loops.onFileContentChanged(old.id, newHash) }
                updated++
            } else {
                val moved = findMoved(f, meta, vanished)
                if (moved != null) {
                    vanished.remove(moved)
                    val entity = buildEntity(f, meta, moved.id, moved.quickHash ?: quickHash(f.uri), now).copy(
                        skipCount = moved.skipCount, playCount = moved.playCount, lastPlayedAt = moved.lastPlayedAt,
                        preferredLyricsSource = moved.preferredLyricsSource, dateAdded = moved.dateAdded,
                        unloopable = moved.unloopable, favorite = moved.favorite, rating = moved.rating, disliked = moved.disliked,
                    )
                    batch += { db.tracks().update(entity); loops.onFileMoved(moved.id, f.uri) }
                    reconnected++
                } else {
                    val entity = buildEntity(f, meta, 0, null, now)
                    batch += { val id = db.tracks().insert(entity); db.loops().ensureRow(id) }
                    added++
                }
            }
            if (batch.size >= 50) flush()
        }
        flush()
        val gone = vanished.filter { it.available }.map { it.id }
        if (gone.isNotEmpty()) gone.chunked(500).forEach { db.tracks().markUnavailable(it) }
        runCatching { afterScan() }
        return LibraryScanState.Done(found.size, added, updated, gone.size, reconnected, unplayable)
    }

    private fun quickHash(uri: String): String? =
        runCatching { ContentInput.open(context, uri.toUri()).use { FileIdentity.quickHash(it) } }.getOrNull()

    /** Reliable identification of a moved/renamed file among tracks that disappeared. */
    private fun findMoved(f: DiscoveredFile, meta: ExtractedMetadata, vanished: List<TrackEntity>): TrackEntity? {
        val sameSize = vanished.filter { it.sizeBytes == f.size }
        if (sameSize.isEmpty()) return null
        val withHash = sameSize.filter { it.quickHash != null }
        if (withHash.isNotEmpty()) {
            val h = quickHash(f.uri) ?: return null
            withHash.firstOrNull { it.quickHash == h }?.let { return it }
        }
        val title = meta.tags.title ?: f.msTitle
        return sameSize.filter { it.quickHash == null }.firstOrNull { c ->
            c.displayName == f.displayName ||
                (title != null && c.title == title && c.artist == (meta.tags.artist ?: f.msArtist) && abs(c.durationMs - meta.durationMs) < 1000)
        }
    }

    private fun buildEntity(f: DiscoveredFile, m: ExtractedMetadata, id: Long, hash: String?, now: Long): TrackEntity {
        val t = m.tags
        return TrackEntity(
            id = id,
            uri = f.uri,
            mediaStoreId = f.mediaStoreId,
            displayName = f.displayName,
            folder = f.folder,
            title = t.title?.takeIf { it.isNotBlank() } ?: f.msTitle?.takeIf { it.isNotBlank() } ?: f.displayName.substringBeforeLast('.'),
            artist = t.artist ?: f.msArtist?.takeUnless { it == MediaStore.UNKNOWN_STRING },
            album = t.album ?: f.msAlbum?.takeUnless { it.isBlank() },
            albumArtist = t.albumArtist,
            trackNumber = t.trackNumber,
            discNumber = t.discNumber,
            year = t.year,
            genre = t.genre,
            composer = t.composer,
            durationMs = m.durationMs.takeIf { it > 0 } ?: f.msDurationMs ?: 0,
            sizeBytes = f.size,
            dateModified = f.modifiedMs,
            dateAdded = f.addedMs,
            mimeType = f.mime,
            codec = m.codec,
            sampleRate = m.sampleRate,
            bitDepth = m.bitDepth,
            channels = m.channels,
            bitrate = m.bitrate,
            quickHash = hash,
            hasEmbeddedArt = t.hasPicture,
            hasLyrics = t.lyrics.isNotEmpty(),
            rgTrackGain = t.replayGain?.trackGainDb,
            rgAlbumGain = t.replayGain?.albumGainDb,
            rgTrackPeak = t.replayGain?.trackPeak,
            rgAlbumPeak = t.replayGain?.albumPeak,
            playable = m.playable,
            unsupportedReason = m.unsupportedReason,
            source = f.source,
            available = true,
            lastScannedAt = now,
        )
    }

    private fun queryMediaStore(): List<DiscoveredFile> {
        val collection = if (Build.VERSION.SDK_INT >= 29) MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL) else MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val pathCol = if (Build.VERSION.SDK_INT >= 29) MediaStore.Audio.Media.RELATIVE_PATH else "_data"
        val projection = arrayOf(
            MediaStore.Audio.Media._ID, MediaStore.Audio.Media.DISPLAY_NAME, pathCol, MediaStore.Audio.Media.SIZE,
            MediaStore.Audio.Media.DATE_MODIFIED, MediaStore.Audio.Media.DATE_ADDED, MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.TITLE, MediaStore.Audio.Media.ARTIST, MediaStore.Audio.Media.ALBUM, MediaStore.Audio.Media.DURATION,
        )
        val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0"
        val out = ArrayList<DiscoveredFile>()
        context.contentResolver.query(collection, projection, selection, null, null)?.use { c ->
            val iId = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val iName = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
            val iPath = c.getColumnIndex(pathCol)
            val iSize = c.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
            val iMod = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_MODIFIED)
            val iAdd = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)
            val iMime = c.getColumnIndexOrThrow(MediaStore.Audio.Media.MIME_TYPE)
            val iTitle = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val iArtist = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val iAlbum = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val iDur = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            while (c.moveToNext()) {
                val id = c.getLong(iId)
                val uri = ContentUris.withAppendedId(collection, id).toString()
                val rawPath = if (iPath >= 0) c.getString(iPath).orEmpty() else ""
                val folder = if (Build.VERSION.SDK_INT >= 29) rawPath else rawPath.substringBeforeLast('/', "").substringAfter("/storage/emulated/0/", "").let { if (it.isEmpty()) it else "$it/" }
                out += DiscoveredFile(
                    uri = uri, mediaStoreId = id, displayName = c.getString(iName) ?: "Unknown",
                    folder = folder, size = c.getLong(iSize), modifiedMs = c.getLong(iMod) * 1000, addedMs = c.getLong(iAdd) * 1000,
                    mime = c.getString(iMime), msTitle = c.getString(iTitle), msArtist = c.getString(iArtist), msAlbum = c.getString(iAlbum),
                    msDurationMs = c.getLong(iDur).takeIf { it > 0 }, source = "MEDIASTORE",
                )
            }
        }
        return out
    }

    /** Recursive SAF listing using DocumentsContract queries (much faster than DocumentFile). */
    private fun walkTree(tree: Uri): List<DiscoveredFile> {
        val out = ArrayList<DiscoveredFile>()
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootName = rootId.substringAfter(':', rootId).ifEmpty { "Folder" }
        val stack = ArrayDeque<Pair<String, String>>()
        stack.addLast(rootId to "$rootName/")
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_SIZE, DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        )
        var visited = 0
        while (stack.isNotEmpty() && visited < 20_000) {
            val (docId, path) = stack.removeLast()
            visited++
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId)
            context.contentResolver.query(children, projection, null, null, null)?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getString(0)
                    val name = c.getString(1) ?: continue
                    val mime = c.getString(2)
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        if (!name.startsWith(".")) stack.addLast(id to "$path$name/")
                        continue
                    }
                    val ext = name.substringAfterLast('.', "").lowercase()
                    if (mime?.startsWith("audio/") != true && ext !in MetadataExtractor.AUDIO_EXTENSIONS) continue
                    val modified = if (!c.isNull(4)) c.getLong(4) else 0L
                    out += DiscoveredFile(
                        uri = DocumentsContract.buildDocumentUriUsingTree(tree, id).toString(), mediaStoreId = null,
                        displayName = name, folder = path, size = if (!c.isNull(3)) c.getLong(3) else 0L, modifiedMs = modified,
                        addedMs = if (modified > 0) modified else System.currentTimeMillis(), mime = mime,
                        msTitle = null, msArtist = null, msAlbum = null, msDurationMs = null, source = "SAF",
                    )
                }
            }
        }
        return out
    }

    companion object {
        /** Very short clips (notification sounds that slipped through) are not library tracks. */
        const val MIN_DURATION_MS = 5_000L
    }
}
