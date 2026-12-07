package com.seemless.loopengine

/**
 * Page index and packet reader for an Ogg stream (used for Vorbis).
 *
 * Android's Ogg extractor estimates packet timestamps after a seek from block sizes it has not
 * seen yet, so the label of the first decoded audio depends on where the seek landed (off by
 * 896 or 1024 samples in tests). Ogg pages carry exact granule positions — the sample position at
 * the end of the last packet that completes on the page — which lets Seemless number decoded
 * audio exactly: feed packets from a page boundary, count decoded samples, and anchor the count
 * on the first page end.
 */
class OggPageIndex private constructor(
    private val bodyOffsets: LongArray,
    private val flags: ByteArray,
    private val granules: LongArray,
    private val segments: Array<ByteArray>,
    /** Page on which the third (last) header packet completes. */
    val headerEndPage: Int,
    /** Number of packets on [headerEndPage] that belong to the headers. */
    val headerPacketsOnEndPage: Int,
) {
    val pageCount: Int get() = granules.size
    fun granule(page: Int): Long = granules[page]
    fun isContinued(page: Int): Boolean = flags[page].toInt() and 1 != 0
    fun isLast(page: Int): Boolean = flags[page].toInt() and 4 != 0

    /** Sample count of the stream (granule of the last page that has one). */
    val totalSamples: Long get() {
        for (p in pageCount - 1 downTo 0) if (granules[p] >= 0) return granules[p]
        return -1
    }

    /**
     * First page to decode from for a seek to [target]: the latest audio page whose preceding page
     * ends at least [margin] samples before the target, or -1 when decoding must start at the
     * beginning of the stream.
     */
    fun seekPage(target: Long, margin: Long): Int {
        var best = -1
        for (p in headerEndPage + 1 until pageCount) {
            val prev = granules[p - 1]
            if (prev < 0) continue
            if (prev <= target - margin) best = p else break
        }
        return best
    }

    /** Packets starting at [page]; at page 0 the header packets are skipped. */
    fun reader(input: SeekableInput, page: Int): OggPacketReader = OggPacketReader(this, input, page)

    internal fun body(page: Int) = bodyOffsets[page]
    internal fun segs(page: Int) = segments[page]

    companion object {
        /** Scans page headers (no payload is read). Returns null if this is not an Ogg stream. */
        fun build(input: SeekableInput): OggPageIndex? {
            val offs = ArrayList<Long>()
            val fl = ArrayList<Byte>()
            val gr = ArrayList<Long>()
            val sg = ArrayList<ByteArray>()
            var pos = 0L
            var serial = -1
            var packetsDone = 0
            var headerEnd = -1
            var headerOnEnd = 0
            while (pos + 27 <= input.size) {
                val h = input.readFully(pos, 27)
                if (h[0] != 'O'.code.toByte() || h[1] != 'g'.code.toByte() || h[2] != 'g'.code.toByte() || h[3] != 'S'.code.toByte()) {
                    if (offs.isEmpty()) return null
                    break // trailing garbage
                }
                val n = h[26].toInt() and 0xFF
                val table = input.readFully(pos + 27, n)
                if (table.size < n) break
                var body = 0L
                for (b in table) body += b.toInt() and 0xFF
                val s = le32(h, 14)
                if (serial == -1) serial = s
                if (s == serial) {
                    offs += pos + 27 + n
                    fl += h[5]
                    gr += le64(h, 6)
                    sg += table
                    if (headerEnd < 0) {
                        // count packets completing on this page to find where the 3 headers end
                        var onPage = 0
                        for (b in table) if (b.toInt() and 0xFF < 255) {
                            onPage++
                            packetsDone++
                            if (packetsDone == 3) { headerEnd = offs.size - 1; headerOnEnd = onPage; break }
                        }
                    }
                }
                pos += 27 + n + body
            }
            if (offs.isEmpty() || headerEnd < 0) return null
            return OggPageIndex(offs.toLongArray(), fl.toByteArray(), gr.toLongArray(), sg.toTypedArray(), headerEnd, headerOnEnd)
        }

        private fun le32(b: ByteArray, o: Int): Int =
            (b[o].toInt() and 0xFF) or ((b[o + 1].toInt() and 0xFF) shl 8) or ((b[o + 2].toInt() and 0xFF) shl 16) or ((b[o + 3].toInt() and 0xFF) shl 24)

        private fun le64(b: ByteArray, o: Int): Long =
            (le32(b, o).toLong() and 0xFFFFFFFFL) or (le32(b, o + 4).toLong() shl 32)
    }
}

/** One complete packet. [granule] is set (≥ 0) when it is the last packet completing on a page. */
class OggPacket(val data: ByteArray, val granule: Long, val pageIsLast: Boolean)

/** Sequential packet reader from a page boundary; a packet continued from an earlier page is skipped. */
class OggPacketReader internal constructor(private val index: OggPageIndex, private val input: SeekableInput, startPage: Int) {
    private var page = startPage
    private var seg = 0
    private var bodyPos = 0L
    private var pageBody: ByteArray? = null
    private val partial = java.io.ByteArrayOutputStream()
    private var skipping = startPage > 0 && index.isContinued(startPage)
    private var headersToSkip = if (startPage == 0) 3 else 0
    private var lastEndSeg = -1

    fun next(): OggPacket? {
        while (page < index.pageCount) {
            val segs = index.segs(page)
            if (pageBody == null) {
                var len = 0
                for (b in segs) len += b.toInt() and 0xFF
                pageBody = input.readFully(index.body(page), len)
                bodyPos = 0
                seg = 0
                lastEndSeg = -1
                for (i in segs.indices) if (segs[i].toInt() and 0xFF < 255) lastEndSeg = i
            }
            val body = pageBody!!
            while (seg < segs.size) {
                val l = segs[seg].toInt() and 0xFF
                if (!skipping) partial.write(body, bodyPos.toInt(), minOf(l, body.size - bodyPos.toInt()).coerceAtLeast(0))
                bodyPos += l
                val ends = l < 255
                val thisSeg = seg
                seg++
                if (ends) {
                    if (skipping) { skipping = false; partial.reset(); continue }
                    val data = partial.toByteArray()
                    partial.reset()
                    if (headersToSkip > 0) { headersToSkip--; continue }
                    val g = if (thisSeg == lastEndSeg) index.granule(page) else -1L
                    return OggPacket(data, g, index.isLast(page))
                }
            }
            page++
            pageBody = null
        }
        return null
    }
}
