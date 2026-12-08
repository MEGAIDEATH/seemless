package com.seemless.desktop.audio

import com.seemless.loopengine.AlacPcmSource
import com.seemless.loopengine.FileChannelInput
import com.seemless.loopengine.Mp3FrameIndex
import com.seemless.loopengine.Mp4Reader
import com.seemless.loopengine.PcmSource
import com.seemless.loopengine.PcmSourceFactory
import com.seemless.loopengine.RawPcmParser
import com.seemless.loopengine.RawPcmSource
import org.bytedeco.ffmpeg.avcodec.AVCodec
import org.bytedeco.ffmpeg.avcodec.AVCodecContext
import org.bytedeco.ffmpeg.avcodec.AVPacket
import org.bytedeco.ffmpeg.avformat.AVFormatContext
import org.bytedeco.ffmpeg.avutil.AVChannelLayout
import org.bytedeco.ffmpeg.avutil.AVDictionary
import org.bytedeco.ffmpeg.avutil.AVFrame
import org.bytedeco.ffmpeg.global.avcodec
import org.bytedeco.ffmpeg.global.avformat
import org.bytedeco.ffmpeg.global.avutil
import org.bytedeco.ffmpeg.global.swresample
import org.bytedeco.ffmpeg.swresample.SwrContext
import org.bytedeco.javacpp.BytePointer
import org.bytedeco.javacpp.FloatPointer
import org.bytedeco.javacpp.Pointer
import org.bytedeco.javacpp.PointerPointer
import java.io.File
import java.io.IOException

/**
 * Chooses the decoder for a file on Windows and Linux:
 *  - WAV/RF64/AIFF/AIFF-C PCM → Seemless's raw reader (exact, any bit depth);
 *  - MP4/M4A holding Apple Lossless → Seemless's ALAC decoder (bit-exact, same code as Android);
 *  - everything else → FFmpeg (LGPL build bundled with the app; no system FFmpeg is used).
 */
object Decoders {
    enum class Path { RAW_PCM, ALAC, FFMPEG }

    fun pathFor(file: File): Path {
        val head = runCatching { FileChannelInput.open(file).use { it.readFully(0, 12) } }.getOrNull() ?: return Path.FFMPEG
        if (head.size >= 12) {
            val id = String(head, 0, 4, Charsets.US_ASCII); val form = String(head, 8, 4, Charsets.US_ASCII)
            val riff = ((id == "RIFF" || id == "RF64") && form == "WAVE") || (id == "FORM" && (form == "AIFF" || form == "AIFC"))
            if (riff && runCatching { FileChannelInput.open(file).use { RawPcmParser.parse(it) } }.isSuccess) return Path.RAW_PCM
            if (Mp4Reader.looksLikeMp4(head)) {
                val codec = runCatching { FileChannelInput.open(file).use { Mp4Reader.readAudioTrack(it).codec } }.getOrNull()
                if (codec == "alac") return Path.ALAC
            }
        }
        return Path.FFMPEG
    }

    fun factory(file: File): PcmSourceFactory = when (pathFor(file)) {
        Path.RAW_PCM -> PcmSourceFactory { RawPcmSource.open(FileChannelInput.open(file)) }
        Path.ALAC -> PcmSourceFactory { AlacPcmSource.openIfAlac(FileChannelInput.open(file)) ?: throw IOException("Not an Apple Lossless file") }
        Path.FFMPEG -> PcmSourceFactory { FfmpegPcmSource(file) }
    }

    fun open(file: File): PcmSource = factory(file).open()
}

/**
 * FFmpeg decoding to interleaved float frames with sample-accurate seeking: after a container seek
 * the decoder output is numbered from the frame timestamps and samples before the target are
 * discarded, so a seek lands on the exact frame (needed for sample-accurate loop points).
 *
 * Frame numbers are counted from the first sample a straight decode delivers ([origin], in
 * timestamp frames), so encoder delay / priming (MP3, AAC, Opus) never shifts a seek against a
 * straight read.
 */
class FfmpegPcmSource(private val file: File) : PcmSource {
    private val fmt = AVFormatContext(null)
    private val codecCtx: AVCodecContext
    private val stream: Int
    private val swr: SwrContext
    private val packet: AVPacket = avcodec.av_packet_alloc()
    private val frame: AVFrame = avutil.av_frame_alloc()
    private val tbNum: Int
    private val tbDen: Int
    private val startTime: Long
    override val sampleRate: Int
    override val channels: Int
    override val totalFrames: Long
    override var position: Long = 0
        private set
    override val decodedFormat: String

