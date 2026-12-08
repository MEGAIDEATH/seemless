package com.seemless.loopengine

import java.io.IOException

/**
 * Apple Lossless (ALAC) decoder written for Seemless from Apple's published format (the reference
 * implementation Apple released under the Apache License 2.0). Bit-exact: the tests compare its
 * output with the PCM that was encoded.
 *
 * Supports 16, 20, 24 and 32-bit audio, 1-8 channels, any sample rate, compressed and escaped
 * (uncompressed) frames, partial frames and shifted low bytes.
 */
class AlacConfig(val frameLength: Int, val bitDepth: Int, val pb: Int, val mb: Int, val kb: Int, val channels: Int, val maxRun: Int, val sampleRate: Int) {
    companion object {
        fun parse(cookie: ByteArray): AlacConfig {
            if (cookie.size < 24) throw IOException("ALAC configuration is too short")
            fun u8(i: Int) = cookie[i].toInt() and 0xff
            return AlacConfig(
                frameLength = Mp4Reader.u32(cookie, 0).toInt(),
                bitDepth = u8(5), pb = u8(6), mb = u8(7), kb = u8(8), channels = u8(9),
                maxRun = Mp4Reader.u16(cookie, 10), sampleRate = Mp4Reader.u32(cookie, 20).toInt(),
            )
        }
    }
}

class AlacDecoder(val config: AlacConfig) {
    private val n = config.frameLength
    private val predictor = IntArray(n)
    private val mixU = IntArray(n)
    private val mixV = IntArray(n)
    private val shiftBuf = IntArray(n * 2)
    private val out = Array(config.channels) { IntArray(n) }
    private val coefsU = IntArray(32)
    private val coefsV = IntArray(32)

    /**
     * Decodes one ALAC frame (one MP4 sample) into [dst] as interleaved floats in WAV channel order.
     * Returns the number of frames decoded.
     */
    fun decode(packet: ByteArray, dst: FloatArray): Int {
        val bits = BitReader(packet)
        var ch = 0
        var frames = -1
        val total = config.channels
        while (true) {
            if (bits.remaining() < 3) break
            val tag = bits.read(3)
            when (tag) {
                ID_SCE, ID_LFE -> {
                    if (ch >= total) throw IOException("ALAC: too many channels in frame")
                    frames = decodeElement(bits, 1, ch, frames)
                    ch += 1
                }
                ID_CPE -> {
                    if (ch + 2 > total) throw IOException("ALAC: too many channels in frame")
                    frames = decodeElement(bits, 2, ch, frames)
                    ch += 2
                }
                ID_DSE -> {
                    bits.read(4)
                    val align = bits.read(1)
                    var count = bits.read(8)
                    if (count == 255) count += bits.read(8)
                    if (align != 0) bits.byteAlign()
                    bits.skip(count * 8)
                }
                ID_FIL -> {
                    var count = bits.read(4)
                    if (count == 15) count += bits.read(8) - 1
                    bits.skip(count * 8)
                }
                ID_END -> { bits.byteAlign(); break }
                else -> throw IOException("ALAC: unsupported element $tag")
            }
            if (ch >= total) {
                // all channels present; an ID_END follows, but tolerate its absence
                if (bits.remaining() >= 3 && bits.peek(3) == ID_END) { bits.read(3); bits.byteAlign() }
                break
            }
        }
        if (frames <= 0 || ch < total) return 0
        interleave(frames, dst)
        return frames
    }

