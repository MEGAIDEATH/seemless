package com.seemless.core.metadata

import com.seemless.core.lyrics.LrcParser
import com.seemless.core.lyrics.LyricsDocument
import com.seemless.core.lyrics.LyricsSourceType
import com.seemless.core.lyrics.SyltDecoder
import com.seemless.loopengine.SeekableInput
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.Charset
import java.util.Base64

data class EmbeddedPicture(val mimeType: String, val data: ByteArray)

/** Technical stream properties found in container headers. */
data class AudioTechInfo(
    val codec: String,
    val sampleRate: Int? = null,
    val bitsPerSample: Int? = null,
    val channels: Int? = null,
    val totalSamples: Long? = null,
)

/** ReplayGain values from tags (dB and linear peak); any may be missing. */
data class ReplayGainTags(val trackGainDb: Double? = null, val albumGainDb: Double? = null, val trackPeak: Double? = null, val albumPeak: Double? = null) {
    val isEmpty get() = trackGainDb == null && albumGainDb == null

    companion object {
        /** From REPLAYGAIN_* key/value pairs (keys upper case), e.g. "-6.48 dB", "0.988". */
        fun from(get: (String) -> String?): ReplayGainTags? {
            fun num(k: String) = get(k)?.trim()?.replace(',', '.')?.let { Regex("^[+-]?[0-9]*\\.?[0-9]+").find(it)?.value?.toDoubleOrNull() }
            val r = ReplayGainTags(num("REPLAYGAIN_TRACK_GAIN"), num("REPLAYGAIN_ALBUM_GAIN"), num("REPLAYGAIN_TRACK_PEAK"), num("REPLAYGAIN_ALBUM_PEAK"))
            return r.takeUnless { it.isEmpty }
        }
    }
}

data class TagData(
    val title: String? = null,
    val artist: String? = null,
    val album: String? = null,
    val albumArtist: String? = null,
    val trackNumber: Int? = null,
    val discNumber: Int? = null,
    val year: Int? = null,
    val genre: String? = null,
    val composer: String? = null,
    val lyrics: List<LyricsDocument> = emptyList(),
    val hasPicture: Boolean = false,
    val picture: EmbeddedPicture? = null,
    val tech: AudioTechInfo? = null,
    val container: String? = null,
    val replayGain: ReplayGainTags? = null,
) {
    /** Fills missing fields of this tag from [other] (used to merge ID3v2 + ID3v1 etc.). */
    fun orElse(other: TagData?): TagData {
        if (other == null) return this
        return TagData(
            title ?: other.title, artist ?: other.artist, album ?: other.album, albumArtist ?: other.albumArtist,
            trackNumber ?: other.trackNumber, discNumber ?: other.discNumber, year ?: other.year, genre ?: other.genre,
            composer ?: other.composer, lyrics.ifEmpty { other.lyrics }, hasPicture || other.hasPicture,
            picture ?: other.picture, tech ?: other.tech, container ?: other.container, replayGain ?: other.replayGain,
        )
    }
}

/**
 * Pure-Kotlin metadata reader for the containers Seemless plays. It reads only the bytes it needs
 * (frame/atom headers are walked, large picture payloads are skipped unless requested), so it is
 * cheap enough to run over thousands of files during a library scan.
 *
 * Supported: ID3v2.2/2.3/2.4 (+ID3v1 fallback) in MP3/AIFF/WAV/FLAC, FLAC metadata blocks,
 * Ogg Vorbis and Opus comments (incl. METADATA_BLOCK_PICTURE), MP4/M4A iTunes atoms, RIFF INFO.
 */
object TagReader {

    fun read(input: SeekableInput, includePicture: Boolean = false): TagData {
        val head = input.readFully(0, 12)
        if (head.size < 4) return TagData()
        val magic4 = String(head, 0, 4, Charsets.ISO_8859_1)
        return try {
            when {
                magic4.startsWith("ID3") -> readId3Prefixed(input, includePicture)
                magic4 == "fLaC" -> Flac.read(input, 0, includePicture)
                magic4 == "OggS" -> Ogg.read(input, includePicture)
                magic4 == "RIFF" || magic4 == "RF64" -> Riff.readWav(input, includePicture)
                magic4 == "FORM" -> Riff.readAiff(input, includePicture)
                head.size >= 8 && String(head, 4, 4, Charsets.ISO_8859_1) == "ftyp" -> Mp4.read(input, includePicture)
                else -> (Id3v1.read(input) ?: TagData()).copy(container = "MPEG")
            }
        } catch (e: Exception) {
            // Malformed metadata must never break scanning; return what we have (nothing).
            TagData()
        }
    }

