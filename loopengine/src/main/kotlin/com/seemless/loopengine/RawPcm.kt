package com.seemless.loopengine

import java.io.Closeable
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel

/** Random-access byte input (file, file descriptor, byte array). */
interface SeekableInput : Closeable {
    val size: Long

    /** Reads up to [len] bytes at absolute [position]; returns bytes read or -1 at EOF. */
    fun read(position: Long, dst: ByteArray, off: Int, len: Int): Int

    fun readFully(position: Long, len: Int): ByteArray {
        val out = ByteArray(len)
        var got = 0
        while (got < len) {
            val n = read(position + got, out, got, len - got)
            if (n <= 0) break
            got += n
        }
        return if (got == len) out else out.copyOf(got)
    }
}

class ByteArrayInput(private val bytes: ByteArray) : SeekableInput {
    override val size: Long get() = bytes.size.toLong()
    override fun read(position: Long, dst: ByteArray, off: Int, len: Int): Int {
        if (position >= bytes.size) return -1
        val n = minOf(len.toLong(), bytes.size - position).toInt()
        System.arraycopy(bytes, position.toInt(), dst, off, n)
        return n
    }
    override fun close() {}
}

class FileChannelInput(private val channel: FileChannel, private val owner: Closeable? = null) : SeekableInput {
    override val size: Long = channel.size()
    override fun read(position: Long, dst: ByteArray, off: Int, len: Int): Int =
        channel.read(ByteBuffer.wrap(dst, off, len), position)

    override fun close() {
        channel.close()
        owner?.close()
    }

    companion object {
        fun open(file: File): FileChannelInput {
            val raf = RandomAccessFile(file, "r")
            return FileChannelInput(raf.channel, raf)
        }
    }
}

enum class PcmSampleFormat { INT8_UNSIGNED, INT8_SIGNED, INT16, INT24, INT32, FLOAT32, FLOAT64 }

/** Describes uncompressed PCM inside a WAV or AIFF container. */
data class RawPcmFormat(
    val container: String,
    val sampleRate: Int,
    val channels: Int,
    val bitsPerSample: Int,
    val sampleFormat: PcmSampleFormat,
    val bigEndian: Boolean,
    val dataOffset: Long,
    val dataLength: Long,
) {
    val bytesPerFrame: Int get() = channels * ((bitsPerSample + 7) / 8)
    val totalFrames: Long get() = dataLength / bytesPerFrame
}

class UnsupportedAudioException(message: String) : Exception(message)

object RawPcmParser {

    /** Returns the PCM layout for a WAV/RF64/AIFF/AIFC file, or throws [UnsupportedAudioException]. */
    fun parse(input: SeekableInput): RawPcmFormat {
        val head = input.readFully(0, 12)
        if (head.size < 12) throw UnsupportedAudioException("File too short")
        val id = String(head, 0, 4, Charsets.US_ASCII)
        val form = String(head, 8, 4, Charsets.US_ASCII)
        return when {
            (id == "RIFF" || id == "RF64") && form == "WAVE" -> parseWav(input, id == "RF64")
            id == "FORM" && (form == "AIFF" || form == "AIFC") -> parseAiff(input, form == "AIFC")
            else -> throw UnsupportedAudioException("Not a WAV or AIFF file")
        }
    }

    private fun le(b: ByteArray) = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
    private fun be(b: ByteArray) = ByteBuffer.wrap(b).order(ByteOrder.BIG_ENDIAN)

