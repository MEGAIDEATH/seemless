package com.seemless.app.lyrics

import androidx.core.net.toUri
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import com.seemless.app.data.db.SeemlessDatabase
import com.seemless.app.data.db.TrackEntity
import com.seemless.app.data.prefs.SettingsRepository
import com.seemless.app.playback.engine.ContentInput
import com.seemless.core.lyrics.LrcParser
import com.seemless.core.lyrics.LyricsDocument
import com.seemless.core.lyrics.LyricsPriority
import com.seemless.core.lyrics.LyricsSourceType
import com.seemless.core.metadata.TagReader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction

data class LyricsResult(
    val available: Map<LyricsSourceType, LyricsDocument>,
    val chosen: LyricsSourceType?,
    /** Set when external lyrics files could exist but the folder is not readable. */
    val folderAccessHint: Boolean,
) {
    val document: LyricsDocument? get() = chosen?.let { available[it] }
}

/**
 * Finds lyrics for a track from four sources (priority: synced .lrc file → embedded synced →
 * embedded plain → .txt file; the user can pick another source per track).
 *
 * External files are matched by the audio file's name ("Song.flac" → "Song.lrc"/"Song.txt") and
 * by "Artist - Title.lrc" / "Title.lrc". Android 11+ only lets an app read non-media files such
 * as .lrc through folders the user granted with the system picker, so external lookup uses those
 * folder grants; on Android 10 and older the files are read directly.
 */
class LyricsRepository(
    private val context: Context,
    private val db: SeemlessDatabase,
    private val settings: SettingsRepository,
) {
    suspend fun load(track: TrackEntity): LyricsResult = withContext(Dispatchers.IO) {
        val found = LinkedHashMap<LyricsSourceType, LyricsDocument>()
        runCatching {
            ContentInput.open(context, track.uri.toUri()).use { TagReader.read(it).lyrics }
        }.getOrDefault(emptyList()).forEach { doc -> found.putIfAbsent(doc.source, doc) }

        var hint = false
        val base = track.displayName.substringBeforeLast('.')
        val names = buildList {
            add(base)
            track.artist?.let { add("${it} - ${track.title}") }
            add(track.title)
        }.distinct()
        val external = readExternal(track, names)
        if (external == null) hint = true
        external?.forEach { (ext, text) ->
            if (ext == "lrc") {
                val doc = LrcParser.parse(text, LyricsSourceType.EXTERNAL_LRC)
                if (doc.lines.isNotEmpty()) found.putIfAbsent(doc.source, doc)
            } else {
                val doc = LrcParser.parsePlain(text, LyricsSourceType.EXTERNAL_TXT)
                if (doc.lines.isNotEmpty()) found.putIfAbsent(LyricsSourceType.EXTERNAL_TXT, doc)
            }
        }
        val preferred = track.preferredLyricsSource?.let { runCatching { LyricsSourceType.valueOf(it) }.getOrNull() }
        LyricsResult(found, LyricsPriority.choose(found.keys, preferred), hint && found.isEmpty())
    }

    suspend fun setPreferred(trackId: Long, source: LyricsSourceType?) = db.tracks().setLyricsSource(trackId, source?.name)

    /**
     * Returns found (extension → text) pairs, or null when the folder could not be searched at all.
     */
    private suspend fun readExternal(track: TrackEntity, names: List<String>): List<Pair<String, String>>? {
        val out = ArrayList<Pair<String, String>>()
        var searched = false
        // 1) granted folder trees (SAF)
        val trees = settings.current().libraryFolders.map(Uri::parse)
        for (tree in trees) {
            val treeDocId = runCatching { DocumentsContract.getTreeDocumentId(tree) }.getOrNull() ?: continue
            val parentDocId = when {
                track.source == "SAF" && track.uri.startsWith(tree.toString()) ->
                    runCatching { DocumentsContract.getDocumentId(track.uri.toUri()) }.getOrNull()?.substringBeforeLast('/')
                else -> mediaStoreFolderDocId(treeDocId, track.folder)
            } ?: continue
            searched = true
            for (n in names) for (ext in listOf("lrc", "txt")) {
                val doc = DocumentsContract.buildDocumentUriUsingTree(tree, "$parentDocId/$n.$ext")
                readText(doc)?.let { out += ext to it }
            }
            if (out.isNotEmpty()) return out
        }
        // 2) direct file access (Android 10 and older with storage permission)
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.Q && track.folder.isNotEmpty()) {
            @Suppress("DEPRECATION")
            val dir = File(Environment.getExternalStorageDirectory(), track.folder)
            if (dir.isDirectory) {
                searched = true
                for (n in names) for (ext in listOf("lrc", "txt")) {
                    val f = File(dir, "$n.$ext")
                    if (f.isFile && f.length() < MAX_BYTES) runCatching { decode(f.readBytes()) }.getOrNull()?.let { out += ext to it }
                }
            }
        }
        return if (searched) out else null
    }

    /** Maps a MediaStore relative folder ("Music/Album/") into a granted tree on primary storage. */
    private fun mediaStoreFolderDocId(treeDocId: String, folder: String): String? {
        val volume = treeDocId.substringBefore(':')
        val treePath = treeDocId.substringAfter(':', "").trim('/')
        val rel = folder.trim('/')
        if (volume != "primary") return null
        if (treePath.isNotEmpty() && !(rel == treePath || rel.startsWith("$treePath/"))) return null
        return "primary:$rel"
    }

    private fun readText(uri: Uri): String? = runCatching {
        context.contentResolver.openInputStream(uri)?.use { s ->
            val bytes = s.readBytes()
            if (bytes.size > MAX_BYTES) null else decode(bytes)
        }
    }.getOrNull()

    companion object {
        const val MAX_BYTES = 1_000_000

        /** UTF-8/UTF-16 with BOM, strict UTF-8, then Windows-1256 (Arabic) and Windows-1252 fallbacks. */
        fun decode(bytes: ByteArray): String {
            if (bytes.size >= 2 && bytes[0] == 0xFF.toByte() && bytes[1] == 0xFE.toByte()) return String(bytes, Charsets.UTF_16LE).removePrefix("\uFEFF")
            if (bytes.size >= 2 && bytes[0] == 0xFE.toByte() && bytes[1] == 0xFF.toByte()) return String(bytes, Charsets.UTF_16BE).removePrefix("\uFEFF")
            try {
                return Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes)).toString().removePrefix("\uFEFF")
            } catch (_: CharacterCodingException) { }
            val highBytes = bytes.count { it.toInt() and 0x80 != 0 }
            val cs = if (highBytes > bytes.size / 10 && Charset.isSupported("windows-1256")) Charset.forName("windows-1256") else Charset.forName("windows-1252")
            return String(bytes, cs)
        }
    }
}