    private fun readId3Prefixed(input: SeekableInput, includePicture: Boolean): TagData {
        val (tag, end) = Id3v2.read(input, 0, includePicture)
        // FLAC files sometimes carry a leading ID3v2 tag
        val afterMagic = String(input.readFully(end, 4), Charsets.ISO_8859_1)
        if (afterMagic == "fLaC") return tag.orElse(Flac.read(input, end, includePicture))
        return tag.orElse(Id3v1.read(input)).copy(container = "MPEG")
    }
}

internal fun be32(b: ByteArray, o: Int) =
    ((b[o].toInt() and 0xff) shl 24) or ((b[o + 1].toInt() and 0xff) shl 16) or ((b[o + 2].toInt() and 0xff) shl 8) or (b[o + 3].toInt() and 0xff)

internal fun le32(b: ByteArray, o: Int) =
    ((b[o + 3].toInt() and 0xff) shl 24) or ((b[o + 2].toInt() and 0xff) shl 16) or ((b[o + 1].toInt() and 0xff) shl 8) or (b[o].toInt() and 0xff)

internal fun syncsafe(b: ByteArray, o: Int) =
    ((b[o].toInt() and 0x7f) shl 21) or ((b[o + 1].toInt() and 0x7f) shl 14) or ((b[o + 2].toInt() and 0x7f) shl 7) or (b[o + 3].toInt() and 0x7f)

internal fun parseNumber(s: String?): Int? = s?.trim()?.substringBefore('/')?.trim()?.toIntOrNull()
internal fun parseYear(s: String?): Int? = s?.trim()?.take(4)?.toIntOrNull()?.takeIf { it in 1000..9999 }

/** Classifies a lyrics text: LRC-formatted text becomes a synced document. */
internal fun lyricsFromText(text: String?, embedded: Boolean = true): LyricsDocument? {
    if (text.isNullOrBlank()) return null
    return if (LrcParser.looksLikeLrc(text)) {
        LrcParser.parse(text, LyricsSourceType.EMBEDDED_SYNCED).takeIf { it.lines.isNotEmpty() }
    } else LrcParser.parsePlain(text, LyricsSourceType.EMBEDDED_PLAIN).takeIf { it.lines.isNotEmpty() }
}

object Id3v2 {
    private val v1Genres = arrayOf(
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal",
        "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial",
        "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk",
        "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic", "Gothic",
        "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes",
        "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
        "Folk", "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival", "Celtic", "Bluegrass",
        "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic",
        "Humour", "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove",
        "Satire", "Slow Jam", "Club", "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle",
        "Duet", "Punk Rock", "Drum Solo", "A capella", "Euro-House", "Dance Hall",
    )

    fun genreName(index: Int): String? = v1Genres.getOrNull(index)

    /** Resolves "(13)", "13", "(13)Pop" and "Pop" to a genre name. */
    fun resolveGenre(raw: String?): String? {
        val s = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val m = Regex("""^\((\d+)\)(.*)$""").find(s)
        if (m != null) return m.groupValues[2].trim().ifEmpty { genreName(m.groupValues[1].toInt()) ?: s }
        return s.toIntOrNull()?.let { genreName(it) } ?: s
    }