    private var buf = FloatArray(0)
    private var bufFrames = 0
    private var bufOffset = 0
    /** Timestamp frame of buf[0]. */
    private var bufStart = 0L
    /** Timestamp frame of the first sample of a straight decode: public frame 0. */
    private var origin = 0L
    private var eof = false
    private var nextExpected = 0L
    private var discardUntil = -1L
    private var outPtr = FloatPointer(1L)
    private var closed = false
    /**
     * MP3: FFmpeg's demuxer seeks by estimated byte position, which is not sample-exact. Like the
     * Android player, Seemless indexes every MP3 frame and feeds the decoder itself, numbering the
     * output by counting samples from the frame where feeding began.
     */
    private var mp3: Mp3FrameIndex? = null
    private var mp3Input: FileChannelInput? = null
    private var mp3Next = 0

    init {
        avutil.av_log_set_level(avutil.AV_LOG_ERROR)
        if (avformat.avformat_open_input(fmt, file.absolutePath, null, null as AVDictionary?) < 0) throw IOException("FFmpeg cannot open ${file.name}")
        fun fail(msg: String): Nothing { avformat.avformat_close_input(fmt); throw IOException(msg) }
        if (avformat.avformat_find_stream_info(fmt, null as PointerPointer<*>?) < 0) fail("No stream information in ${file.name}")
        stream = avformat.av_find_best_stream(fmt, avutil.AVMEDIA_TYPE_AUDIO, -1, -1, null as AVCodec?, 0)
        if (stream < 0) fail("No audio stream in ${file.name}")
        val st = fmt.streams(stream)
        val par = st.codecpar()
        val codec: AVCodec = avcodec.avcodec_find_decoder(par.codec_id()) ?: fail("No decoder for ${file.name}")
        codecCtx = avcodec.avcodec_alloc_context3(codec)
        avcodec.avcodec_parameters_to_context(codecCtx, par)
        if (avcodec.avcodec_open2(codecCtx, codec, null as AVDictionary?) < 0) fail("Cannot open the decoder for ${file.name}")
        if (par.codec_id() == avcodec.AV_CODEC_ID_MP3) {
            val inp = FileChannelInput.open(file)
            val idx = runCatching { Mp3FrameIndex.build(inp) }.getOrNull()
            if (idx != null && idx.frameCount > 0) { mp3 = idx; mp3Input = inp } else inp.close()
        }
        sampleRate = codecCtx.sample_rate()
        channels = codecCtx.ch_layout().nb_channels().coerceAtLeast(1)
        tbNum = st.time_base().num(); tbDen = st.time_base().den()
        startTime = if (st.start_time() != avutil.AV_NOPTS_VALUE) st.start_time() else 0L
        totalFrames = when {
            mp3 != null && mp3!!.sampleRate == codecCtx.sample_rate() -> mp3!!.totalSamples
            st.duration() > 0 -> st.duration() * tbNum * sampleRate / tbDen
            fmt.duration() > 0 -> fmt.duration() * sampleRate / avutil.AV_TIME_BASE
            else -> -1L
        }
        val layout = AVChannelLayout()
        avutil.av_channel_layout_default(layout, channels)
        swr = SwrContext(null)
        if (swresample.swr_alloc_set_opts2(swr, layout, avutil.AV_SAMPLE_FMT_FLT, sampleRate, codecCtx.ch_layout(), codecCtx.sample_fmt(), sampleRate, 0, null as Pointer?) < 0 ||
            swresample.swr_init(swr) < 0) fail("Cannot convert the samples of ${file.name}")
        decodedFormat = "${codec.name()?.getString() ?: "?"} via FFmpeg ${avutil.av_version_info()?.getString() ?: ""}".trim()
        // the first decoded frame fixes the numbering; it stays buffered, so nothing is decoded twice
        nextExpected = -1L
        if (decodeMore()) origin = bufStart
    }

