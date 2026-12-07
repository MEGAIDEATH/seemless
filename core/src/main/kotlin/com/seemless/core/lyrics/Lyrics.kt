package com.seemless.core.lyrics

import java.nio.charset.Charset

enum class LyricsSourceType(val label: String) {
    EXTERNAL_LRC("Synced lyrics file (.lrc)"),
    EMBEDDED_SYNCED("Embedded synced lyrics"),
    EMBEDDED_PLAIN("Embedded lyrics"),
    EXTERNAL_TXT("Lyrics text file (.txt)"),
}

data class LyricLine(
    /** Start time in ms, or null for unsynchronised text. */
    val timeMs: Long?,
    val text: String,
)

data class LyricsDocument(
    val lines: List<LyricLine>,
    val synced: Boolean,
    val source: LyricsSourceType,
    val metadata: Map<String, String> = emptyMap(),
) {
    val isRtl: Boolean by lazy { Bidi.isPredominantlyRtl(lines.joinToString("\n") { it.text }) }

    /** Index of the line active at [positionMs] (binary search), or -1 before the first line. */
    fun indexAt(positionMs: Long): Int {
        if (!synced || lines.isEmpty()) return -1
        var lo = 0
        var hi = lines.size - 1
        var ans = -1
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            if ((lines[mid].timeMs ?: 0) <= positionMs) { ans = mid; lo = mid + 1 } else hi = mid - 1
        }
        return ans
    }
}

/**
 * LRC parser. Supports multiple time tags per line ("[00:12.00][01:30.50]Chorus"),
 * [mm:ss], [mm:ss.xx], [mm:ss.xxx], [mm:ss:xx], [hh:mm:ss.xx], the [offset:±ms] tag,
 * metadata tags ([ar:], [ti:], ...), A2/enhanced word tags (<mm:ss.xx>) which are stripped,
 * a UTF-8 BOM and CRLF line endings. Lines without tags inside an LRC file are ignored when the
 * file has timed lines; a file without any time tags is treated as plain text.
 */
object LrcParser {
    private val timeTag = Regex("""\[(\d{1,3}):(\d{1,2})(?::(\d{1,2}))?(?:[.:](\d{1,3}))?]""")
    private val metaTag = Regex("""^\[([a-zA-Z#]+):(.*)]\s*$""")
    private val wordTag = Regex("""<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>""")

    fun looksLikeLrc(text: String): Boolean = timeTag.containsMatchIn(text)

    fun parse(text: String, source: LyricsSourceType = LyricsSourceType.EXTERNAL_LRC): LyricsDocument {
        val clean = text.removePrefix("\uFEFF")
        val meta = LinkedHashMap<String, String>()
        val timed = ArrayList<LyricLine>()
        var offset = 0L
        for (raw in clean.lines()) {
            val line = raw.trimEnd('\r')
            val trimmed = line.trim()
            if (trimmed.isEmpty()) continue
            val tags = ArrayList<Long>()
            var rest = trimmed
            while (true) {
                val m = timeTag.find(rest) ?: break
                if (m.range.first != 0) break
                tags += toMillis(m)
                rest = rest.substring(m.range.last + 1)
            }
            if (tags.isEmpty()) {
                metaTag.matchEntire(trimmed)?.let { mm ->
                    val key = mm.groupValues[1].lowercase()
                    val value = mm.groupValues[2].trim()
                    meta[key] = value
                    if (key == "offset") offset = value.toLongOrNull() ?: 0L
                }
                continue
            }
            val content = wordTag.replace(rest, "").trim()
            for (t in tags) timed += LyricLine(t, content)
        }
        if (timed.isEmpty()) return parsePlain(clean, if (source == LyricsSourceType.EXTERNAL_LRC) LyricsSourceType.EXTERNAL_TXT else source)
        // LRC "offset" shifts lyrics earlier for positive values
        val adjusted = timed.map { it.copy(timeMs = maxOf(0L, it.timeMs!! - offset)) }.sortedBy { it.timeMs }
        return LyricsDocument(adjusted, synced = true, source = source, metadata = meta)
    }

    private fun toMillis(m: MatchResult): Long {
        val g = m.groupValues
        val a = g[1].toLong()
        val b = g[2].toLong()
        val hasHours = g[3].isNotEmpty()
        val (h, min, s) = if (hasHours) Triple(a, b, g[3].toLong()) else Triple(0L, a, b)
        val frac = g[4]
        val ms = when (frac.length) {
            0 -> 0L
            1 -> frac.toLong() * 100
            2 -> frac.toLong() * 10
            else -> frac.take(3).toLong()
        }
        return ((h * 60 + min) * 60 + s) * 1000 + ms
    }