    /** Reads an ID3v2 tag at [offset]; returns the tag and the offset just after it. */
    fun read(input: SeekableInput, offset: Long, includePicture: Boolean): Pair<TagData, Long> {
        val h = input.readFully(offset, 10)
        if (h.size < 10 || String(h, 0, 3, Charsets.ISO_8859_1) != "ID3") return TagData() to offset
        val major = h[3].toInt()
        val flags = h[5].toInt()
        val size = syncsafe(h, 6).toLong()
        val footer = if (major == 4 && flags and 0x10 != 0) 10 else 0
        val end = offset + 10 + size + footer
        if (major !in 2..4) return TagData() to end
        val tagUnsync = flags and 0x80 != 0
        var pos = offset + 10
        if (flags and 0x40 != 0 && major >= 3) {
            val eh = input.readFully(pos, 4)
            pos += if (major == 4) syncsafe(eh, 0).toLong() else (be32(eh, 0) + 4).toLong()
        }
        val text = HashMap<String, String>()
        val txxx = HashMap<String, String>()
        val lyrics = ArrayList<LyricsDocument>()
        var hasPicture = false
        var picture: EmbeddedPicture? = null
        val idLen = if (major == 2) 3 else 4
        val hdrLen = if (major == 2) 6 else 10
        val limit = offset + 10 + size
        while (pos + hdrLen <= limit) {
            val fh = input.readFully(pos, hdrLen)
            if (fh.size < hdrLen || fh[0].toInt() == 0) break
            val id = String(fh, 0, idLen, Charsets.ISO_8859_1)
            val fsize = when (major) {
                2 -> ((fh[3].toInt() and 0xff) shl 16) or ((fh[4].toInt() and 0xff) shl 8) or (fh[5].toInt() and 0xff)
                3 -> be32(fh, 4)
                else -> syncsafe(fh, 4)
            }
            if (fsize <= 0 || pos + hdrLen + fsize > limit) break
            val fflags = if (major >= 3) ((fh[8].toInt() and 0xff) shl 8) or (fh[9].toInt() and 0xff) else 0
            val bodyPos = pos + hdrLen
            pos = bodyPos + fsize
            val isPic = id == "APIC" || id == "PIC"
            if (isPic) hasPicture = true
            val wanted = id.startsWith("T") || id in setOf("USLT", "ULT", "SYLT", "SLT") || (isPic && includePicture && picture == null)
            if (!wanted || fsize > 64 * 1024 * 1024) continue
            // compression/encryption (v2.3: 0x80/0x40 in low byte; v2.4: 0x08/0x04) are not supported
            if (major == 3 && fflags and 0x00C0 != 0) continue
            if (major == 4 && fflags and 0x000C != 0) continue
            var body = input.readFully(bodyPos, fsize)
            if (major == 4 && fflags and 0x0001 != 0 && body.size >= 4) body = body.copyOfRange(4, body.size) // data length indicator
            if (tagUnsync || (major == 4 && fflags and 0x0002 != 0)) body = deUnsync(body)
            when {
                isPic -> picture = decodePicture(body, major)
                id == "USLT" || id == "ULT" -> decodeUslt(body)?.let { lyrics += it }
                id == "SYLT" || id == "SLT" -> SyltDecoder.decode(body)?.let { lyrics += it }
                id == "TXXX" || id == "TXX" -> {
                    val enc = body[0].toInt()
                    val descEnd = SyltDecoder.skipString(body, 1, enc)
                    val desc = decodeText(body.copyOfRange(1, descEnd), enc).trim().uppercase()
                    val value = decodeText(body.copyOfRange(descEnd, body.size), enc)
                    if (desc == "LYRICS" || desc == "UNSYNCEDLYRICS" || desc == "UNSYNCED LYRICS") lyricsFromText(value)?.let { lyrics += it }
                    else if (desc.startsWith("REPLAYGAIN_")) txxx[desc] = value.trimEnd('\u0000')
                }
                id.startsWith("T") && body.isNotEmpty() -> text[id] = decodeText(body.copyOfRange(1, body.size), body[0].toInt())
            }
        }
        fun t(v4: String, v2: String) = (text[v4] ?: text[v2])?.split('\u0000')?.firstOrNull { it.isNotBlank() }?.trim()
        val tag = TagData(
            title = t("TIT2", "TT2"),
            artist = t("TPE1", "TP1"),
            album = t("TALB", "TAL"),
            albumArtist = t("TPE2", "TP2"),
            trackNumber = parseNumber(t("TRCK", "TRK")),
            discNumber = parseNumber(t("TPOS", "TPA")),
            year = parseYear(t("TDRC", "TYE") ?: t("TYER", "TYE") ?: t("TDOR", "TOR")),
            genre = resolveGenre(t("TCON", "TCO")),
            composer = t("TCOM", "TCM"),
            lyrics = lyrics,
            hasPicture = hasPicture,
            picture = picture,
            replayGain = ReplayGainTags.from { txxx[it] },
        )
        return tag to end
    }

    private fun deUnsync(b: ByteArray): ByteArray {
        val out = java.io.ByteArrayOutputStream(b.size)
        var i = 0
        while (i < b.size) {
            out.write(b[i].toInt())
            if (b[i] == 0xFF.toByte() && i + 1 < b.size && b[i + 1].toInt() == 0) i++
            i++
        }
        return out.toByteArray()
    }

    internal fun decodeText(b: ByteArray, enc: Int): String {
        val cs: Charset = SyltDecoder.charsetOf(enc, b, 0)
        var s = String(b, cs)
        s = s.removePrefix("\uFEFF")
        return s.trimEnd('\u0000')
    }

    private fun decodeUslt(body: ByteArray): LyricsDocument? {
        if (body.size < 5) return null
        val enc = body[0].toInt()
        val descEnd = SyltDecoder.skipString(body, 4, enc)
        if (descEnd >= body.size) return null
        return lyricsFromText(decodeText(body.copyOfRange(descEnd, body.size), enc))
    }