    private fun decodeElement(bits: BitReader, chans: Int, firstCh: Int, framesSoFar: Int): Int {
        bits.read(4) // element instance tag
        if (bits.read(12) != 0) throw IOException("ALAC: bad element header")
        val header = bits.read(4)
        val partial = header shr 3
        val bytesShifted = (header shr 1) and 3
        val escape = header and 1
        if (bytesShifted == 3) throw IOException("ALAC: invalid shift")
        val numSamples = if (partial != 0) ((bits.read(16) shl 16) or bits.read(16)) else n
        if (numSamples <= 0 || numSamples > n) throw IOException("ALAC: bad frame length $numSamples")
        if (framesSoFar >= 0 && framesSoFar != numSamples) throw IOException("ALAC: channel length mismatch")
        val shift = bytesShifted * 8
        val chanBits = config.bitDepth - shift + (chans - 1)
        if (escape == 0) {
            val mixBits = bits.read(8)
            val mixRes = bits.read(8).toByte().toInt()
            val modeU: Int; val denU: Int; val pbU: Int; val numU: Int
            run {
                val h1 = bits.read(8); modeU = h1 shr 4; denU = h1 and 15
                val h2 = bits.read(8); pbU = h2 shr 5; numU = h2 and 31
                for (i in 0 until numU) coefsU[i] = bits.read(16).toShort().toInt()
            }
            var modeV = 0; var denV = 0; var pbV = 0; var numV = 0
            if (chans == 2) {
                val h1 = bits.read(8); modeV = h1 shr 4; denV = h1 and 15
                val h2 = bits.read(8); pbV = h2 shr 5; numV = h2 and 31
                for (i in 0 until numV) coefsV[i] = bits.read(16).toShort().toInt()
            }
            var shiftPos = -1L
            if (bytesShifted != 0) {
                shiftPos = bits.position
                bits.skip(shift * chans * numSamples)
            }
            decodeChannel(bits, numSamples, chanBits, pbU, modeU, denU, numU, coefsU, mixU)
            if (chans == 2) decodeChannel(bits, numSamples, chanBits, pbV, modeV, denV, numV, coefsV, mixV)
            if (bytesShifted != 0) {
                val end = bits.position
                bits.position = shiftPos
                for (i in 0 until numSamples * chans) shiftBuf[i] = bits.read(shift)
                bits.position = end
            }
            if (chans == 2) {
                val l = out[firstCh]; val r = out[firstCh + 1]
                if (mixRes != 0) {
                    for (j in 0 until numSamples) {
                        val u = mixU[j]; val v = mixV[j]
                        val left = u + v - ((mixRes * v) shr mixBits)
                        l[j] = left; r[j] = left - v
                    }
                } else {
                    System.arraycopy(mixU, 0, l, 0, numSamples)
                    System.arraycopy(mixV, 0, r, 0, numSamples)
                }
                if (bytesShifted != 0) for (j in 0 until numSamples) {
                    l[j] = (l[j] shl shift) or shiftBuf[j * 2]
                    r[j] = (r[j] shl shift) or shiftBuf[j * 2 + 1]
                }
            } else {
                val o = out[firstCh]
                if (bytesShifted != 0) for (j in 0 until numSamples) o[j] = (mixU[j] shl shift) or shiftBuf[j]
                else System.arraycopy(mixU, 0, o, 0, numSamples)
            }
        } else {
            // escaped frame: samples stored verbatim at full bit depth
            val bd = config.bitDepth
            for (j in 0 until numSamples) for (c in 0 until chans) {
                val v = bits.readLong(bd)
                out[firstCh + c][j] = ((v shl (64 - bd)) shr (64 - bd)).toInt()
            }
        }
        return numSamples
    }

    private fun decodeChannel(bits: BitReader, num: Int, chanBits: Int, pbFactor: Int, mode: Int, denShift: Int, numCoefs: Int, coefs: IntArray, dst: IntArray) {
        dynDecomp(bits, num, chanBits, (config.pb * pbFactor) / 4)
        if (mode == 0) {
            unpcBlock(predictor, dst, num, coefs, numCoefs, chanBits, denShift)
        } else {
            unpcBlock(predictor, predictor, num, null, 31, chanBits, 0)
            unpcBlock(predictor, dst, num, coefs, numCoefs, chanBits, denShift)
        }
    }

