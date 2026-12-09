package com.seemless.desktop.service

import com.seemless.core.metadata.Recognition
import com.seemless.core.metadata.RecognitionMatch
import com.seemless.core.metadata.TagField
import com.seemless.core.metadata.TagWriter
import com.seemless.core.portable.Json
import com.seemless.core.portable.JsonObj
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Desktop metadata editor: changes go into the library; writing them into the music file (FLAC,
 * MP3) is a separate choice, made after a copy of the original is kept for undo. Song
 * identification uses MusicBrainz, and AcoustID fingerprints when Chromaprint's `fpcalc` is
 * installed and the user has entered an AcoustID key.
 */
class Metadata(private val db: Database, private val dataDir: File, private val credentials: CredentialStore) {
    private val backups get() = File(dataDir, "tag-backups").apply { mkdirs() }

    fun valueOf(t: DTrack, f: TagField): String = when (f) {
        TagField.TITLE -> t.title; TagField.ARTIST -> t.artist.orEmpty(); TagField.ALBUM -> t.album.orEmpty(); TagField.ALBUM_ARTIST -> t.albumArtist.orEmpty()
        TagField.GENRE -> t.genre.orEmpty(); TagField.YEAR -> t.year?.toString().orEmpty(); TagField.TRACK -> t.trackNumber?.toString().orEmpty()
        TagField.DISC -> t.discNumber?.toString().orEmpty(); TagField.COMPOSER -> db.one("SELECT composer FROM tracks WHERE id = ?", t.id) { it.getString(1) }.orEmpty()
    }

    fun canWriteFile(t: DTrack) = TagWriter.canWrite(t.file)

    private fun changes(t: DTrack, v: Map<TagField, String>) = v.mapNotNull { (f, s) -> (valueOf(t, f) to s.trim()).takeIf { it.first != it.second }?.let { f to it } }.toMap()

    private fun apply(t: DTrack, v: Map<TagField, String>) {
        fun s(f: TagField) = v[f]?.trim()?.ifEmpty { null } ?: if (f in v) null else valueOf(t, f).ifEmpty { null }
        db.update("UPDATE tracks SET title = ?, artist = ?, album = ?, albumArtist = ?, genre = ?, year = ?, trackNumber = ?, discNumber = ?, composer = ? WHERE id = ?",
            s(TagField.TITLE) ?: t.title, s(TagField.ARTIST), s(TagField.ALBUM), s(TagField.ALBUM_ARTIST), s(TagField.GENRE),
            s(TagField.YEAR)?.take(4)?.toIntOrNull(), s(TagField.TRACK)?.substringBefore('/')?.toIntOrNull(), s(TagField.DISC)?.substringBefore('/')?.toIntOrNull(),
            s(TagField.COMPOSER), t.id)
    }

    private fun record(t: DTrack, backup: String, ch: Map<TagField, Pair<String, String>>) {
        db.update("INSERT INTO tag_backups (trackId, path, backupPath, changes, createdAt) VALUES (?, ?, ?, ?, ?)",
            t.id, t.path, backup, Json.write(ch.map { (f, p) -> f.name to linkedMapOf("old" to p.first, "new" to p.second) }.toMap(), indent = null), System.currentTimeMillis())
    }

    /** Saves in the library only. */
    fun saveToLibrary(t: DTrack, v: Map<TagField, String>) {
        val ch = changes(t, v)
        if (ch.isEmpty()) return
        record(t, "", ch)
        apply(t, v)
    }

    /** Writes into the file too (after keeping a copy). Throws with a readable message when it cannot. */
    fun saveToFile(t: DTrack, v: Map<TagField, String>) {
        val ch = changes(t, v)
        if (ch.isEmpty()) return
        val src = t.file
        val backup = File(backups, "${t.id}-${System.currentTimeMillis()}.${src.extension}")
        Files.copy(src.toPath(), backup.toPath(), StandardCopyOption.COPY_ATTRIBUTES)
        val tmp = File(src.parentFile, ".${src.name}.seemless-edit")
        try {
            TagWriter.write(backup, tmp, ch.mapValues { it.value.second.ifBlank { null } })
            Files.move(tmp.toPath(), src.toPath(), StandardCopyOption.REPLACE_EXISTING)
        } catch (e: Exception) {
            tmp.delete(); backup.delete(); throw e
        }
        record(t, backup.absolutePath, ch)
        apply(t, v)
        db.update("UPDATE tracks SET size = ?, modified = ? WHERE id = ?", src.length(), src.lastModified(), t.id)
    }

    /** The newest edit not yet undone: (id, backup path or "", changes JSON). */
    fun lastEdit(trackId: Long): Triple<Long, String, String>? =
        db.one("SELECT id, backupPath, changes FROM tag_backups WHERE trackId = ? AND restoredAt IS NULL ORDER BY createdAt DESC LIMIT 1", trackId) { Triple(it.getLong(1), it.getString(2), it.getString(3)) }

    fun undo(t: DTrack) {
        val (id, backup, changes) = lastEdit(t.id) ?: return
        if (backup.isNotEmpty()) {
            val b = File(backup)
            require(b.isFile) { "The saved copy is missing" }
            Files.copy(b.toPath(), t.file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.COPY_ATTRIBUTES)
        }
        @Suppress("UNCHECKED_CAST")
        val o = JsonObj(Json.parse(changes) as Map<String, Any?>)
        val old = TagField.entries.mapNotNull { f -> o.obj(f.name)?.str("old")?.let { f to it } }.toMap()
        apply(t, old)
        db.update("UPDATE tag_backups SET restoredAt = ? WHERE id = ?", System.currentTimeMillis(), id)
        if (backup.isNotEmpty()) { db.update("UPDATE tracks SET size = ?, modified = ? WHERE id = ?", t.file.length(), t.file.lastModified(), t.id); File(backup).delete() }
    }

    // ------------------------------------------------------------------ identification

    var acoustIdKey: String?
        get() = credentials.get("acoustid_key")
        set(v) { credentials.put("acoustid_key", v?.trim()?.ifEmpty { null }) }

    /** Chromaprint's command-line tool, if installed (it is not bundled). */
    fun fpcalc(): File? = (System.getenv("PATH") ?: "").split(File.pathSeparator).flatMap { listOf(File(it, "fpcalc"), File(it, "fpcalc.exe")) }.firstOrNull { it.canExecute() }

    /** AcoustID needs fpcalc and a key; MusicBrainz needs neither. */
    val fingerprintAvailable get() = fpcalc() != null && !acoustIdKey.isNullOrBlank()

    fun identify(t: DTrack, title: String, artist: String?): List<RecognitionMatch> {
        val out = ArrayList<RecognitionMatch>()
        var error: Throwable? = null
        if (fingerprintAvailable) runCatching {
            val p = ProcessBuilder(fpcalc()!!.absolutePath, "-json", t.file.absolutePath).redirectErrorStream(true).start()
            val (fp, dur) = Recognition.parseFpcalc(p.inputStream.bufferedReader().readText().also { p.waitFor() }) ?: error("fpcalc gave no fingerprint")
            out += Recognition.parseAcoustId(Recognition.fetch(Recognition.ACOUSTID_URL, Recognition.acoustIdBody(acoustIdKey!!, fp, dur)))
        }.onFailure { error = it }
        runCatching { out += Recognition.parseMusicBrainz(Recognition.fetch(Recognition.musicBrainzUrl(title, artist, t.durationMs)), t.durationMs) }.onFailure { if (error == null) error = it }
        if (out.isEmpty()) error?.let { throw it }
        return out.sortedByDescending { it.confidence }
    }
}