    private fun decodePicture(body: ByteArray, major: Int): EmbeddedPicture? {
        if (body.size < 4) return null
        val enc = body[0].toInt()
        var p: Int
        val mime: String
        if (major == 2) {
            val fmt = String(body, 1, 3, Charsets.ISO_8859_1).uppercase()
            mime = if (fmt == "PNG") "image/png" else "image/jpeg"
            p = 4
        } else {
            val mEnd = body.indexOf(0, 1)
            if (mEnd < 0) return null
            mime = String(body, 1, mEnd - 1, Charsets.ISO_8859_1).ifEmpty { "image/jpeg" }
            p = mEnd + 1
        }
        p += 1 // picture type
        p = SyltDecoder.skipString(body, p, enc)
        if (p >= body.size) return null
        return EmbeddedPicture(mime, body.copyOfRange(p, body.size))
    }

    private fun ByteArray.indexOf(v: Int, from: Int): Int {
        for (i in from until size) if (this[i].toInt() == v) return i
        return -1
    }
}

object Id3v1 {
    fun read(input: SeekableInput): TagData? {
        if (input.size < 128) return null
        val b = input.readFully(input.size - 128, 128)
        if (String(b, 0, 3, Charsets.ISO_8859_1) != "TAG") return null
        fun s(o: Int, l: Int) = String(b, o, l, Charsets.ISO_8859_1).trimEnd('\u0000', ' ').ifBlank { null }
        val track = if (b[125].toInt() == 0 && b[126].toInt() != 0) b[126].toInt() and 0xff else null
        return TagData(
            title = s(3, 30), artist = s(33, 30), album = s(63, 30), year = parseYear(s(93, 4)),
            trackNumber = track, genre = Id3v2.genreName(b[127].toInt() and 0xff),
        )
    }
}

/** Vorbis-comment block parsing shared by FLAC and Ogg. */
internal class VorbisComments {
    val fields = LinkedHashMap<String, MutableList<String>>()
    var picture: EmbeddedPicture? = null
    var hasPicture = false

    fun add(entry: String, includePicture: Boolean) {
        val eq = entry.indexOf('=')
        if (eq <= 0) return
        val key = entry.substring(0, eq).uppercase()
        val value = entry.substring(eq + 1)
        if (key == "METADATA_BLOCK_PICTURE" || key == "COVERART") {
            hasPicture = true
            if (includePicture && picture == null) {
                picture = runCatching {
                    val raw = Base64.getDecoder().decode(value.trim())
                    if (key == "COVERART") EmbeddedPicture("image/jpeg", raw) else Flac.parsePictureBlock(raw)
                }.getOrNull()
            }
            return
        }
        fields.getOrPut(key) { ArrayList() } += value
    }

    fun toTag(): TagData {
        fun f(vararg k: String) = k.firstNotNullOfOrNull { fields[it]?.firstOrNull { v -> v.isNotBlank() }?.trim() }
        val lyr = ArrayList<LyricsDocument>()
        for (k in listOf("LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS", "SYNCEDLYRICS")) {
            fields[k]?.firstOrNull()?.let { lyricsFromText(it)?.let(lyr::add) }
        }
        return TagData(
            title = f("TITLE"), artist = f("ARTIST"), album = f("ALBUM"),
            albumArtist = f("ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST"),
            trackNumber = parseNumber(f("TRACKNUMBER", "TRACK")), discNumber = parseNumber(f("DISCNUMBER", "DISC")),
            year = parseYear(f("DATE", "YEAR", "ORIGINALDATE")), genre = f("GENRE"), composer = f("COMPOSER"),
            lyrics = lyr.distinctBy { it.synced }, hasPicture = hasPicture, picture = picture,
            replayGain = ReplayGainTags.from { f(it) },
        )
    }
}