    private fun parseWav(input: SeekableInput, rf64: Boolean): RawPcmFormat {
        var pos = 12L
        var channels = 0
        var rate = 0
        var bits = 0
        var formatTag = 0
        var ds64DataSize = -1L
        var fmtFound = false
        while (pos + 8 <= input.size) {
            val hdr = input.readFully(pos, 8)
            if (hdr.size < 8) break
            val ckId = String(hdr, 0, 4, Charsets.US_ASCII)
            var ckSize = le(hdr).getInt(4).toLong() and 0xffffffffL
            val body = pos + 8
            when (ckId) {
                "ds64" -> {
                    val b = le(input.readFully(body, 28))
                    ds64DataSize = b.getLong(8)
                }
                "fmt " -> {
                    val b = le(input.readFully(body, minOf(ckSize, 40).toInt()))
                    formatTag = b.getShort(0).toInt() and 0xffff
                    channels = b.getShort(2).toInt() and 0xffff
                    rate = b.getInt(4)
                    bits = b.getShort(14).toInt() and 0xffff
                    if (formatTag == 0xFFFE && ckSize >= 40) {
                        // WAVE_FORMAT_EXTENSIBLE: sub-format GUID starts at offset 24
                        formatTag = b.getShort(24).toInt() and 0xffff
                    }
                    fmtFound = true
                }
                "data" -> {
                    if (!fmtFound) throw UnsupportedAudioException("WAV data before fmt chunk")
                    if (rf64 && ckSize == 0xffffffffL && ds64DataSize > 0) ckSize = ds64DataSize
                    val length = minOf(ckSize, input.size - body)
                    val sf = when (formatTag) {
                        1 -> when (bits) {
                            8 -> PcmSampleFormat.INT8_UNSIGNED
                            16 -> PcmSampleFormat.INT16
                            24 -> PcmSampleFormat.INT24
                            32 -> PcmSampleFormat.INT32
                            else -> throw UnsupportedAudioException("Unsupported WAV bit depth $bits")
                        }
                        3 -> when (bits) {
                            32 -> PcmSampleFormat.FLOAT32
                            64 -> PcmSampleFormat.FLOAT64
                            else -> throw UnsupportedAudioException("Unsupported float WAV bit depth $bits")
                        }
                        else -> throw UnsupportedAudioException("Compressed WAV (format 0x${formatTag.toString(16)}) is not raw PCM")
                    }
                    if (channels <= 0 || rate <= 0) throw UnsupportedAudioException("Invalid WAV header")
                    return RawPcmFormat("WAV", rate, channels, bits, sf, false, body, length)
                }
            }
            pos = body + ckSize + (ckSize and 1L)
        }
        throw UnsupportedAudioException("WAV file has no data chunk")
    }

    private fun parseAiff(input: SeekableInput, aifc: Boolean): RawPcmFormat {
        var pos = 12L
        var channels = 0
        var rate = 0
        var bits = 0
        var compression = "NONE"
        var commFound = false
        while (pos + 8 <= input.size) {
            val hdr = input.readFully(pos, 8)
            if (hdr.size < 8) break
            val ckId = String(hdr, 0, 4, Charsets.US_ASCII)
            val ckSize = be(hdr).getInt(4).toLong() and 0xffffffffL
            val body = pos + 8
            when (ckId) {
                "COMM" -> {
                    val b = input.readFully(body, minOf(ckSize, 26).toInt())
                    val bb = be(b)
                    channels = bb.getShort(0).toInt()
                    bits = bb.getShort(6).toInt()
                    rate = extendedToDouble(b, 8).toInt()
                    if (aifc && b.size >= 22) compression = String(b, 18, 4, Charsets.US_ASCII)
                    commFound = true
                }
                "SSND" -> {
                    if (!commFound) throw UnsupportedAudioException("AIFF SSND before COMM")
                    val offset = be(input.readFully(body, 4)).getInt(0).toLong()
                    val dataStart = body + 8 + offset
                    val length = minOf(ckSize - 8 - offset, input.size - dataStart)
                    val little = compression == "sowt"
                    val sf = when {
                        compression == "fl32" || compression == "FL32" -> PcmSampleFormat.FLOAT32
                        compression == "fl64" || compression == "FL64" -> PcmSampleFormat.FLOAT64
                        compression == "NONE" || compression == "twos" || little -> when (bits) {
                            8 -> PcmSampleFormat.INT8_SIGNED
                            16 -> PcmSampleFormat.INT16
                            24 -> PcmSampleFormat.INT24
                            32 -> PcmSampleFormat.INT32
                            else -> throw UnsupportedAudioException("Unsupported AIFF bit depth $bits")
                        }
                        else -> throw UnsupportedAudioException("Compressed AIFF-C ($compression) is not supported")
                    }
                    val effBits = when (sf) {
                        PcmSampleFormat.FLOAT32 -> 32
                        PcmSampleFormat.FLOAT64 -> 64
                        else -> bits
                    }
                    if (channels <= 0 || rate <= 0) throw UnsupportedAudioException("Invalid AIFF header")
                    return RawPcmFormat(if (aifc) "AIFC" else "AIFF", rate, channels, effBits, sf, !little, dataStart, length)
                }
            }
            pos = body + ckSize + (ckSize and 1L)
        }
        throw UnsupportedAudioException("AIFF file has no SSND chunk")
    }

    /** IEEE 754 80-bit extended precision (AIFF sample rate). */
    private fun extendedToDouble(b: ByteArray, off: Int): Double {
        val exp = ((b[off].toInt() and 0x7f) shl 8) or (b[off + 1].toInt() and 0xff)
        var mant = 0L
        for (i in 0 until 8) mant = (mant shl 8) or (b[off + 2 + i].toLong() and 0xff)
        if (exp == 0 && mant == 0L) return 0.0
        val sign = if (b[off].toInt() and 0x80 != 0) -1.0 else 1.0
        val m = (mant ushr 1).toDouble() / (1L shl 62).toDouble() // normalized to [1,2)
        return sign * m * Math.pow(2.0, (exp - 16383).toDouble())
    }
}

