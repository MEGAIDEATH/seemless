package com.seemless.core.metadata

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile

/** Fields the metadata editor changes. Everything else in the file is kept as it was. */
enum class TagField { TITLE, ARTIST, ALBUM, ALBUM_ARTIST, GENRE, YEAR, TRACK, DISC, COMPOSER }

/**
 * Writes tag changes into a copy of a music file: FLAC (Vorbis comments, pictures) and MP3 (ID3v2.3
 * and 2.4). Unrelated tags, embedded lyrics and artwork are kept, and the audio data is copied byte
 * for byte. The source is never modified: the result goes to [write]'s output file, which the caller
 * puts in place only after the user agreed and a backup exists.
 */
object TagWriter {
    class UnsupportedFormat(msg: String) : Exception(msg)

    /** Whether [file]'s format can be written. */
    fun canWrite(file: File): Boolean = runCatching { format(file) != null }.getOrDefault(false)

    private fun format(f: File): String? {
        val head = ByteArray(10)
        RandomAccessFile(f, "r").use { if (it.length() < 10) return null; it.readFully(head) }
        val s = String(head, 0, 4, Charsets.ISO_8859_1)
        return when {
            s == "fLaC" -> "flac"
            s.startsWith("ID3") && head[3].toInt() in 3..4 -> "mp3"
            (head[0].toInt() and 0xff) == 0xff && (head[1].toInt() and 0xe0) == 0xe0 -> "mp3"
            else -> null
        }
    }

    /**
     * Writes [src] with [edits] applied (null or blank removes the field) and, if given, [picture]
     * as the front cover, to [out].
     */
    fun write(src: File, out: File, edits: Map<TagField, String?>, picture: EmbeddedPicture? = null) {
        when (format(src)) {
            "flac" -> Flac.write(src, out, edits, picture)
            "mp3" -> Id3.write(src, out, edits, picture)
            else -> throw UnsupportedFormat("Writing tags is supported for FLAC and MP3 files")
        }
    }

    private fun copyTail(src: File, from: Long, out: java.io.OutputStream) {
        RandomAccessFile(src, "r").use { r ->
            r.seek(from)
            val buf = ByteArray(1 shl 16)
            while (true) { val n = r.read(buf); if (n <= 0) break; out.write(buf, 0, n) }
        }
    }

    // ------------------------------------------------------------------ FLAC

    private object Flac {
        private val KEYS = mapOf(
            TagField.TITLE to listOf("TITLE"), TagField.ARTIST to listOf("ARTIST"), TagField.ALBUM to listOf("ALBUM"),
            TagField.ALBUM_ARTIST to listOf("ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST"), TagField.GENRE to listOf("GENRE"),
            TagField.YEAR to listOf("DATE", "YEAR"), TagField.TRACK to listOf("TRACKNUMBER"), TagField.DISC to listOf("DISCNUMBER"),
            TagField.COMPOSER to listOf("COMPOSER"),
        )

        private class Block(val type: Int, val data: ByteArray)