object Flac {
    fun read(input: SeekableInput, offset: Long, includePicture: Boolean): TagData {
        if (String(input.readFully(offset, 4), Charsets.ISO_8859_1) != "fLaC") return TagData()
        var pos = offset + 4
        var tech: AudioTechInfo? = null
        val vc = VorbisComments()
        var pic: EmbeddedPicture? = null
        var hasPic = false
        while (pos + 4 <= input.size) {
            val h = input.readFully(pos, 4)
            val last = h[0].toInt() and 0x80 != 0
            val type = h[0].toInt() and 0x7f
            val len = ((h[1].toInt() and 0xff) shl 16) or ((h[2].toInt() and 0xff) shl 8) or (h[3].toInt() and 0xff)
            val body = pos + 4
            when (type) {
                0 -> {
                    val b = input.readFully(body, 34)
                    if (b.size >= 18) {
                        val sr = ((b[10].toInt() and 0xff) shl 12) or ((b[11].toInt() and 0xff) shl 4) or ((b[12].toInt() and 0xf0) shr 4)
                        val ch = ((b[12].toInt() and 0x0e) shr 1) + 1
                        val bps = (((b[12].toInt() and 0x01) shl 4) or ((b[13].toInt() and 0xf0) shr 4)) + 1
                        val total = ((b[13].toLong() and 0x0f) shl 32) or (be32(b, 14).toLong() and 0xffffffffL)
                        tech = AudioTechInfo("FLAC", sr, bps, ch, total.takeIf { it > 0 })
                    }
                }
                4 -> parseVorbisCommentBlock(input.readFully(body, len), vc, includePicture)
                6 -> {
                    hasPic = true
                    if (includePicture && pic == null) pic = parsePictureBlock(input.readFully(body, len))
                }
            }
            pos = body + len
            if (last) break
        }
        val tag = vc.toTag()
        return tag.copy(hasPicture = hasPic || tag.hasPicture, picture = pic ?: tag.picture, tech = tech, container = "FLAC")
    }

    internal fun parseVorbisCommentBlock(b: ByteArray, vc: VorbisComments, includePicture: Boolean) {
        val bb = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
        val vendorLen = bb.int
        if (vendorLen < 0 || vendorLen > bb.remaining()) return
        bb.position(bb.position() + vendorLen)
        val count = bb.int
        repeat(count.coerceAtMost(10_000)) {
            if (bb.remaining() < 4) return
            val l = bb.int
            if (l < 0 || l > bb.remaining()) return
            val s = String(b, bb.position(), l, Charsets.UTF_8)
            bb.position(bb.position() + l)
            vc.add(s, includePicture)
        }
    }

    fun parsePictureBlock(b: ByteArray): EmbeddedPicture? {
        val bb = ByteBuffer.wrap(b).order(ByteOrder.BIG_ENDIAN)
        if (bb.remaining() < 8) return null
        bb.int // picture type
        val mimeLen = bb.int
        if (mimeLen < 0 || mimeLen > bb.remaining()) return null
        val mime = String(b, bb.position(), mimeLen, Charsets.US_ASCII)
        bb.position(bb.position() + mimeLen)
        val descLen = bb.int
        if (descLen < 0 || descLen > bb.remaining()) return null
        bb.position(bb.position() + descLen + 16)
        val dataLen = bb.int
        if (dataLen <= 0 || dataLen > bb.remaining()) return null
        return EmbeddedPicture(mime.ifEmpty { "image/jpeg" }, b.copyOfRange(bb.position(), bb.position() + dataLen))
    }
}

/** Ogg Vorbis / Opus: reads the identification and comment packets of the first logical stream. */
object Ogg {
    private class PacketStream(val input: SeekableInput) {
        private var pagePos = 0L
        private var segTable = ByteArray(0)
        private var segIndex = 0
        private var dataPos = 0L
        private var segRemain = 0
        private var packetEnded = false
        var serial = -1

        private fun loadPage(): Boolean {
            val h = input.readFully(pagePos, 27)
            if (h.size < 27 || String(h, 0, 4, Charsets.ISO_8859_1) != "OggS") return false
            val ser = le32(h, 14)
            if (serial == -1) serial = ser
            val nseg = h[26].toInt() and 0xff
            segTable = input.readFully(pagePos + 27, nseg)
            var bodyLen = 0L
            for (s in segTable) bodyLen += s.toInt() and 0xff
            dataPos = pagePos + 27 + nseg
            val next = dataPos + bodyLen
            segIndex = 0
            val thisPage = pagePos
            pagePos = next
            if (ser != serial) { segTable = ByteArray(0); return thisPage < input.size && loadPage() }
            return true
        }

        /** Advances to the next segment; returns false at end of input. */
        private fun nextSegment(): Boolean {
            while (segIndex >= segTable.size) if (!loadPage()) return false
            segRemain = segTable[segIndex++].toInt() and 0xff
            packetEnded = segRemain < 255
            return true
        }

        /** Reads up to [n] bytes of the current packet (fewer at packet end). */
        fun read(n: Int): ByteArray {
            val out = java.io.ByteArrayOutputStream(minOf(n, 1 shl 16))
            var need = n
            while (need > 0) {
                if (segRemain == 0) {
                    if (packetEnded) break
                    if (!nextSegment()) break
                    if (segRemain == 0) break
                }
                val take = minOf(need, segRemain)
                out.write(input.readFully(dataPos, take))
                dataPos += take; segRemain -= take; need -= take
            }
            return out.toByteArray()
        }