/** Streams raw PCM from a WAV/AIFF file with exact, instantaneous seeking. */
class RawPcmSource(private val input: SeekableInput, val format: RawPcmFormat) : PcmSource {
    override val sampleRate: Int get() = format.sampleRate
    override val channels: Int get() = format.channels
    override val totalFrames: Long get() = format.totalFrames
    override var position: Long = 0
        private set
    private var buf = ByteArray(0)
    override val decodedFormat: String
        get() = "${format.bitsPerSample}-bit ${if (format.sampleFormat.name.startsWith("FLOAT")) "float " else ""}PCM, read directly by Seemless"

    override fun seekTo(frame: Long) {
        position = frame.coerceIn(0, totalFrames)
    }

    override fun read(dst: FloatArray, maxFrames: Int): Int {
        val frames = minOf(maxFrames.toLong(), totalFrames - position).toInt()
        if (frames <= 0) return 0
        val bpf = format.bytesPerFrame
        val need = frames * bpf
        if (buf.size < need) buf = ByteArray(need)
        val got = input.readFullyInto(format.dataOffset + position * bpf, buf, need)
        val n = got / bpf
        val bps = bpf / channels
        val be = format.bigEndian
        var o = 0
        var p = 0
        val total = n * channels
        while (o < total) {
            dst[o] = when (format.sampleFormat) {
                PcmSampleFormat.INT8_UNSIGNED -> ((buf[p].toInt() and 0xff) - 128) / 128f
                PcmSampleFormat.INT8_SIGNED -> buf[p] / 128f
                PcmSampleFormat.INT16 -> {
                    val v = if (be) (buf[p].toInt() shl 8) or (buf[p + 1].toInt() and 0xff)
                    else (buf[p + 1].toInt() shl 8) or (buf[p].toInt() and 0xff)
                    v / 32768f
                }
                PcmSampleFormat.INT24 -> {
                    val v = if (be) (buf[p].toInt() shl 16) or ((buf[p + 1].toInt() and 0xff) shl 8) or (buf[p + 2].toInt() and 0xff)
                    else (buf[p + 2].toInt() shl 16) or ((buf[p + 1].toInt() and 0xff) shl 8) or (buf[p].toInt() and 0xff)
                    v / 8388608f
                }
                PcmSampleFormat.INT32 -> {
                    val v = readInt(buf, p, be)
                    (v / 2147483648.0).toFloat()
                }
                PcmSampleFormat.FLOAT32 -> Float.fromBits(readInt(buf, p, be))
                PcmSampleFormat.FLOAT64 -> {
                    val hi = readInt(buf, if (be) p else p + 4, be).toLong()
                    val lo = readInt(buf, if (be) p + 4 else p, be).toLong() and 0xffffffffL
                    Double.fromBits((hi shl 32) or lo).toFloat()
                }
            }
            o++
            p += bps
        }
        position += n
        return n
    }

    private fun readInt(b: ByteArray, p: Int, be: Boolean): Int =
        if (be) (b[p].toInt() shl 24) or ((b[p + 1].toInt() and 0xff) shl 16) or ((b[p + 2].toInt() and 0xff) shl 8) or (b[p + 3].toInt() and 0xff)
        else (b[p + 3].toInt() shl 24) or ((b[p + 2].toInt() and 0xff) shl 16) or ((b[p + 1].toInt() and 0xff) shl 8) or (b[p].toInt() and 0xff)

    override fun close() = input.close()

    companion object {
        fun open(input: SeekableInput): RawPcmSource = RawPcmSource(input, RawPcmParser.parse(input))
    }
}

internal fun SeekableInput.readFullyInto(position: Long, dst: ByteArray, len: Int): Int {
    var got = 0
    while (got < len) {
        val n = read(position + got, dst, got, len - got)
        if (n <= 0) break
        got += n
    }
    return got
}

/** Minimal WAV writer (16-bit or float) used by tests and fixture generation. */
object WavWriter {
    fun write16(file: File, samples: FloatArray, channels: Int, sampleRate: Int) {
        val dataLen = samples.size * 2
        val bb = ByteBuffer.allocate(44 + dataLen).order(ByteOrder.LITTLE_ENDIAN)
        bb.put("RIFF".toByteArray()); bb.putInt(36 + dataLen); bb.put("WAVE".toByteArray())
        bb.put("fmt ".toByteArray()); bb.putInt(16); bb.putShort(1); bb.putShort(channels.toShort())
        bb.putInt(sampleRate); bb.putInt(sampleRate * channels * 2); bb.putShort((channels * 2).toShort()); bb.putShort(16)
        bb.put("data".toByteArray()); bb.putInt(dataLen)
        for (s in samples) bb.putShort((s.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        file.writeBytes(bb.array())
    }
}