        fun write(src: File, out: File, edits: Map<TagField, String?>, picture: EmbeddedPicture?) {
            val blocks = ArrayList<Block>()
            var audioStart: Long
            RandomAccessFile(src, "r").use { r ->
                r.seek(4)
                while (true) {
                    val h = ByteArray(4); r.readFully(h)
                    val last = h[0].toInt() and 0x80 != 0
                    val type = h[0].toInt() and 0x7f
                    val len = ((h[1].toInt() and 0xff) shl 16) or ((h[2].toInt() and 0xff) shl 8) or (h[3].toInt() and 0xff)
                    val d = ByteArray(len); r.readFully(d)
                    blocks += Block(type, d)
                    if (last) break
                }
                audioStart = r.filePointer
            }
            require(blocks.firstOrNull()?.type == 0) { "FLAC without STREAMINFO" }
            val oldComment = blocks.firstOrNull { it.type == 4 }?.data
            val (vendor, comments) = oldComment?.let(::parseComments) ?: ("Seemless" to emptyList())
            val dropped = edits.keys.flatMap { KEYS.getValue(it) }.toSet()
            val kept = comments.filter { c -> c.substringBefore('=').uppercase() !in dropped }
            val added = edits.mapNotNull { (f, v) -> v?.trim()?.takeIf { it.isNotEmpty() }?.let { KEYS.getValue(f).first() + "=" + it } }
            val newComment = Block(4, encodeComments(vendor, kept + added))
            val others = blocks.filter { it.type != 4 && it.type != 1 && !(picture != null && it.type == 6) }
            val result = ArrayList<Block>()
            result += others.first() // STREAMINFO stays first
            result += newComment
            result += others.drop(1)
            if (picture != null) result += Block(6, encodePicture(picture))
            val oldSpace = audioStart - 4
            val needed = result.sumOf { 4L + it.data.size }
            // reuse the old space with padding when the new tags fit, otherwise leave 4 KiB of padding
            val padding = if (needed + 4 <= oldSpace) (oldSpace - needed - 4).toInt() else 4096
            result += Block(1, ByteArray(padding))
            out.outputStream().buffered().use { o ->
                o.write("fLaC".toByteArray(Charsets.ISO_8859_1))
                result.forEachIndexed { i, b ->
                    require(b.data.size < (1 shl 24)) { "metadata block too large" }
                    o.write((if (i == result.lastIndex) 0x80 else 0) or b.type)
                    o.write(b.data.size shr 16 and 0xff); o.write(b.data.size shr 8 and 0xff); o.write(b.data.size and 0xff)
                    o.write(b.data)
                }
                copyTail(src, audioStart, o)
            }
        }

        private fun le32(b: ByteArray, p: Int) = (b[p].toInt() and 0xff) or ((b[p + 1].toInt() and 0xff) shl 8) or ((b[p + 2].toInt() and 0xff) shl 16) or ((b[p + 3].toInt() and 0xff) shl 24)

        private fun parseComments(b: ByteArray): Pair<String, List<String>> {
            var p = 0
            val vl = le32(b, p); p += 4
            val vendor = String(b, p, vl, Charsets.UTF_8); p += vl
            val n = le32(b, p); p += 4
            val list = ArrayList<String>()
            repeat(n) { val l = le32(b, p); p += 4; list += String(b, p, l, Charsets.UTF_8); p += l }
            return vendor to list
        }

        private fun encodeComments(vendor: String, list: List<String>): ByteArray {
            val o = ByteArrayOutputStream()
            fun le(v: Int) { o.write(v and 0xff); o.write(v shr 8 and 0xff); o.write(v shr 16 and 0xff); o.write(v shr 24 and 0xff) }
            val vb = vendor.toByteArray(Charsets.UTF_8); le(vb.size); o.write(vb)
            le(list.size)
            list.forEach { val c = it.toByteArray(Charsets.UTF_8); le(c.size); o.write(c) }
            return o.toByteArray()
        }

        private fun encodePicture(p: EmbeddedPicture): ByteArray {
            val bytes = ByteArrayOutputStream()
            val d = java.io.DataOutputStream(bytes)
            d.writeInt(3) // front cover
            val mime = p.mimeType.toByteArray(Charsets.US_ASCII); d.writeInt(mime.size); d.write(mime)
            d.writeInt(0) // description
            d.writeInt(0); d.writeInt(0); d.writeInt(0); d.writeInt(0) // size and colours unknown
            d.writeInt(p.data.size); d.write(p.data)
            d.flush()
            return bytes.toByteArray()
        }
    }

    // ------------------------------------------------------------------ ID3v2 (MP3)

    private object Id3 {
        private fun frameId(f: TagField, v: Int) = when (f) {
            TagField.TITLE -> "TIT2"; TagField.ARTIST -> "TPE1"; TagField.ALBUM -> "TALB"; TagField.ALBUM_ARTIST -> "TPE2"
            TagField.GENRE -> "TCON"; TagField.YEAR -> if (v == 4) "TDRC" else "TYER"; TagField.TRACK -> "TRCK"; TagField.DISC -> "TPOS"
            TagField.COMPOSER -> "TCOM"
        }

        private class Frame(val id: String, val flags: Int, val body: ByteArray)