        fun skip(n: Long) {
            var need = n
            while (need > 0) {
                if (segRemain == 0) {
                    if (packetEnded || !nextSegment() || segRemain == 0) return
                }
                val take = minOf(need, segRemain.toLong()).toInt()
                dataPos += take; segRemain -= take; need -= take
            }
        }

        /** Starts the next packet (discarding the rest of the current one). */
        fun nextPacket(): Boolean {
            while (!(packetEnded && segRemain == 0)) {
                if (segRemain > 0) skip(segRemain.toLong()) else if (!nextSegment()) return false
            }
            packetEnded = false
            return nextSegment()
        }

        fun begin(): Boolean = nextSegment()
    }

    fun read(input: SeekableInput, includePicture: Boolean): TagData {
        val ps = PacketStream(input)
        if (!ps.begin()) return TagData()
        val id = ps.read(64)
        val tech: AudioTechInfo
        val isOpus: Boolean
        when {
            id.size >= 30 && id[0].toInt() == 1 && String(id, 1, 6, Charsets.ISO_8859_1) == "vorbis" -> {
                isOpus = false
                tech = AudioTechInfo("Vorbis", le32(id, 12), null, id[11].toInt() and 0xff)
            }
            id.size >= 19 && String(id, 0, 8, Charsets.ISO_8859_1) == "OpusHead" -> {
                isOpus = true
                // Opus always decodes at 48 kHz; the header's input rate is informational only.
                tech = AudioTechInfo("Opus", 48000, null, id[9].toInt() and 0xff)
            }
            else -> return TagData(container = "Ogg")
        }
        if (!ps.nextPacket()) return TagData(tech = tech, container = "Ogg")
        val magic = ps.read(if (isOpus) 8 else 7)
        val ok = if (isOpus) String(magic, Charsets.ISO_8859_1) == "OpusTags" else magic.size == 7 && magic[0].toInt() == 3
        if (!ok) return TagData(tech = tech, container = "Ogg")
        val vc = VorbisComments()
        val vendorLen = le32(ps.read(4), 0)
        ps.skip(vendorLen.toLong())
        val count = le32(ps.read(4), 0)
        repeat(count.coerceIn(0, 10_000)) {
            val lb = ps.read(4)
            if (lb.size < 4) return@repeat
            val len = le32(lb, 0)
            if (len < 0) return@repeat
            // peek the key; skip huge picture values unless requested
            val keyProbe = ps.read(minOf(len, 32))
            val keyStr = String(keyProbe, Charsets.UTF_8)
            val isPic = keyStr.uppercase().startsWith("METADATA_BLOCK_PICTURE=") || keyStr.uppercase().startsWith("COVERART=")
            if (isPic && !includePicture) {
                vc.hasPicture = true
                ps.skip((len - keyProbe.size).toLong())
            } else if (len > 16 * 1024 * 1024) {
                ps.skip((len - keyProbe.size).toLong())
            } else {
                val rest = ps.read(len - keyProbe.size)
                vc.add(String(keyProbe + rest, Charsets.UTF_8), includePicture)
            }
        }
        return vc.toTag().copy(tech = tech, container = "Ogg")
    }
}

object Mp4 {
    private val containers = setOf("moov", "udta", "trak", "mdia", "minf", "stbl", "ilst")

