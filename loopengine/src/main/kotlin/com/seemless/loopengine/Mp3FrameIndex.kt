package com.seemless.loopengine

/**
 * Exact frame index of an MPEG-1/2/2.5 Layer III stream.
 *
 * Android's MP3 extractor seeks using a coarse table of contents (or a bitrate estimate), so the
 * timestamp it reports after a seek can be off by thousands of samples — fatal for a loop seam.
 * Scanning the frame headers once (4 bytes per frame, no decoding) gives the byte offset of every
 * frame, so Seemless can feed the decoder from any frame with an exact timestamp.
 */
class Mp3FrameIndex private constructor(
    val sampleRate: Int,
    val channels: Int,
    val samplesPerFrame: Int,
    private val offsets: LongArray,
    private val sizes: IntArray,
) {
    val frameCount: Int get() = offsets.size
    val totalSamples: Long get() = frameCount.toLong() * samplesPerFrame

    fun offset(frame: Int): Long = offsets[frame]
    fun size(frame: Int): Int = sizes[frame]

    companion object {
        private val BITRATES_V1_L3 = intArrayOf(0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, -1)
        private val BITRATES_V2_L3 = intArrayOf(0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, -1)
        private val RATES = arrayOf(intArrayOf(11025, 12000, 8000), intArrayOf(0, 0, 0), intArrayOf(22050, 24000, 16000), intArrayOf(44100, 48000, 32000))

        /** Header fields, or null if [h] is not a valid Layer III frame header. */
        internal data class Header(val version: Int, val sampleRate: Int, val channels: Int, val length: Int, val samples: Int)

        internal fun parseHeader(h: Int): Header? {
            if (h ushr 21 != 0x7FF) return null
            val version = (h ushr 19) and 3 // 0 = 2.5, 2 = 2, 3 = 1
            val layer = (h ushr 17) and 3   // 1 = Layer III
            if (version == 1 || layer != 1) return null
            val brIdx = (h ushr 12) and 0xF
            val srIdx = (h ushr 10) and 3
            if (brIdx == 0 || brIdx == 15 || srIdx == 3) return null
            val padding = (h ushr 9) and 1
            val mode = (h ushr 6) and 3
            val sr = RATES[version][srIdx]
            val bitrate = (if (version == 3) BITRATES_V1_L3 else BITRATES_V2_L3)[brIdx] * 1000
            val samples = if (version == 3) 1152 else 576
            val length = (if (version == 3) 144 else 72) * bitrate / sr + padding
            return Header(version, sr, if (mode == 3) 1 else 2, length, samples)
        }

        /** Builds the index, or returns null if the data is not a consistent MP3 stream. */
        fun build(input: SeekableInput): Mp3FrameIndex? {
            val size = input.size
            var pos = 0L
            // skip any leading ID3v2 tags
            while (true) {
                val id = input.readFully(pos, 10)
                if (id.size < 10 || id[0] != 'I'.code.toByte() || id[1] != 'D'.code.toByte() || id[2] != '3'.code.toByte()) break
                val len = ((id[6].toInt() and 0x7f) shl 21) or ((id[7].toInt() and 0x7f) shl 14) or ((id[8].toInt() and 0x7f) shl 7) or (id[9].toInt() and 0x7f)
                pos += 10 + len + if (id[5].toInt() and 0x10 != 0) 10 else 0
            }
            val offsets = ArrayList<Long>()
            val sizes = ArrayList<Int>()
            var first: Header? = null
            val buf = ByteArray(1 shl 16)
            var bufStart = -1L
            var bufLen = 0
            fun byteAt(p: Long): Int {
                if (p < bufStart || p >= bufStart + bufLen) {
                    bufStart = p
                    bufLen = maxOf(0, input.read(p, buf, 0, buf.size))
                    if (bufLen <= 0) return -1
                }
                return buf[(p - bufStart).toInt()].toInt() and 0xff
            }
            fun headerAt(p: Long): Int? {
                val b0 = byteAt(p); val b1 = byteAt(p + 1); val b2 = byteAt(p + 2); val b3 = byteAt(p + 3)
                if (b0 < 0 || b1 < 0 || b2 < 0 || b3 < 0) return null
                return (b0 shl 24) or (b1 shl 16) or (b2 shl 8) or b3
            }
            var resyncBudget = 64 * 1024
            while (pos + 4 <= size) {
                val raw = headerAt(pos) ?: break
                val h = parseHeader(raw)
                val consistent = h != null && (first == null || (h.sampleRate == first.sampleRate && h.version == first.version))
                if (!consistent) {
                    // trailing tags (ID3v1/APE) or garbage: resync a limited number of bytes
                    if (--resyncBudget <= 0) break
                    pos++
                    continue
                }
                if (first == null) {
                    // require a second valid header right after the first to avoid false syncs
                    val next = headerAt(pos + h!!.length)?.let { parseHeader(it) }
                    if (next == null || next.sampleRate != h.sampleRate) { pos++; continue }
                    first = h
                }
                offsets += pos
                sizes += h!!.length
                pos += h.length
                resyncBudget = 64 * 1024
            }
            val f = first ?: return null
            if (offsets.size < 2) return null
            return Mp3FrameIndex(f.sampleRate, f.channels, f.samples, offsets.toLongArray(), sizes.toIntArray())
        }
    }
}