        private fun syncsafe(b: ByteArray, p: Int) = ((b[p].toInt() and 0x7f) shl 21) or ((b[p + 1].toInt() and 0x7f) shl 14) or ((b[p + 2].toInt() and 0x7f) shl 7) or (b[p + 3].toInt() and 0x7f)
        private fun be32(b: ByteArray, p: Int) = ((b[p].toInt() and 0xff) shl 24) or ((b[p + 1].toInt() and 0xff) shl 16) or ((b[p + 2].toInt() and 0xff) shl 8) or (b[p + 3].toInt() and 0xff)

        fun write(src: File, out: File, edits: Map<TagField, String?>, picture: EmbeddedPicture?) {
            var version = 4
            var frames = ArrayList<Frame>()
            var audioStart = 0L
            RandomAccessFile(src, "r").use { r ->
                val h = ByteArray(10); r.readFully(h)
                if (String(h, 0, 3, Charsets.ISO_8859_1) == "ID3") {
                    version = h[3].toInt()
                    val flags = h[5].toInt()
                    if (version !in 3..4) throw UnsupportedFormat("ID3v2.$version tags cannot be written")
                    if (flags and 0x80 != 0 || flags and 0x40 != 0) throw UnsupportedFormat("ID3 tags with unsynchronisation or an extended header cannot be written")
                    val size = syncsafe(h, 6)
                    val body = ByteArray(size); r.readFully(body)
                    audioStart = 10L + size + if (version == 4 && flags and 0x10 != 0) 10 else 0
                    var p = 0
                    while (p + 10 <= size) {
                        if (body[p].toInt() == 0) break
                        val id = String(body, p, 4, Charsets.ISO_8859_1)
                        val len = if (version == 4) syncsafe(body, p + 4) else be32(body, p + 4)
                        val fl = ((body[p + 8].toInt() and 0xff) shl 8) or (body[p + 9].toInt() and 0xff)
                        if (len <= 0 || p + 10 + len > size) break
                        frames += Frame(id, fl, body.copyOfRange(p + 10, p + 10 + len))
                        p += 10 + len
                    }
                }
            }
            val editedIds = edits.keys.flatMap { f -> listOf(frameId(f, 3), frameId(f, 4)) }.toSet()
            frames = ArrayList(frames.filter { it.id !in editedIds && !(picture != null && it.id == "APIC") })
            for ((f, v) in edits) {
                val text = v?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                // v2.4: UTF-8; v2.3: UTF-16 with BOM
                val body = if (version == 4) byteArrayOf(3) + text.toByteArray(Charsets.UTF_8)
                    else byteArrayOf(1) + byteArrayOf(0xFF.toByte(), 0xFE.toByte()) + text.toByteArray(Charsets.UTF_16LE)
                frames += Frame(frameId(f, version), 0, body)
            }
            if (picture != null) {
                val b = ByteArrayOutputStream()
                b.write(0); b.write(picture.mimeType.toByteArray(Charsets.ISO_8859_1)); b.write(0); b.write(3); b.write(0); b.write(picture.data)
                frames += Frame("APIC", 0, b.toByteArray())
            }
            val tag = ByteArrayOutputStream()
            for (fr in frames) {
                tag.write(fr.id.toByteArray(Charsets.ISO_8859_1))
                val n = fr.body.size
                if (version == 4) { tag.write(n shr 21 and 0x7f); tag.write(n shr 14 and 0x7f); tag.write(n shr 7 and 0x7f); tag.write(n and 0x7f) }
                else { tag.write(n shr 24 and 0xff); tag.write(n shr 16 and 0xff); tag.write(n shr 8 and 0xff); tag.write(n and 0xff) }
                tag.write(fr.flags shr 8 and 0xff); tag.write(fr.flags and 0xff)
                tag.write(fr.body)
            }
            val padding = 1024
            val size = tag.size() + padding
            require(size < (1 shl 28)) { "tag too large" }
            out.outputStream().buffered().use { o ->
                o.write("ID3".toByteArray(Charsets.ISO_8859_1)); o.write(version); o.write(0); o.write(0)
                o.write(size shr 21 and 0x7f); o.write(size shr 14 and 0x7f); o.write(size shr 7 and 0x7f); o.write(size and 0x7f)
                tag.writeTo(o)
                o.write(ByteArray(padding))
                copyTail(src, audioStart, o)
            }
        }
    }
}