    /** Adaptive Golomb-Rice residual decoding into [predictor]. */
    private fun dynDecomp(bits: BitReader, num: Int, maxBits: Int, pb: Int) {
        var mb = config.mb
        val kb = config.kb
        val wb = (1 shl kb) - 1
        var zmode = 0
        var c = 0
        while (c < num) {
            val m0 = mb ushr QBSHIFT
            var k = lg3a(m0)
            if (k > kb) k = kb
            val m = (1 shl k) - 1
            val nVal = dynGet32(bits, m, k, maxBits)
            val nd = nVal + zmode
            val mult = (-(nd and 1)) or 1
            predictor[c++] = ((nd + 1) ushr 1) * mult
            mb = pb * (nVal + zmode) + mb - ((pb * mb) shr QBSHIFT)
            if (nVal > N_MAX_MEAN_CLAMP) mb = N_MEAN_CLAMP_VAL
            zmode = 0
            if ((mb shl MMULSHIFT) < QB && c < num) {
                zmode = 1
                val kz = lead(mb) - BITOFF + ((mb + MOFF) shr MDENSHIFT)
                val mz = ((1 shl kz) - 1) and wb
                val run = dynGet16(bits, mz, kz)
                if (c + run > num) throw IOException("ALAC: zero run past the frame")
                for (j in 0 until run) predictor[c++] = 0
                if (run >= 65535) zmode = 0
                mb = 0
            }
        }
    }

    private fun dynGet32(bits: BitReader, m: Int, k: Int, maxBits: Int): Int {
        val pre = bits.countOnes(MAX_PREFIX_32)
        if (pre >= MAX_PREFIX_32) {
            bits.skip(MAX_PREFIX_32)
            return bits.readLong(maxBits).toInt()
        }
        bits.skip(pre + 1)
        if (k == 1) return pre
        val v = bits.peek(k)
        bits.skip(k - 1)
        var result = pre * m
        if (v >= 2) { result += v - 1; bits.skip(1) }
        return result
    }

    private fun dynGet16(bits: BitReader, m: Int, k: Int): Int {
        val pre = bits.countOnes(MAX_PREFIX_16)
        if (pre >= MAX_PREFIX_16) {
            bits.skip(MAX_PREFIX_16)
            return bits.read(MAX_DATATYPE_BITS_16)
        }
        bits.skip(pre + 1)
        val v = if (k == 0) 0 else bits.peek(k)
        bits.skip(k)
        var result = pre * m + v - 1
        if (v < 2) { result -= v - 1; bits.skip(-1) }
        return result
    }

    /** Inverse adaptive linear prediction (in place allowed: [pc] may equal [o]). */
    private fun unpcBlock(pc: IntArray, o: IntArray, num: Int, coefs: IntArray?, numActive: Int, chanBits: Int, denShift: Int) {
        val chanShift = 32 - chanBits
        o[0] = pc[0]
        if (numActive == 0) {
            if (pc !== o && num > 1) System.arraycopy(pc, 1, o, 1, num - 1)
            return
        }
        if (numActive == 31) {
            var prev = o[0]
            for (j in 1 until num) {
                val del = pc[j] + prev
                prev = (del shl chanShift) shr chanShift
                o[j] = prev
            }
            return
        }
        val c = coefs!!
        val denHalf = 1 shl (denShift - 1).coerceAtLeast(0)
        val lim0 = minOf(numActive, num - 1)
        for (j in 1..lim0) {
            val del = pc[j] + o[j - 1]
            o[j] = (del shl chanShift) shr chanShift
        }
        val lim = numActive + 1
        var j = lim
        while (j < num) {
            val top = o[j - lim]
            val p = j - 1
            var sum1 = 0
            for (k in 0 until numActive) sum1 += c[k] * (o[p - k] - top)
            var del = pc[j]
            var del0 = del
            val sg = sign(del)
            del += top + ((sum1 + if (denShift == 0) 0 else denHalf) shr denShift)
            o[j] = (del shl chanShift) shr chanShift
            if (sg > 0) {
                var k = numActive - 1
                while (k >= 0) {
                    val dd = top - o[p - k]
                    val sgn = sign(dd)
                    c[k] -= sgn
                    del0 -= (numActive - k) * ((sgn * dd) shr denShift)
                    if (del0 <= 0) break
                    k--
                }
            } else if (sg < 0) {
                var k = numActive - 1
                while (k >= 0) {
                    val dd = top - o[p - k]
                    val sgn = sign(dd)
                    c[k] += sgn
                    del0 -= (numActive - k) * ((-sgn * dd) shr denShift)
                    if (del0 >= 0) break
                    k--
                }
            }
            j++
        }
    }

