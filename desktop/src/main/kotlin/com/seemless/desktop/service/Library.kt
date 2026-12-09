package com.seemless.desktop.service

import com.seemless.core.identity.FileIdentity
import com.seemless.core.lyrics.LrcParser
import com.seemless.core.lyrics.LyricsDocument
import com.seemless.core.lyrics.LyricsSourceType
import com.seemless.core.metadata.EmbeddedPicture
import com.seemless.core.metadata.TagReader
import com.seemless.desktop.audio.Decoders
import com.seemless.desktop.data.DTrack
import com.seemless.desktop.data.Database
import com.seemless.loopengine.FileChannelInput
import java.io.File

data class ScanReport(val found: Int, val added: Int, val updated: Int, val unplayable: Int, val millis: Long)

/** Finds music in the chosen folders and reads its metadata (shared tag reader, shared decoders). */
class Library(private val db: Database) {
    companion object {
        val EXTENSIONS = setOf("mp3", "flac", "ogg", "oga", "opus", "m4a", "m4b", "mp4", "aac", "alac", "wav", "aif", "aiff", "aifc", "wma", "mka", "webm", "ape", "wv", "ac3", "dsf", "caf", "mpc", "tta")
    }

    @Volatile var progress: Pair<Int, Int> = 0 to 0; private set
    /** Called after each scan (album gain and ReplayGain read the new tags). */
    var onScanned: () -> Unit = {}

    fun scan(onProgress: (Int, Int) -> Unit = { _, _ -> }): ScanReport {
        val t0 = System.currentTimeMillis()
        val roots = db.folders().map(::File).filter { it.isDirectory }
        val files = roots.flatMap { r -> r.walkTopDown().onEnter { !it.name.startsWith(".") }.filter { it.isFile && it.extension.lowercase() in EXTENSIONS }.toList() }
        var added = 0; var updated = 0; var bad = 0
        files.forEachIndexed { i, f ->
            progress = i to files.size; onProgress(i, files.size)
            val existing = db.trackByPath(f.absolutePath)
            if (existing != null && existing.size == f.length() && existing.modified == f.lastModified()) return@forEachIndexed
            val t = read(f)
            if (!t.playable) bad++
            val id = db.upsertTrack(t)
            db.setReplayGain(id, runCatching { FileChannelInput.open(f).use { TagReader.read(it).replayGain } }.getOrNull())
            if (existing == null) added++ else updated++
        }
        db.markMissing(files.map { it.absolutePath }.toSet(), roots.map { it.absolutePath })
        progress = files.size to files.size
        runCatching { onScanned() }
        return ScanReport(files.size, added, updated, bad, System.currentTimeMillis() - t0)
    }

    /** Reads one file: tags (shared reader), real codec and duration from the production decoder. */
    fun read(f: File): DTrack {
        val tags = runCatching { FileChannelInput.open(f).use { TagReader.read(it) } }.getOrNull()
        val hash = runCatching { FileChannelInput.open(f).use { FileIdentity.quickHash(it) } }.getOrNull()
        var playable = true
        var duration = 0L; var rate: Int? = tags?.tech?.sampleRate; var ch: Int? = tags?.tech?.channels
        var codec = tags?.tech?.codec
        runCatching {
            Decoders.open(f).use { s ->
                rate = s.sampleRate; ch = s.channels
                duration = if (s.totalFrames > 0) s.totalFrames * 1000 / s.sampleRate else 0
                if (codec == null) codec = s.decodedFormat.substringBefore(" via").substringBefore(",").uppercase().take(12)
                // a file that opens but yields no audio is not playable
                val probe = FloatArray(1024 * s.channels)
                if (s.read(probe, 1024) <= 0) playable = false
            }
        }.onFailure { playable = false }
        return DTrack(
            0, f.absolutePath, f.length(), f.lastModified(), hash, tags?.title?.takeIf { it.isNotBlank() } ?: f.nameWithoutExtension,
            tags?.artist, tags?.album, tags?.albumArtist, tags?.genre, tags?.trackNumber, tags?.discNumber, tags?.year, duration,
            codec, rate, ch, tags?.tech?.bitsPerSample, tags?.hasPicture == true, playable, false, 0, 0,
        )
    }

    fun artwork(t: DTrack): EmbeddedPicture? {
        runCatching { FileChannelInput.open(t.file).use { TagReader.read(it, includePicture = true).picture } }.getOrNull()?.let { return it }
        // folder artwork next to the file
        val dir = t.file.parentFile ?: return null
        val img = listOf("cover.jpg", "cover.png", "folder.jpg", "folder.png", "front.jpg", "album.jpg").map { File(dir, it) }.firstOrNull { it.isFile }
        return img?.let { EmbeddedPicture(if (it.extension == "png") "image/png" else "image/jpeg", it.readBytes()) }
    }

    /** Lyrics in the shared priority order: .lrc next to the file, embedded synced, embedded, .txt. */
    fun lyrics(t: DTrack): LyricsDocument? {
        val lrc = File(t.file.parentFile, t.file.nameWithoutExtension + ".lrc")
        if (lrc.isFile) return LrcParser.parse(lrc.readText())
        val embedded = runCatching { FileChannelInput.open(t.file).use { TagReader.read(it).lyrics } }.getOrDefault(emptyList())
        embedded.firstOrNull { it.synced }?.let { return it }
        embedded.firstOrNull()?.let { return it }
        val txt = File(t.file.parentFile, t.file.nameWithoutExtension + ".txt")
        if (txt.isFile) return LrcParser.parsePlain(txt.readText(), LyricsSourceType.EXTERNAL_TXT)
        return null
    }
}