    fun parsePlain(text: String, source: LyricsSourceType): LyricsDocument {
        val lines = text.removePrefix("\uFEFF").lines().map { it.trimEnd('\r') }
        // collapse runs of blank lines but keep stanza breaks
        val out = ArrayList<LyricLine>()
        var blank = 0
        for (l in lines) {
            if (l.isBlank()) { blank++; continue }
            if (blank > 0 && out.isNotEmpty()) out += LyricLine(null, "")
            blank = 0
            out += LyricLine(null, l.trim())
        }
        return LyricsDocument(out, synced = false, source = source)
    }
}

/** Decodes ID3v2 SYLT (synchronised lyrics) frame bodies with millisecond timestamps. */
object SyltDecoder {
    fun decode(body: ByteArray): LyricsDocument? {
        if (body.size < 7) return null
        val encoding = body[0].toInt()
        val format = body[4].toInt() // 1 = MPEG frames, 2 = milliseconds
        if (format != 2) return null
        val contentType = body[5].toInt()
        if (contentType != 1 && contentType != 0) return null
        var p = 6
        p = skipString(body, p, encoding) // content descriptor
        val lines = ArrayList<LyricLine>()
        while (p < body.size) {
            val end = findTerminator(body, p, encoding)
            if (end < 0) break
            val text = String(body, p, end - p, charsetOf(encoding, body, p))
            p = end + terminatorLen(encoding)
            if (p + 4 > body.size) break
            val t = ((body[p].toLong() and 0xff) shl 24) or ((body[p + 1].toLong() and 0xff) shl 16) or
                ((body[p + 2].toLong() and 0xff) shl 8) or (body[p + 3].toLong() and 0xff)
            p += 4
            lines += LyricLine(t, text.removePrefix("\uFEFF").trim('\n', '\r'))
        }
        if (lines.isEmpty()) return null
        return LyricsDocument(lines.sortedBy { it.timeMs }, synced = true, source = LyricsSourceType.EMBEDDED_SYNCED)
    }

    internal fun terminatorLen(enc: Int) = if (enc == 1 || enc == 2) 2 else 1

    internal fun findTerminator(b: ByteArray, from: Int, enc: Int): Int {
        if (terminatorLen(enc) == 1) {
            for (i in from until b.size) if (b[i].toInt() == 0) return i
        } else {
            var i = from
            while (i + 1 < b.size) { if (b[i].toInt() == 0 && b[i + 1].toInt() == 0) return i; i += 2 }
        }
        return -1
    }

    internal fun skipString(b: ByteArray, from: Int, enc: Int): Int {
        val end = findTerminator(b, from, enc)
        return if (end < 0) b.size else end + terminatorLen(enc)
    }

    internal fun charsetOf(enc: Int, b: ByteArray, at: Int): Charset = when (enc) {
        0 -> Charsets.ISO_8859_1
        1 -> if (at + 1 < b.size && b[at] == 0xFE.toByte() && b[at + 1] == 0xFF.toByte()) Charsets.UTF_16BE
        else if (at + 1 < b.size && b[at] == 0xFF.toByte() && b[at + 1] == 0xFE.toByte()) Charsets.UTF_16LE
        else Charsets.UTF_16
        2 -> Charsets.UTF_16BE
        else -> Charsets.UTF_8
    }
}

object Bidi {
    /** True when strongly right-to-left characters (Arabic, Hebrew, Syriac, Thaana, N'Ko) dominate. */
    fun isPredominantlyRtl(text: String): Boolean {
        var rtl = 0
        var ltr = 0
        for (ch in text) {
            when (Character.getDirectionality(ch)) {
                Character.DIRECTIONALITY_RIGHT_TO_LEFT, Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC -> rtl++
                Character.DIRECTIONALITY_LEFT_TO_RIGHT -> ltr++
            }
        }
        return rtl > ltr
    }
}

/** Picks a lyrics source given what is available and an optional user preference. */
object LyricsPriority {
    val default = listOf(
        LyricsSourceType.EXTERNAL_LRC,
        LyricsSourceType.EMBEDDED_SYNCED,
        LyricsSourceType.EMBEDDED_PLAIN,
        LyricsSourceType.EXTERNAL_TXT,
    )

    fun choose(available: Collection<LyricsSourceType>, preferred: LyricsSourceType?): LyricsSourceType? {
        if (preferred != null && preferred in available) return preferred
        return default.firstOrNull { it in available }
    }
}