    private fun interleave(frames: Int, dst: FloatArray) {
        val chans = config.channels
        val map = CHANNEL_MAP[chans] ?: IntArray(chans) { it }
        val scale = 1f / (1L shl (config.bitDepth - 1)).toFloat()
        for (f in 0 until frames) {
            val base = f * chans
            for (c in 0 until chans) dst[base + map[c]] = out[c][f] * scale
        }
    }

    private class BitReader(private val b: ByteArray) {
        var position = 0L
        private val limit = b.size * 8L
        fun remaining() = limit - position
        private fun byteAt(i: Int): Int = if (i < b.size) b[i].toInt() and 0xff else 0
        /** Reads up to 24 bits without advancing. */
        fun peek(n: Int): Int {
            if (n == 0) return 0
            val byte = (position ushr 3).toInt()
            val word = (byteAt(byte).toLong() shl 24) or (byteAt(byte + 1).toLong() shl 16) or (byteAt(byte + 2).toLong() shl 8) or byteAt(byte + 3).toLong()
            val shifted = (word shl (position and 7).toInt()) and 0xffffffffL
            return (shifted ushr (32 - n)).toInt()
        }
        fun read(n: Int): Int {
            if (n == 0) return 0
            if (n > 24) return readLong(n).toInt()
            val v = peek(n); position += n; return v
        }
        fun readLong(n: Int): Long {
            var v = 0L; var left = n
            while (left > 0) { val t = minOf(16, left); v = (v shl t) or read(t).toLong(); left -= t }
            return v
        }
        fun skip(n: Int) { position += n }
        fun byteAlign() { position = (position + 7) and 7L.inv() }
        /** Counts leading 1 bits, up to [max]. */
        fun countOnes(max: Int): Int {
            var c = 0
            val w = peek(max)
            while (c < max && (w ushr (max - 1 - c)) and 1 == 1) c++
            return c
        }
    }

    companion object {
        private const val ID_SCE = 0
        private const val ID_CPE = 1
        private const val ID_LFE = 3
        private const val ID_DSE = 4
        private const val ID_FIL = 6
        private const val ID_END = 7
        private const val QBSHIFT = 9
        private const val QB = 1 shl QBSHIFT
        private const val MMULSHIFT = 2
        private const val MDENSHIFT = QBSHIFT - MMULSHIFT - 1
        private const val MOFF = 1 shl (MDENSHIFT - 2)
        private const val BITOFF = 24
        private const val MAX_PREFIX_16 = 9
        private const val MAX_PREFIX_32 = 9
        private const val MAX_DATATYPE_BITS_16 = 16
        private const val N_MAX_MEAN_CLAMP = 0xffff
        private const val N_MEAN_CLAMP_VAL = 0xffff

        private fun lead(m: Int): Int = Integer.numberOfLeadingZeros(m)
        private fun lg3a(x: Int): Int = 31 - lead(x + 3)
        private fun sign(x: Int): Int = if (x > 0) 1 else if (x < 0) -1 else 0

        /** ALAC element order → WAV (WAVEFORMATEXTENSIBLE) channel order. */
        private val CHANNEL_MAP: Map<Int, IntArray> = mapOf(
            3 to intArrayOf(2, 0, 1),                // C L R
            4 to intArrayOf(2, 0, 1, 3),             // C L R Cs
            5 to intArrayOf(2, 0, 1, 3, 4),          // C L R Ls Rs
            6 to intArrayOf(2, 0, 1, 4, 5, 3),       // C L R Ls Rs LFE
            7 to intArrayOf(2, 0, 1, 5, 6, 4, 3),    // C L R Ls Rs Cs LFE
            8 to intArrayOf(2, 6, 7, 0, 1, 4, 5, 3), // C Lc Rc L R Ls Rs LFE
        )
    }
}