    fun read(input: SeekableInput, includePicture: Boolean): TagData {
        val items = HashMap<String, ByteArray>()
        var hasPic = false
        var pic: EmbeddedPicture? = null
        var tech: AudioTechInfo? = null
        val freeform = HashMap<String, String>()

        fun walk(start: Long, end: Long, depth: Int) {
            var pos = start
            while (pos + 8 <= end && depth < 12) {
                val h = input.readFully(pos, 16)
                if (h.size < 8) return
                var size = be32(h, 0).toLong() and 0xffffffffL
                val type = String(h, 4, 4, Charsets.ISO_8859_1)
                var hdr = 8
                if (size == 1L && h.size >= 16) { size = ByteBuffer.wrap(h, 8, 8).long; hdr = 16 }
                if (size == 0L) size = end - pos
                if (size < hdr) return
                val body = pos + hdr
                val boxEnd = minOf(end, pos + size)
                when {
                    type == "meta" -> walk(body + 4, boxEnd, depth + 1) // full box
                    type == "stsd" -> {
                        val b = input.readFully(body + 8, 44)
                        if (b.size >= 36) {
                            val fmt = String(b, 4, 4, Charsets.ISO_8859_1)
                            val ch = ((b[24].toInt() and 0xff) shl 8) or (b[25].toInt() and 0xff)
                            val bits = ((b[26].toInt() and 0xff) shl 8) or (b[27].toInt() and 0xff)
                            val sr = ((b[32].toInt() and 0xff) shl 8) or (b[33].toInt() and 0xff)
                            val codec = when (fmt) { "mp4a" -> "AAC"; "alac" -> "ALAC"; "fLaC" -> "FLAC"; "Opus" -> "Opus"; "ac-3" -> "AC-3"; "ec-3" -> "E-AC-3"; else -> fmt }
                            // AAC is decoded to the codec's own output depth; header "16" is not a source bit depth.
                            tech = AudioTechInfo(codec, sr.takeIf { it > 0 }, bits.takeIf { codec == "ALAC" || codec == "FLAC" }, ch.takeIf { it > 0 })
                            if (fmt == "alac") {
                                // the nested 'alac' cookie carries exact bit depth and sample rate
                                val cookie = input.readFully(body + 8 + 36, 36)
                                if (cookie.size >= 36 && String(cookie, 4, 4, Charsets.ISO_8859_1) == "alac") {
                                    val depth = cookie[17].toInt() and 0xff
                                    val rate = be32(cookie, 32)
                                    tech = AudioTechInfo("ALAC", rate.takeIf { it > 0 } ?: tech?.sampleRate, depth.takeIf { it > 0 }, cookie[21].toInt() and 0xff)
                                }
                            }
                        }
                    }
                    type in containers -> walk(body, boxEnd, depth + 1)
                    depth >= 1 && (type.startsWith("©") || type in setOf("aART", "trkn", "disk", "covr", "gnre", "----")) -> {
                        if (type == "covr") {
                            hasPic = true
                            if (includePicture && pic == null) {
                                val d = input.readFully(body, (boxEnd - body).toInt().coerceAtMost(32 * 1024 * 1024))
                                if (d.size > 16 && String(d, 4, 4, Charsets.ISO_8859_1) == "data") {
                                    val dataType = be32(d, 8)
                                    val len = be32(d, 0)
                                    pic = EmbeddedPicture(if (dataType == 14) "image/png" else "image/jpeg", d.copyOfRange(16, minOf(len, d.size)))
                                }
                            }
                        } else if (boxEnd - body < 4 * 1024 * 1024) {
                            val d = input.readFully(body, (boxEnd - body).toInt())
                            if (type == "----") parseFreeform(d)?.let { freeform[it.first] = it.second }
                            else if (d.size > 16 && String(d, 4, 4, Charsets.ISO_8859_1) == "data") items[type] = d.copyOfRange(16, minOf(be32(d, 0), d.size))
                        }
                    }
                }
                pos = boxEnd
            }
        }
        walk(0, input.size, 0)

        fun str(k: String) = items[k]?.let { String(it, Charsets.UTF_8).trim().ifEmpty { null } }
        fun pair(k: String) = items[k]?.takeIf { it.size >= 4 }?.let { ((it[2].toInt() and 0xff) shl 8) or (it[3].toInt() and 0xff) }?.takeIf { it > 0 }
        val genre = str("©gen") ?: items["gnre"]?.takeIf { it.size >= 2 }?.let { Id3v2.genreName((((it[0].toInt() and 0xff) shl 8) or (it[1].toInt() and 0xff)) - 1) }
        val lyr = listOfNotNull(lyricsFromText(str("©lyr") ?: freeform["LYRICS"]))
        return TagData(
            title = str("©nam"), artist = str("©ART"), album = str("©alb"), albumArtist = str("aART"),
            trackNumber = pair("trkn"), discNumber = pair("disk"), year = parseYear(str("©day")), genre = genre,
            composer = str("©wrt"), lyrics = lyr, hasPicture = hasPic, picture = pic, tech = tech, container = "MP4",
            replayGain = ReplayGainTags.from { freeform[it] },
        )
    }

    private fun parseFreeform(d: ByteArray): Pair<String, String>? {
        var p = 0
        var name: String? = null
        var value: String? = null
        while (p + 8 <= d.size) {
            val len = be32(d, p)
            if (len < 8 || p + len > d.size) break
            val t = String(d, p + 4, 4, Charsets.ISO_8859_1)
            when (t) {
                "name" -> name = String(d, p + 12, len - 12, Charsets.UTF_8)
                "data" -> value = String(d, p + 16, len - 16, Charsets.UTF_8)
            }
            p += len
        }
        return if (name != null && value != null) name.uppercase() to value else null
    }
}

