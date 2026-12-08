package com.seemless.app.playback.engine

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import android.net.Uri
import android.util.Log
import com.seemless.loopengine.Mp3FrameIndex
import com.seemless.loopengine.OggPacketReader
import com.seemless.loopengine.OggPageIndex
import com.seemless.loopengine.PcmSource
import com.seemless.loopengine.SeekableInput
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.roundToLong

/**
 * Decodes a compressed track (MP3, AAC/M4A, FLAC, Vorbis, Opus, ALAC where supported, ...) to
 * interleaved float PCM with sample-accurate seeking.
 *
 * Seeking: the extractor is positioned ~200 ms before the target (on the previous sync sample)
 * so that codecs with pre-roll (Opus, Vorbis, AAC) have converged; decoded output before the
 * target frame is discarded using presentation timestamps. Positions are always derived from
 * presentation timestamps, so linear playback and seek-based access agree on which frame is
 * which — essential for a loop seam to line up.
 */
class MediaCodecPcmSource(
    private val context: Context,
    private val uri: Uri,
    /** Post-seek label correction to use instead of [SeekCalibration] (calibration itself passes 0). */
    private val correctionOverride: Long? = null,
) : PcmSource {

    private val extractor = MediaExtractor()
    private var mp3: Mp3FrameIndex? = null
    private var mp3Input: SeekableInput? = null
    private var mp3Next = 0
    // Vorbis: own Ogg packet feed numbered by granule positions (see OggPageIndex)
    private var ogg: OggPageIndex? = null
    private var oggInput: SeekableInput? = null
    private var oggReader: OggPacketReader? = null
    private var oggTrailer = 0
    private var oggPacketId = 0L
    private val oggAnchors = HashMap<Long, Long>()
    private var oggNextLabel = UNANCHORED
    private var oggFallbackStart = 0L
    private val held = ArrayList<FloatArray>()
    private val ready = ArrayDeque<Pair<Long, FloatArray>>()
    /** Added to decoder timestamps after a seek that did not start at the beginning of the file. */
    private var labelOffset = 0L
    /** Set by a seek that restarts at the file start: the first output buffer defines frame 0. */
    private var anchorToZero = false
    private lateinit var codec: MediaCodec
    /** The configuration, kept so a decoder whose state survives flush() can be reset fully. */
    private lateinit var codecFormat: MediaFormat
    private var resetOnSeek = false
    private val info = MediaCodec.BufferInfo()
    private var inputEos = false
    private var outputEos = false

    override var sampleRate: Int = 0
        private set
    override var channels: Int = 0
        private set
    override var totalFrames: Long = -1
        private set
    var mime: String = ""
        private set
    private var floatOutput = false
    private var outChannels: Int = 2

    // decoded-but-unread PCM
    private var pending = FloatArray(0)
    private var pendingFrames = 0
    private var pendingOffset = 0
    private var pendingStartFrame = 0L
    private var expectedNextFrame = 0L
    private var discardUntil = -1L

    // sample rate is needed by consumeOutput before the val is assigned during priming
    private var sampleRateInternal = 44100

    override val position: Long get() = if (pendingOffset < pendingFrames) pendingStartFrame + pendingOffset else expectedNextFrame

    init {
        try {
            extractor.setDataSource(context, uri, null)
            var track = -1
            for (i in 0 until extractor.trackCount) {
                val m = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
                if (m.startsWith("audio/")) { track = i; break }
            }
            if (track < 0) throw IOException("No audio track found")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            mime = format.getString(MediaFormat.KEY_MIME)!!
            if (mime == MediaFormat.MIMETYPE_AUDIO_MPEG) {
                val inp = ContentInput.open(context, uri)
                val idx = runCatching { Mp3FrameIndex.build(inp) }.getOrNull()
                if (idx != null) { mp3 = idx; mp3Input = inp } else inp.close()
            }
            if (mime == MediaFormat.MIMETYPE_AUDIO_VORBIS) setUpOgg()
            val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) else -1L
            format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_FLOAT)
            codec = MediaCodec.createDecoderByType(mime)
            if (mime == MediaFormat.MIMETYPE_AUDIO_AAC) {
                // Android's AAC decoder applies loudness normalisation, DRC and a PCM limiter by
                // default. They change the music and keep state across flush(), so two decodes of
                // the same audio would differ. Seemless plays the file as encoded.
                if (Build.VERSION.SDK_INT >= 28) {
                    format.setInteger(MediaFormat.KEY_AAC_DRC_EFFECT_TYPE, -1)
                }
                format.setInteger(MediaFormat.KEY_AAC_DRC_TARGET_REFERENCE_LEVEL, -1)
                format.setInteger(MediaFormat.KEY_AAC_DRC_ATTENUATION_FACTOR, 0)
                format.setInteger(MediaFormat.KEY_AAC_DRC_BOOST_FACTOR, 0)
                format.setInteger(MediaFormat.KEY_AAC_DRC_HEAVY_COMPRESSION, 0)
                format.setInteger("aac-pcm-limiter-enable", 0)
                resetOnSeek = true
            }
            codecFormat = format
            codec.configure(format, null, null, 0)
            codec.start()
            // Prime: decode until the real output format (rate/channels after SBR/PS etc.) is known.
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            outChannels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var primed = false
            var guard = 0
            while (!primed && guard++ < 2000) {
                feedInput()
                val idx = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val of = codec.outputFormat
                        rate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        outChannels = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        floatOutput = of.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            of.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                    }
                    idx >= 0 -> {
                        if (!floatOutput) {
                            val of = codec.getOutputFormat(idx)
                            floatOutput = of.containsKey(MediaFormat.KEY_PCM_ENCODING) && of.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                            rate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            outChannels = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                        sampleRateInternal = rate
                        consumeOutput(idx)
                        primed = pendingFrames > 0 || ready.isNotEmpty() || outputEos
                    }
                }
                if (outputEos) primed = true
            }
            if (!primed) throw IOException("Decoder produced no output")
            Log.i(TAG, "decoder ${codec.name} for $mime: ${rate} Hz, $outChannels ch, ${if (floatOutput) "float" else "16-bit"} output")
            sampleRate = rate
            channels = outChannels
            totalFrames = mp3?.totalSamples?.takeIf { mp3!!.sampleRate == rate }
                ?: ogg?.totalSamples?.takeIf { it > 0 }
                ?: if (durationUs > 0) (durationUs * rate / 1_000_000.0).roundToLong() else -1L
            // Decoders treat their first output after start() and after flush() differently
            // (priming/decoder-delay trimming). Starting every session from a flush makes linear
            // playback and seeks agree on frame numbering, which loop seams depend on.
            seekTo(0)
        } catch (e: Exception) {
            if (::codec.isInitialized) runCatching { codec.release() }
            runCatching { extractor.release() }
            throw if (e is IOException) e else IOException("Cannot decode audio: ${e.message}", e)
        }
    }

    /**
     * Uses Seemless's own Ogg packet feed when the stream can be indexed and its packets match what
     * Android's extractor hands the decoder (the extractor may append a 4-byte page-sample count).
     */
    private fun setUpOgg() {
        val inp = ContentInput.open(context, uri)
        val idx = runCatching { OggPageIndex.build(inp) }.getOrNull()
        val first = idx?.let { runCatching { it.reader(inp, 0).next() }.getOrNull() }
        val probe = ByteBuffer.allocate(256 * 1024)
        val extractorSize = extractor.readSampleData(probe, 0) // does not advance
        val trailer = if (first != null) extractorSize - first.data.size else -1
        if (idx != null && (trailer == 0 || trailer == 4)) {
            ogg = idx; oggInput = inp; oggTrailer = trailer
            Log.i(TAG, "ogg index: ${idx.pageCount} pages, ${idx.totalSamples} samples, trailer $trailer")
        } else {
            Log.i(TAG, "ogg index not used (extractor packet $extractorSize bytes, ours ${first?.data?.size})")
            inp.close()
        }
    }

    private fun feedInput() {
        if (inputEos) return
        val idx = codec.dequeueInputBuffer(0)
        if (idx < 0) return
        val buf = codec.getInputBuffer(idx) ?: return
        if (ogg != null) {
            val pk = oggReader?.next()
            if (pk == null) {
                codec.queueInputBuffer(idx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                inputEos = true
                return
            }
            if (pk.data.size + oggTrailer > buf.capacity()) throw IOException("Ogg packet larger than decoder input buffer")
            buf.clear()
            buf.put(pk.data)
            if (oggTrailer == 4) buf.order(ByteOrder.LITTLE_ENDIAN).putInt(-1) // page sample count unknown: no trimming
            val id = oggPacketId++
            if (pk.granule >= 0 && !pk.pageIsLast) oggAnchors[id] = pk.granule
            // the timestamp carries the packet id, so output can be matched to its page
            codec.queueInputBuffer(idx, 0, pk.data.size + oggTrailer, id * 1000L, 0)
            return
        }
        val index = mp3
        if (index != null) {
            if (mp3Next >= index.frameCount) {
                codec.queueInputBuffer(idx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                inputEos = true
            } else {
                val bytes = mp3Input!!.readFully(index.offset(mp3Next), index.size(mp3Next))
                buf.clear()
                buf.put(bytes)
                val pts = mp3Next.toLong() * index.samplesPerFrame * 1_000_000L / index.sampleRate
                codec.queueInputBuffer(idx, 0, bytes.size, pts, 0)
                mp3Next++
            }
            return
        }
        val size = extractor.readSampleData(buf, 0)
        if (size < 0) {
            codec.queueInputBuffer(idx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
            inputEos = true
        } else {
            codec.queueInputBuffer(idx, 0, size, extractor.sampleTime, 0)
            extractor.advance()
        }
    }

    private fun consumeOutput(idx: Int) {
        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputEos = true
        val size = info.size
        if (size <= 0) { codec.releaseOutputBuffer(idx, false); return }
        val buf = codec.getOutputBuffer(idx)!!
        buf.position(info.offset)
        buf.limit(info.offset + size)
        buf.order(ByteOrder.nativeOrder())
        var samples = if (floatOutput) size / 4 else size / 2
        if (pending.size < size / 2) pending = FloatArray(size / 2)
        if (floatOutput) {
            buf.asFloatBuffer().get(pending, 0, samples)
            // Some decoders report float output but deliver 16-bit PCM. Real float PCM stays near
            // [-1, 1]; 16-bit data read as float produces NaN/huge values, so fall back for good.
            if (!plausibleFloat(pending, samples)) {
                Log.w(TAG, "$mime decoder reported float PCM but delivered 16-bit; switching")
                floatOutput = false
                samples = size / 2
                buf.position(info.offset)
            }
        }
        if (!floatOutput) {
            val sb = buf.asShortBuffer()
            for (i in 0 until samples) pending[i] = sb.get(i) / 32768f
        }
        val frames = samples / outChannels
        codec.releaseOutputBuffer(idx, false)
        if (ogg != null) { consumeOgg(frames); return }
        val rawFrame = (info.presentationTimeUs * sampleRateInternal / 1_000_000.0).roundToLong()
        if (anchorToZero) {
            // Frames are numbered by count from the start of the file, whatever timestamp the
            // decoder gives its first output (MP3 and AAC decoders start well above zero).
            labelOffset = -rawFrame
            anchorToZero = false
        }
        val ptsFrame = rawFrame + labelOffset
        // MP3 is fed frame by frame from our own index, so output is numbered by counting samples from
        // the frame where feeding began; the decoder's timestamps are not needed (nor reliable) there.
        val start = when {
            mp3 != null -> expectedNextFrame
            discardUntil >= 0 || abs(ptsFrame - expectedNextFrame) > 2 -> ptsFrame
            else -> expectedNextFrame
        }
        pendingFrames = frames
        pendingOffset = 0
        if (discardUntil >= 0) {
            val skip = (discardUntil - start).coerceIn(0, frames.toLong()).toInt()
            pendingOffset = skip
            if (start + frames > discardUntil) discardUntil = -1L
        }
        pendingStartFrame = start
        expectedNextFrame = start + frames
        if (pendingOffset >= pendingFrames) { pendingFrames = 0; pendingOffset = 0 }
    }

    /**
     * Vorbis output is counted from the first page end it passes (whose granule is exact); output
     * before that anchor is held and numbered backwards from it.
     */
    private fun consumeOgg(frames: Int) {
        pendingFrames = 0
        pendingOffset = 0
        if (frames > 0) {
            val chunk = pending.copyOf(frames * outChannels)
            if (oggNextLabel == UNANCHORED) {
                held += chunk
                val g = oggAnchors.remove((info.presentationTimeUs + 500) / 1000)
                if (g != null) releaseHeld(g - held.sumOf { it.size / outChannels })
            } else {
                ready.addLast(oggNextLabel to chunk)
                oggNextLabel += frames
            }
        }
        if (outputEos && held.isNotEmpty()) releaseHeld(oggFallbackStart)
    }

    private fun releaseHeld(firstLabel: Long) {
        var label = firstLabel
        for (c in held) { ready.addLast(label to c); label += c.size / outChannels }
        held.clear()
        oggNextLabel = label
    }

    private fun deliverOgg(start: Long, data: FloatArray) {
        val frames = data.size / outChannels
        pending = data
        var end = frames.toLong()
        if (totalFrames > 0) end = minOf(end, totalFrames - start)
        var skip = if (start < 0) -start else 0L
        if (discardUntil >= 0) {
            skip = maxOf(skip, discardUntil - start)
            if (start + frames > discardUntil) discardUntil = -1L
        }
        pendingStartFrame = start
        expectedNextFrame = start + frames
        if (skip >= end) { pendingFrames = 0; pendingOffset = 0; return }
        pendingFrames = end.toInt()
        pendingOffset = skip.toInt()
    }

    /** Decodes until data is pending; returns false at end of stream. */
    private fun fill(): Boolean {
        var guard = 0
        while (pendingOffset >= pendingFrames) {
            val r = ready.removeFirstOrNull()
            if (r != null) { deliverOgg(r.first, r.second); continue }
            if (outputEos) return false
            feedInput()
            val idx = codec.dequeueOutputBuffer(info, 10_000)
            if (idx >= 0) consumeOutput(idx)
            else if (idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val of = codec.outputFormat
                outChannels = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                if (of.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                    floatOutput = of.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                }
            } else if (++guard > 500) throw IOException("Decoder stalled")
        }
        return true
    }

    override fun read(dst: FloatArray, maxFrames: Int): Int {
        var produced = 0
        while (produced < maxFrames) {
            if (!fill()) break
            val n = minOf(maxFrames - produced, pendingFrames - pendingOffset)
            if (outChannels == channels) {
                System.arraycopy(pending, pendingOffset * channels, dst, produced * channels, n * channels)
            } else {
                // channel layout changed mid-stream (rare): map to the advertised count
                for (f in 0 until n) for (c in 0 until channels) {
                    dst[(produced + f) * channels + c] = pending[(pendingOffset + f) * outChannels + minOf(c, outChannels - 1)]
                }
            }
            pendingOffset += n
            produced += n
        }
        return produced
    }

    override fun seekTo(frame: Long) {
        val target = frame.coerceAtLeast(0)
        val targetUs = target * 1_000_000L / sampleRate
        val preRollUs = 200_000L
        val index = mp3
        val oi = ogg
        val fromStart: Boolean
        if (oi != null) {
            val page = oi.seekPage(target, OGG_SEEK_MARGIN)
            fromStart = page < 0
            oggReader = oi.reader(oggInput!!, if (fromStart) 0 else page)
            oggFallbackStart = if (fromStart) 0L else oi.granule(page - 1)
            oggAnchors.clear(); held.clear(); ready.clear()
            oggNextLabel = UNANCHORED
        } else if (index != null) {
            // exact: start ~10 frames early so the bit reservoir and decoder state are primed
            mp3Next = ((target / index.samplesPerFrame) - 10).coerceIn(0, index.frameCount.toLong()).toInt()
            fromStart = mp3Next == 0
        } else {
            val seekUs = (targetUs - preRollUs).coerceAtLeast(0)
            extractor.seekTo(seekUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            fromStart = seekUs == 0L || extractor.sampleTime <= 0
        }
        // Decoders label output after a mid-file seek differently from output after a seek to the
        // start (priming/decoder delay). The per-file correction measured by SeekCalibration makes
        // both agree; seeks that restart from the beginning are the reference and need none.
        anchorToZero = fromStart
        labelOffset = if (fromStart || oi != null) 0L else correctionOverride ?: SeekCalibration.offsetFor(context, uri)
        if (resetOnSeek) {
            // a full reset gives every decode the same starting state
            codec.stop()
            codec.configure(codecFormat, null, null, 0)
            codec.start()
        } else {
            codec.flush()
        }
        inputEos = false
        outputEos = false
        pendingFrames = 0
        pendingOffset = 0
        discardUntil = target
        expectedNextFrame = if (index != null) mp3Next.toLong() * index.samplesPerFrame + labelOffset else target
        // decode up to the target now so the first read is immediate
        fill()
    }

    /** Whether mid-file seeks need a measured correction (exact containers do not). */
    val needsCalibration: Boolean get() = mime != MediaFormat.MIMETYPE_AUDIO_RAW && mime != MediaFormat.MIMETYPE_AUDIO_FLAC && ogg == null

    override val decodedFormat: String
        get() = "${if (floatOutput) "32-bit float" else "16-bit"} PCM from ${codec.name}"

    private fun plausibleFloat(a: FloatArray, n: Int): Boolean {
        for (i in 0 until n) {
            val v = a[i]
            if (v.isNaN() || v > 4f || v < -4f) return false
        }
        return true
    }

    private companion object {
        const val TAG = "SeemlessPerf"
        const val UNANCHORED = Long.MIN_VALUE
        /** Decoding starts at a page ending at least this many samples before a seek target. */
        const val OGG_SEEK_MARGIN = 16384L
    }

    override fun close() {
        runCatching { mp3Input?.close() }
        runCatching { oggInput?.close() }
        runCatching { codec.stop() }
        runCatching { codec.release() }
        runCatching { extractor.release() }
    }
}