/** ALAC in an MP4/M4A container as a seekable [PcmSource]. */
class AlacPcmSource(private val input: SeekableInput, private val track: Mp4AudioTrack) : PcmSource {
    private val cfg = AlacConfig.parse(track.config ?: throw IOException("ALAC file without decoder configuration"))
    private val decoder = AlacDecoder(cfg)
    override val sampleRate: Int = cfg.sampleRate.takeIf { it > 0 } ?: track.sampleRate
    override val channels: Int = cfg.channels
    /** First frame of every MP4 sample (exclusive prefix sums of the frame counts). */
    private val sampleStart = LongArray(track.sampleCount + 1)
    override val totalFrames: Long
    override var position: Long = 0
        private set
    override val decodedFormat: String get() = "Apple Lossless ${cfg.bitDepth}-bit, decoded by Seemless"

    private var packet = ByteArray(0)
    private var frameBuf = FloatArray(cfg.frameLength * cfg.channels)
    private var bufFrames = 0
    private var bufOffset = 0
    private var nextSample = 0

    init {
        // sample durations are in the media timescale; ALAC uses timescale = sample rate
        val ratio = if (track.timescale > 0 && track.timescale != sampleRate.toLong()) sampleRate.toDouble() / track.timescale else 1.0
        var acc = 0L
        for (i in 0 until track.sampleCount) {
            sampleStart[i] = acc
            val d = track.sampleDurations[i].takeIf { it > 0 } ?: cfg.frameLength
            acc += if (ratio == 1.0) d.toLong() else Math.round(d * ratio)
        }
        sampleStart[track.sampleCount] = acc
        totalFrames = acc
    }

    override fun seekTo(frame: Long) {
        val f = frame.coerceIn(0, totalFrames)
        var lo = 0; var hi = track.sampleCount - 1
        while (lo < hi) { val mid = (lo + hi + 1) / 2; if (sampleStart[mid] <= f) lo = mid else hi = mid - 1 }
        nextSample = lo
        bufFrames = 0; bufOffset = 0
        position = sampleStart.getOrElse(lo) { totalFrames }
        if (position < f && decodeNext()) {
            val skip = (f - position).toInt().coerceAtMost(bufFrames)
            bufOffset = skip
            position += skip
        }
    }

    private fun decodeNext(): Boolean {
        if (nextSample >= track.sampleCount) return false
        val size = track.sampleSizes[nextSample]
        if (packet.size < size) packet = ByteArray(size)
        var got = 0
        while (got < size) {
            val r = input.read(track.sampleOffsets[nextSample] + got, packet, got, size - got)
            if (r <= 0) break
            got += r
        }
        val p = if (got == packet.size) packet else packet.copyOf(got)
        bufFrames = decoder.decode(p, frameBuf)
        bufOffset = 0
        nextSample++
        return bufFrames > 0
    }

    override fun read(dst: FloatArray, maxFrames: Int): Int {
        var written = 0
        while (written < maxFrames) {
            if (bufOffset >= bufFrames && !decodeNext()) break
            val n = minOf(maxFrames - written, bufFrames - bufOffset)
            System.arraycopy(frameBuf, bufOffset * channels, dst, written * channels, n * channels)
            bufOffset += n; written += n; position += n
        }
        return written
    }

    override fun close() = input.close()

    companion object {
        /** Opens [input] if it is an MP4/M4A file holding ALAC; returns null for other codecs. */
        fun openIfAlac(input: SeekableInput): AlacPcmSource? {
            val head = input.readFully(0, 12)
            if (!Mp4Reader.looksLikeMp4(head)) return null
            val track = runCatching { Mp4Reader.readAudioTrack(input) }.getOrNull() ?: return null
            return if (track.codec == "alac") AlacPcmSource(input, track) else null
        }
    }
}