object Riff {
    fun readWav(input: SeekableInput, includePicture: Boolean): TagData {
        var pos = 12L
        var info = TagData()
        var id3: TagData? = null
        var tech: AudioTechInfo? = null
        while (pos + 8 <= input.size) {
            val h = input.readFully(pos, 8)
            val id = String(h, 0, 4, Charsets.ISO_8859_1)
            val size = le32(h, 4).toLong() and 0xffffffffL
            val body = pos + 8
            when (id) {
                "fmt " -> {
                    val b = input.readFully(body, 16)
                    if (b.size >= 16) {
                        val tag = (b[0].toInt() and 0xff) or ((b[1].toInt() and 0xff) shl 8)
                        tech = AudioTechInfo(
                            if (tag == 3) "PCM (float)" else if (tag == 1 || tag == 0xFFFE) "PCM" else "WAV 0x${tag.toString(16)}",
                            le32(b, 4), (b[14].toInt() and 0xff) or ((b[15].toInt() and 0xff) shl 8), (b[2].toInt() and 0xff) or ((b[3].toInt() and 0xff) shl 8),
                        )
                    }
                }
                "LIST" -> if (size in 4..1_000_000) info = parseInfo(input.readFully(body, size.toInt()))
                "id3 ", "ID3 " -> id3 = Id3v2.read(input, body, includePicture).first
            }
            if (size == 0xffffffffL) break
            pos = body + size + (size and 1)
        }
        return (id3 ?: TagData()).orElse(info).copy(tech = tech, container = "WAV")
    }

    private fun parseInfo(b: ByteArray): TagData {
        if (b.size < 4 || String(b, 0, 4, Charsets.ISO_8859_1) != "INFO") return TagData()
        val f = HashMap<String, String>()
        var p = 4
        while (p + 8 <= b.size) {
            val id = String(b, p, 4, Charsets.ISO_8859_1)
            val len = le32(b, p + 4)
            if (len < 0 || p + 8 + len > b.size) break
            f[id] = String(b, p + 8, len, Charsets.UTF_8).trimEnd('\u0000').trim()
            p += 8 + len + (len and 1)
        }
        return TagData(
            title = f["INAM"], artist = f["IART"], album = f["IPRD"], genre = f["IGNR"], year = parseYear(f["ICRD"]),
            trackNumber = parseNumber(f["ITRK"] ?: f["IPRT"]), composer = f["IMUS"] ?: f["IWRI"],
        )
    }

    fun readAiff(input: SeekableInput, includePicture: Boolean): TagData {
        var pos = 12L
        var id3: TagData? = null
        var name: String? = null
        var author: String? = null
        var tech: AudioTechInfo? = null
        val aifc = String(input.readFully(8, 4), Charsets.ISO_8859_1) == "AIFC"
        while (pos + 8 <= input.size) {
            val h = input.readFully(pos, 8)
            val id = String(h, 0, 4, Charsets.ISO_8859_1)
            val size = be32(h, 4).toLong() and 0xffffffffL
            val body = pos + 8
            when (id) {
                "COMM" -> {
                    val b = input.readFully(body, 18)
                    if (b.size >= 18) {
                        val ch = ((b[0].toInt() and 0xff) shl 8) or (b[1].toInt() and 0xff)
                        val bits = ((b[6].toInt() and 0xff) shl 8) or (b[7].toInt() and 0xff)
                        val exp = (((b[8].toInt() and 0x7f) shl 8) or (b[9].toInt() and 0xff)) - 16383
                        val mant = be32(b, 10).toLong() and 0xffffffffL
                        val rate = (mant.toDouble() / (1L shl 31) * Math.pow(2.0, exp.toDouble())).toInt()
                        tech = AudioTechInfo(if (aifc) "AIFF-C" else "AIFF PCM", rate, bits, ch)
                    }
                }
                "ID3 ", "id3 " -> id3 = Id3v2.read(input, body, includePicture).first
                "NAME" -> name = String(input.readFully(body, size.toInt().coerceAtMost(1024)), Charsets.ISO_8859_1).trim()
                "AUTH" -> author = String(input.readFully(body, size.toInt().coerceAtMost(1024)), Charsets.ISO_8859_1).trim()
            }
            pos = body + size + (size and 1)
        }
        return (id3 ?: TagData()).orElse(TagData(title = name, artist = author)).copy(tech = tech, container = if (aifc) "AIFF-C" else "AIFF")
    }
}