    override fun seekTo(frame: Long) {
        val target = frame.coerceAtLeast(0)
        mp3?.let { index ->
            // exact: start ~10 frames early so the bit reservoir and decoder state are primed
            mp3Next = ((target / index.samplesPerFrame) - 10).coerceIn(0, index.frameCount.toLong()).toInt()
            avcodec.avcodec_flush_buffers(codecCtx)
            bufFrames = 0; bufOffset = 0; eof = false
            nextExpected = mp3Next.toLong() * index.samplesPerFrame
            discardUntil = target
            position = target
            return
        }
        val tsFrame = target + origin
        // lossy codecs need the frames before the target to rebuild their state (MDCT overlap, MP3 bit
        // reservoir, Opus pre-roll): start decoding 200 ms early and discard up to the target, so a
        // seek delivers exactly what a straight decode delivers
        val preroll = (sampleRate / 5).toLong()
        val ts = startTime + (tsFrame - preroll).coerceAtLeast(0) * tbDen / (tbNum.toLong() * sampleRate)
        avformat.av_seek_frame(fmt, stream, ts, avformat.AVSEEK_FLAG_BACKWARD)
        avcodec.avcodec_flush_buffers(codecCtx)
        bufFrames = 0; bufOffset = 0; eof = false
        nextExpected = -1L
        discardUntil = tsFrame
        position = target
    }

    /** Decodes the next frame into buf; returns false at end of stream. */
    private fun decodeMore(): Boolean {
        while (true) {
            val r = avcodec.avcodec_receive_frame(codecCtx, frame)
            if (r == 0) { convert(); return true }
            if (r == avutil.AVERROR_EOF()) return false
            if (eof) return false
            mp3?.let { index ->
                if (mp3Next >= index.frameCount) { eof = true; avcodec.avcodec_send_packet(codecCtx, null as AVPacket?); return@let }
                val bytes = mp3Input!!.readFully(index.offset(mp3Next), index.size(mp3Next))
                mp3Next++
                avcodec.av_packet_unref(packet)
                if (avcodec.av_new_packet(packet, bytes.size) == 0) {
                    packet.data().position(0).put(bytes, 0, bytes.size)
                    avcodec.avcodec_send_packet(codecCtx, packet)
                    avcodec.av_packet_unref(packet)
                }
            }
            if (mp3 != null) continue
            val rr = avformat.av_read_frame(fmt, packet)
            if (rr < 0) { eof = true; avcodec.avcodec_send_packet(codecCtx, null as AVPacket?); continue }
            if (packet.stream_index() == stream) avcodec.avcodec_send_packet(codecCtx, packet)
            avcodec.av_packet_unref(packet)
        }
    }

    private fun convert() {
        val n = frame.nb_samples()
        val ts = frame.best_effort_timestamp()
        var start = if (mp3 != null) nextExpected.coerceAtLeast(0)
            else if (ts != avutil.AV_NOPTS_VALUE) (ts - startTime) * tbNum * sampleRate / tbDen else if (nextExpected >= 0) nextExpected else 0L
        // timestamps of consecutive frames can be rounded; keep counting once the stream is followed
        if (nextExpected >= 0 && kotlin.math.abs(start - nextExpected) <= 2) start = nextExpected
        val cap = swresample.swr_get_out_samples(swr, n).coerceAtLeast(n)
        if (outPtr.capacity() < cap.toLong() * channels) { outPtr.close(); outPtr = FloatPointer(cap.toLong() * channels) }
        val got = swresample.swr_convert(swr, PointerPointer<BytePointer>(1L).put(outPtr), cap, frame.extended_data(), n)
        avutil.av_frame_unref(frame)
        val frames = got.coerceAtLeast(0)
        if (buf.size < frames * channels) buf = FloatArray(frames * channels)
        outPtr.get(buf, 0, frames * channels)
        bufFrames = frames; bufOffset = 0; bufStart = start
        nextExpected = start + frames
        if (discardUntil >= 0) {
            if (start + frames <= discardUntil) { bufOffset = frames } // entirely before the target
            else { bufOffset = (discardUntil - start).coerceIn(0, frames.toLong()).toInt(); discardUntil = -1 }
        }
    }

    override fun read(dst: FloatArray, maxFrames: Int): Int {
        var written = 0
        while (written < maxFrames) {
            if (bufOffset >= bufFrames && !decodeMore()) break
            if (bufOffset >= bufFrames) continue
            val n = minOf(maxFrames - written, bufFrames - bufOffset)
            System.arraycopy(buf, bufOffset * channels, dst, written * channels, n * channels)
            bufOffset += n; written += n
            position = bufStart + bufOffset - origin
        }
        return written
    }

    override fun close() {
        if (closed) return
        closed = true
        runCatching { mp3Input?.close() }
        swresample.swr_free(swr)
        avcodec.av_packet_free(packet)
        avutil.av_frame_free(frame)
        avcodec.avcodec_free_context(codecCtx)
        avformat.avformat_close_input(fmt)
        outPtr.close()
    }
}
