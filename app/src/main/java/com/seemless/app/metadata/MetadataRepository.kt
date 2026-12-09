package com.seemless.app.metadata

import android.app.RecoverableSecurityException
import android.content.Context
import android.content.IntentSender
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.core.net.toUri
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TagBackupEntity
import com.seemless.app.data.db.TrackEntity
import com.seemless.core.metadata.TagField
import com.seemless.core.metadata.TagWriter
import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/** The editable details of a song, as text. */
data class TagValues(
    val title: String = "", val artist: String = "", val album: String = "", val albumArtist: String = "",
    val genre: String = "", val year: String = "", val track: String = "", val disc: String = "", val composer: String = "",
) {
    fun get(f: TagField): String = when (f) {
        TagField.TITLE -> title; TagField.ARTIST -> artist; TagField.ALBUM -> album; TagField.ALBUM_ARTIST -> albumArtist
        TagField.GENRE -> genre; TagField.YEAR -> year; TagField.TRACK -> track; TagField.DISC -> disc; TagField.COMPOSER -> composer
    }

    fun with(f: TagField, v: String): TagValues = when (f) {
        TagField.TITLE -> copy(title = v); TagField.ARTIST -> copy(artist = v); TagField.ALBUM -> copy(album = v); TagField.ALBUM_ARTIST -> copy(albumArtist = v)
        TagField.GENRE -> copy(genre = v); TagField.YEAR -> copy(year = v); TagField.TRACK -> copy(track = v); TagField.DISC -> copy(disc = v); TagField.COMPOSER -> copy(composer = v)
    }

    companion object {
        fun of(t: TrackEntity) = TagValues(
            t.title, t.artist.orEmpty(), t.album.orEmpty(), t.albumArtist.orEmpty(), t.genre.orEmpty(),
            t.year?.toString().orEmpty(), t.trackNumber?.toString().orEmpty(), t.discNumber?.toString().orEmpty(), t.composer.orEmpty(),
        )
    }
}

/**
 * The metadata editor's storage. Changes go into Seemless's library first; writing them into the
 * music file itself happens only when the user chooses it (FLAC and MP3), after a copy of the
 * original file is kept in the app's storage so the edit can be undone.
 */
class MetadataRepository(private val context: Context, private val db: SeemlessDatabase) {
    sealed interface FileResult {
        data object Done : FileResult
        /** Android must ask the user before Seemless may change this file. */
        data class NeedsPermission(val request: IntentSender) : FileResult
        data class Failed(val message: String) : FileResult
    }

    private val backupDir get() = File(context.filesDir, "tag-backups").apply { mkdirs() }

    fun canWriteFile(t: TrackEntity): Boolean {
        val ext = t.displayName.substringAfterLast('.', "").lowercase()
        return ext == "flac" || ext == "mp3" || t.codec?.uppercase() in setOf("FLAC", "MP3")
    }

    private fun changes(t: TrackEntity, v: TagValues): Map<TagField, Pair<String, String>> {
        val old = TagValues.of(t)
        return TagField.entries.mapNotNull { f -> (old.get(f) to v.get(f).trim()).takeIf { it.first != it.second }?.let { f to it } }.toMap()
    }

    private fun applied(t: TrackEntity, v: TagValues) = t.copy(
        title = v.title.trim().ifEmpty { t.title }, artist = v.artist.trim().ifEmpty { null }, album = v.album.trim().ifEmpty { null },
        albumArtist = v.albumArtist.trim().ifEmpty { null }, genre = v.genre.trim().ifEmpty { null },
        year = v.year.trim().take(4).toIntOrNull(), trackNumber = v.track.trim().substringBefore('/').toIntOrNull(),
        discNumber = v.disc.trim().substringBefore('/').toIntOrNull(), composer = v.composer.trim().ifEmpty { null },
    )

    private fun changesJson(ch: Map<TagField, Pair<String, String>>) =
        Json.write(ch.map { (f, p) -> f.name to linkedMapOf("old" to p.first, "new" to p.second) }.toMap(), indent = null)

    /** Saves the details in Seemless's library only (the file is not touched). */
    suspend fun saveToLibrary(t: TrackEntity, v: TagValues) = withContext(Dispatchers.IO) {
        val ch = changes(t, v)
        if (ch.isEmpty()) return@withContext
        db.tagBackups().insert(TagBackupEntity(trackId = t.id, uri = t.uri, backupPath = "", changes = changesJson(ch), createdAt = System.currentTimeMillis()))
        db.tracks().update(applied(t, v))
    }

    /**
     * Writes the details into the music file (after keeping a copy of it) and the library. Returns
     * [FileResult.NeedsPermission] when Android must ask first; call again after the user agreed.
     */
    suspend fun saveToFile(t: TrackEntity, v: TagValues): FileResult = withContext(Dispatchers.IO) {
        val ch = changes(t, v)
        if (ch.isEmpty()) return@withContext FileResult.Done
        if (!canWriteFile(t)) return@withContext FileResult.Failed("Writing into the file works for FLAC and MP3; this song's details are saved in Seemless's library instead.")
        val uri = t.uri.toUri()
        val ext = t.displayName.substringAfterLast('.', "bin")
        val backup = File(backupDir, "${t.id}-${System.currentTimeMillis()}.$ext")
        val edited = File(context.cacheDir, "tag-edit-${t.id}.$ext")
        try {
            context.contentResolver.openInputStream(uri)?.use { i -> backup.outputStream().use { i.copyTo(it) } } ?: return@withContext FileResult.Failed("The file could not be read")
            TagWriter.write(backup, edited, ch.mapValues { it.value.second.ifBlank { null } })
            when (val r = writeBack(uri, edited)) {
                FileResult.Done -> Unit
                else -> { backup.delete(); return@withContext r }
            }
            db.tagBackups().insert(TagBackupEntity(trackId = t.id, uri = t.uri, backupPath = backup.absolutePath, changes = changesJson(ch), createdAt = System.currentTimeMillis()))
            db.tracks().update(applied(t, v).copy(sizeBytes = edited.length()))
            FileResult.Done
        } catch (e: TagWriter.UnsupportedFormat) {
            backup.delete(); FileResult.Failed(e.message ?: "This file's tags cannot be written")
        } catch (e: Exception) {
            backup.delete(); FileResult.Failed(e.message ?: e.javaClass.simpleName)
        } finally { edited.delete() }
    }

    /** Copies [content] over the file at [uri], or reports that Android must ask the user first. */
    private fun writeBack(uri: Uri, content: File): FileResult = try {
        val o = context.contentResolver.openOutputStream(uri, "wt")
        if (o == null) FileResult.Failed("The file could not be opened for writing")
        else { o.use { out -> content.inputStream().use { it.copyTo(out) } }; FileResult.Done }
    } catch (e: SecurityException) {
        when {
            Build.VERSION.SDK_INT >= 30 && uri.authority == MediaStore.AUTHORITY ->
                FileResult.NeedsPermission(MediaStore.createWriteRequest(context.contentResolver, listOf(uri)).intentSender)
            Build.VERSION.SDK_INT >= 29 && e is RecoverableSecurityException -> FileResult.NeedsPermission(e.userAction.actionIntent.intentSender)
            else -> FileResult.Failed("Seemless may not change this file. Add its folder in Settings › Music folders to allow edits.")
        }
    }

    /** Undoes the latest edit: the original file comes back (if it was changed) and the library shows the old details. */
    suspend fun undo(b: TagBackupEntity): FileResult = withContext(Dispatchers.IO) {
        val t = db.tracks().byId(b.trackId) ?: return@withContext FileResult.Failed("The song is no longer in the library")
        if (b.backupPath.isNotEmpty()) {
            val f = File(b.backupPath)
            if (!f.isFile) return@withContext FileResult.Failed("The saved copy is missing")
            when (val r = writeBack(t.uri.toUri(), f)) { FileResult.Done -> Unit; else -> return@withContext r }
        }
        @Suppress("UNCHECKED_CAST")
        val o = JsonObj(Json.parse(b.changes) as Map<String, Any?>)
        var v = TagValues.of(t)
        for (f in TagField.entries) o.obj(f.name)?.str("old")?.let { v = v.with(f, it) }
        db.tracks().update(applied(t, v).let { if (b.backupPath.isNotEmpty()) it.copy(sizeBytes = File(b.backupPath).length()) else it })
        db.tagBackups().markRestored(b.id, System.currentTimeMillis())
        if (b.backupPath.isNotEmpty()) File(b.backupPath).delete()
        FileResult.Done
    }
}
