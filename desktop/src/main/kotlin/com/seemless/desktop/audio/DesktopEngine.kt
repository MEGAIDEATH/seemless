package com.seemless.desktop.audio

import com.seemless.loopengine.PcmSourceFactory
import com.seemless.loopengine.LoopRegion
import com.seemless.loopengine.LoopRenderer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import javax.sound.sampled.AudioFormat
import javax.sound.sampled.AudioSystem
import javax.sound.sampled.SourceDataLine
import kotlin.math.max

/** Where rendered PCM goes: the sound card, or nowhere (headless tests). */
interface AudioSink {
    /** Opens for [rate]/[channels]; returns the rate actually used (the engine resamples if it differs). */
    fun open(rate: Int, channels: Int): Int
    fun write(interleaved: FloatArray, frames: Int, channels: Int)
    /** Frames played so far since the last [flush]. */
    fun framesPlayed(): Long
    fun start()
    fun pause()
    fun flush()
    /** Plays out what was written, then returns. */
    fun drain()
    fun close()
    val description: String
}

/** Java Sound output (DirectSound/WASAPI on Windows, ALSA/PulseAudio on Linux). 16-bit PCM, ~250 ms buffer. */
class JavaSoundSink : AudioSink {
    private var line: SourceDataLine? = null
    private var rate = 0
    private var ch = 0
    private var bytes = ByteArray(0)
    override var description: String = "Not open"; private set

    override fun open(rate: Int, channels: Int): Int {
        val outCh = channels.coerceIn(1, 2)
        if (line != null && this.rate == rate && ch == outCh) return rate
        close()
        for (r in listOf(rate, 48000, 44100)) {
            val f = AudioFormat(r.toFloat(), 16, outCh, true, false)
            val l = runCatching { AudioSystem.getSourceDataLine(f).also { it.open(f, r * outCh * 2 / 4) } }.getOrNull() ?: continue
            line = l; this.rate = r; ch = outCh
            description = "${l.format.sampleRate.toInt()} Hz · 16-bit · ${if (outCh == 1) "mono" else "stereo"} · ${AudioSystem.getMixerInfo().firstOrNull()?.name ?: "default device"}"
            return r
        }
        throw IllegalStateException("No audio output device is available")
    }

    override fun write(interleaved: FloatArray, frames: Int, channels: Int) {
        val l = line ?: return
        val n = frames * channels
        if (bytes.size < n * 2) bytes = ByteArray(n * 2)
        for (i in 0 until n) {
            val v = (interleaved[i].coerceIn(-1f, 1f) * 32767f).toInt()
            bytes[i * 2] = v.toByte(); bytes[i * 2 + 1] = (v shr 8).toByte()
        }
        var off = 0
        while (off < n * 2) off += l.write(bytes, off, n * 2 - off)
    }

    override fun framesPlayed(): Long = line?.longFramePosition ?: 0
    override fun start() { line?.start() }
    override fun pause() { line?.stop() }
    override fun flush() { line?.let { it.stop(); it.flush() } }
    override fun drain() { line?.drain() }
    override fun close() { line?.close(); line = null }
}

/** Discards audio at real-time pace (or as fast as possible), counting what was "played". */
class NullSink(private val realtime: Boolean = false) : AudioSink {
    private var rate = 44100
    private var played = 0L
    var written = 0L; private set
    /** Every frame that went to the sink (tests read the rendered audio from here). */
    var capture: ((FloatArray, Int, Int) -> Unit)? = null
    override val description = "No audio device (test sink)"
    override fun open(rate: Int, channels: Int): Int { this.rate = rate; return rate }
    override fun write(interleaved: FloatArray, frames: Int, channels: Int) {
        capture?.invoke(interleaved, frames, channels)
        written += frames; played += frames
        if (realtime) Thread.sleep(frames * 1000L / rate)
    }
    override fun framesPlayed() = played
    override fun start() {}
    override fun pause() {}
    override fun flush() { played = 0 }
    override fun drain() {}
    override fun close() {}
}

/**
 * The desktop audio engine: one render thread pulls from a [LoopRenderer] (the song, with its loop
 * engaged when seamless looping is on) and writes to the sink, applying the
 * loudness-normalisation gain (gliding when it changes during a song). Mirrors the Android engine.
 */
class DesktopEngine(private val sink: AudioSink) {
    interface Listener {
        fun onEnded(token: Long) {}
        fun onError(token: Long, e: Throwable) {}
        fun onLoopTransition(token: Long) {}
        fun onPlayingChanged(playing: Boolean) {}
        /** About [NEAR_END_S] seconds before the end: the next track may be offered with [setNext]. */
        fun onNearEnd(token: Long) {}
        /** Playback moved from [from] into the offered track [to] with no gap. */
        fun onGaplessAdvance(from: Long, to: Long) {}
    }

    private sealed interface Cmd {
        data class Load(val token: Long, val factory: PcmSourceFactory, val startMs: Long, val play: Boolean, val gain: Float) : Cmd
        data object Play : Cmd
        data object Pause : Cmd
        data class Seek(val token: Long, val ms: Long) : Cmd
        data class Loop(val token: Long, val region: ((Int) -> LoopRegion)?, val enabled: Boolean, val jumpToStart: Boolean, val seekToMs: Long?) : Cmd
        data class Gain(val token: Long, val gain: Float) : Cmd
        data class Eq(val profile: com.seemless.loopengine.EqProfile?) : Cmd
        data object Stop : Cmd
        data object Release : Cmd
        data class Next(val forToken: Long, val token: Long, val factory: PcmSourceFactory, val gain: Float) : Cmd
        data object ClearNext : Cmd
    }

    companion object { const val NEAR_END_S = 8 }

    /** Visualizer: band levels are computed only while this is on. */
    @Volatile var visualize: Boolean = false
    @Volatile private var spectrum: com.seemless.loopengine.SpectrumAnalyzer? = null
    fun spectrumLevels(): FloatArray? = spectrum?.levels()

    private class Pending(val token: Long, val renderer: LoopRenderer, val gain: Float)
    private var next: Pending? = null
    private var nearEndSent = false

    /** Gapless: the track after the one playing as [forToken], opened now and started at its exact last sample. */
    fun setNext(forToken: Long, token: Long, factory: PcmSourceFactory, gain: Float) = commands.put(Cmd.Next(forToken, token, factory, gain))
    fun clearNext() = commands.put(Cmd.ClearNext)
    private fun dropNext() { next?.renderer?.close(); next = null }

    @Volatile var listener: Listener? = null
    @Volatile var token = 0L; private set
    @Volatile var isPlaying = false; private set
    @Volatile var isLoaded = false; private set
    @Volatile var decodedFormat: String = ""; private set
    val outputDescription: String get() = sink.description

    private val commands = LinkedBlockingQueue<Cmd>()
    private var renderer: LoopRenderer? = null
    private var wantPlay = false
    private var ended = false
    private var released = false
    private var gain = 1f
    private var target = 1f
    private var sinkRate = 0
    private var buf = FloatArray(0)
    private var out = FloatArray(0)
    private var transitionsSeen = 0
    @Volatile private var positionFrames = 0L
    @Volatile private var rate = 44100
    @Volatile private var total = -1L
    private val lock = Any()
    private val anchors = ArrayDeque<LoopRenderer.Jump>()
    private var playedAtFlush = 0L
    private var renderedAtFlush = 0L

    private val thread = Thread({ loop() }, "SeemlessAudio").apply { isDaemon = true; priority = Thread.MAX_PRIORITY; start() }

    fun load(token: Long, factory: PcmSourceFactory, startMs: Long, play: Boolean, gain: Float) {
        this.token = token; isLoaded = false; commands.removeIf { it !is Cmd.Eq }; commands.put(Cmd.Load(token, factory, startMs, play, gain))
    }
    fun play() = commands.put(Cmd.Play)
    fun pause() = commands.put(Cmd.Pause)
    fun seekTo(token: Long, ms: Long) = commands.put(Cmd.Seek(token, ms))
    /**
     * Applies a loop to the track identified by [token] (ignored for another track). [region] gets the
     * decoder's sample rate and returns the loop in that rate's frames.
     */
    fun setLoop(token: Long, region: ((Int) -> LoopRegion)?, enabled: Boolean, jumpToStart: Boolean = false, seekToMs: Long? = null) =
        commands.put(Cmd.Loop(token, region, enabled, jumpToStart, seekToMs))
    fun setGain(token: Long, g: Float) = commands.put(Cmd.Gain(token, g))

    /** Equalizer for everything from now on (null or flat = bypassed). */
    fun setEqualizer(p: com.seemless.loopengine.EqProfile?) = commands.put(Cmd.Eq(p?.takeUnless { it.isFlat }))
    private var eqProfile: com.seemless.loopengine.EqProfile? = null
    private var eq: com.seemless.loopengine.GraphicEqualizer? = null
    @Volatile var eqActive: Boolean = false
        private set
    fun stop() { commands.clear(); commands.put(Cmd.Stop) }
    fun release() { commands.clear(); commands.put(Cmd.Release) }

    /** Source position of what is audible now, in ms. */
    fun positionMs(): Long = synchronized(lock) {
        val played = playedAtFlush + sink.framesPlayed()
        var a: LoopRenderer.Jump? = null
        for (j in anchors) if (j.outputFrame <= played) a = j else break
        val src = a?.let { it.sourceFrame + (played - it.outputFrame) } ?: positionFrames
        val clamped = if (total > 0) src.coerceIn(0, total) else src
        clamped * 1000 / rate
    }

    fun durationMs(): Long = if (total > 0) total * 1000 / rate else 0

    private fun loop() {
        while (!released) {
            val rendering = renderer != null && wantPlay && !ended && isLoaded
            val cmd = if (rendering) commands.poll() else runCatching { commands.take() }.getOrNull()
            if (cmd != null) { try { handle(cmd) } catch (t: Throwable) { fail(t) }; continue }
            if (!rendering) continue
            try { renderChunk() } catch (t: Throwable) { fail(t) }
        }
    }

    private fun fail(t: Throwable) {
        val tok = token
        renderer?.close(); renderer = null; isLoaded = false; wantPlay = false; setPlaying(false)
        listener?.onError(tok, t)
    }

    private fun handle(cmd: Cmd) {
        when (cmd) {
            is Cmd.Load -> {
                dropNext(); nearEndSent = false
                renderer?.close()
                ended = false
                val r = LoopRenderer(cmd.factory)
                renderer = r
                decodedFormat = r.decodedFormat
                transitionsSeen = 0
                gain = cmd.gain; target = cmd.gain
                sinkRate = sink.open(r.sampleRate, r.channels)
                sink.flush()
                synchronized(lock) {
                    rate = r.sampleRate; total = r.totalFrames
                    anchors.clear(); playedAtFlush = 0
                    val start = cmd.startMs * r.sampleRate / 1000
                    if (start > 0) r.seekTo(start)
                    renderedAtFlush = r.renderedFrames
                    anchors.addAll(r.drainJumps().map { LoopRenderer.Jump(it.outputFrame - renderedAtFlush, it.sourceFrame) })
                    if (anchors.isEmpty()) anchors.addLast(LoopRenderer.Jump(0, start))
                    positionFrames = start
                }
                isLoaded = true
                wantPlay = cmd.play
                if (wantPlay) { sink.start(); setPlaying(true) }
            }
            Cmd.Play -> if (isLoaded && !ended) { wantPlay = true; sink.start(); setPlaying(true) }
            Cmd.Pause -> { wantPlay = false; sink.pause(); setPlaying(false) }
            is Cmd.Seek -> if (cmd.token == token && isLoaded) seekInternal(cmd.ms * rate / 1000)
            is Cmd.Loop -> {
                val r = renderer ?: return
                if (cmd.token != token) return
                val region = cmd.region?.invoke(r.sampleRate)
                r.setLoop(region, cmd.enabled)
                when {
                    cmd.seekToMs != null -> seekInternal(cmd.seekToMs * rate / 1000)
                    cmd.jumpToStart && region != null && r.loopEnabled && r.sourcePosition < region.startFrame -> seekInternal(region.startFrame)
                }
                if (ended && r.loopEnabled) ended = false
            }
            is Cmd.Gain -> if (cmd.token == token) target = cmd.gain
            is Cmd.Eq -> { eqProfile = cmd.profile; eqActive = cmd.profile != null; eq?.setProfile(cmd.profile); if (cmd.profile == null) eq = null }
            is Cmd.Next -> {
                val r = renderer
                if (r == null || cmd.forToken != token) return
                dropNext()
                val n = runCatching { LoopRenderer(cmd.factory) }.getOrNull() ?: return
                if (n.sampleRate != r.sampleRate || n.channels != r.channels) { n.close(); return }
                next = Pending(cmd.token, n, cmd.gain)
            }
            Cmd.ClearNext -> { dropNext(); nearEndSent = false }
            Cmd.Stop -> { wantPlay = false; dropNext(); nearEndSent = false; renderer?.close(); renderer = null; isLoaded = false; sink.flush(); setPlaying(false) }
            Cmd.Release -> { renderer?.close(); renderer = null; sink.close(); setPlaying(false); released = true }
        }
    }

    private fun seekInternal(frame: Long) {
        val r = renderer ?: return
        sink.flush()
        synchronized(lock) {
            r.seekTo(frame)
            playedAtFlush = 0
            renderedAtFlush = r.renderedFrames
            anchors.clear()
            anchors.addAll(r.drainJumps().map { LoopRenderer.Jump(it.outputFrame - renderedAtFlush, it.sourceFrame) })
            if (anchors.isEmpty()) anchors.addLast(LoopRenderer.Jump(0, frame))
            positionFrames = frame
        }
        ended = false
        if (wantPlay) sink.start()
    }

    private fun renderChunk() {
        val r = renderer ?: return
        val frames = 2048
        val ch = r.channels
        if (buf.size < frames * ch) buf = FloatArray(frames * ch)
        val n = r.render(buf, frames)
        val jumps = r.drainJumps()
        if (jumps.isNotEmpty()) synchronized(lock) {
            anchors.addAll(jumps.map { LoopRenderer.Jump(it.outputFrame - renderedAtFlush, it.sourceFrame) })
            while (anchors.size > 32) anchors.removeFirst()
        }
        positionFrames = r.sourcePosition
        if (r.transitionsCompleted > transitionsSeen) { transitionsSeen = r.transitionsCompleted; listener?.onLoopTransition(token) }
        if (n > 0) {
            applyGain(n, ch, r.sampleRate)
            eqProfile?.let { p ->
                var e = eq
                if (e == null || e.sampleRate != r.sampleRate || e.channels != ch) { e = com.seemless.loopengine.GraphicEqualizer(r.sampleRate, ch).apply { setProfile(p) }; eq = e }
                e.process(buf, n)
            }
            if (visualize) {
                val sp = spectrum?.takeIf { it.sampleRate == r.sampleRate } ?: com.seemless.loopengine.SpectrumAnalyzer(r.sampleRate).also { spectrum = it }
                sp.feed(buf, n, ch)
            }
            val outCh = if (ch > 2) 2 else ch
            val data = if (ch > 2) downmix(n, ch) else buf
            if (sinkRate != r.sampleRate) {
                val (res, m) = resample(data, n, outCh, r.sampleRate, sinkRate)
                sink.write(res, m, outCh)
            } else sink.write(data, n, outCh)
        }
        if (!nearEndSent && !r.loopEnabled && r.totalFrames > 0 && r.totalFrames - r.sourcePosition < r.sampleRate.toLong() * NEAR_END_S) {
            nearEndSent = true
            listener?.onNearEnd(token)
        }
        val nx = next
        if (n < frames && nx != null && !r.loopEnabled) {
            val from = token
            next = null; nearEndSent = false
            synchronized(lock) {
                val boundary = r.renderedFrames - renderedAtFlush
                r.close()
                renderer = nx.renderer
                token = nx.token
                total = nx.renderer.totalFrames
                renderedAtFlush = -boundary
                anchors.clear()
                anchors.addLast(LoopRenderer.Jump(boundary, 0))
                positionFrames = 0
            }
            decodedFormat = nx.renderer.decodedFormat
            gain = nx.gain; target = nx.gain
            transitionsSeen = 0
            listener?.onGaplessAdvance(from, nx.token)
            return
        }
        if (n < frames) {
            sink.drain()
            ended = true
            setPlaying(false)
            listener?.onEnded(token)
        }
    }

    private fun applyGain(frames: Int, ch: Int, sr: Int) {
        if (gain == 1f && target == 1f) return
        val per = if (gain != target) kotlin.math.abs(target - gain) / (0.75f * sr) else 0f
        var i = 0
        for (f in 0 until frames) {
            for (c in 0 until ch) { buf[i] *= gain; i++ }
            if (gain < target) gain = minOf(target, gain + per) else if (gain > target) gain = maxOf(target, gain - per)
        }
    }

    private fun downmix(frames: Int, ch: Int): FloatArray {
        if (out.size < frames * 2) out = FloatArray(frames * 2)
        for (f in 0 until frames) {
            val b = f * ch
            if (ch == 6) {
                val c = buf[b + 2] * 0.707f
                out[f * 2] = (buf[b] + c + buf[b + 4] * 0.707f) / 2.414f
                out[f * 2 + 1] = (buf[b + 1] + c + buf[b + 5] * 0.707f) / 2.414f
            } else {
                var l = 0f; var rr = 0f; var nl = 0; var nr = 0
                for (c in 0 until ch) if (c % 2 == 0) { l += buf[b + c]; nl++ } else { rr += buf[b + c]; nr++ }
                out[f * 2] = l / max(1, nl); out[f * 2 + 1] = rr / max(1, nr)
            }
        }
        return out
    }

    private var resPhase = 0.0
    private var resLast = FloatArray(2)
    private var resBuf = FloatArray(0)

    /** Linear resampling, only used when the output device cannot open the file's own rate. */
    private fun resample(src: FloatArray, frames: Int, ch: Int, from: Int, to: Int): Pair<FloatArray, Int> {
        val step = from.toDouble() / to
        val outFrames = ((frames - resPhase) / step).toInt().coerceAtLeast(0)
        if (resBuf.size < (outFrames + 2) * ch) resBuf = FloatArray((outFrames + 2) * ch)
        var pos = resPhase
        var k = 0
        while (pos < frames - 1 && k < outFrames + 1) {
            val i = pos.toInt(); val fr = (pos - i).toFloat()
            for (c in 0 until ch) resBuf[k * ch + c] = src[i * ch + c] * (1 - fr) + src[(i + 1) * ch + c] * fr
            k++; pos += step
        }
        resPhase = pos - frames
        for (c in 0 until ch) resLast[c] = src[(frames - 1) * ch + c]
        return resBuf to k
    }

    private fun setPlaying(p: Boolean) {
        if (isPlaying == p) return
        isPlaying = p
        listener?.onPlayingChanged(p)
    }

    @Suppress("unused") private fun idle() = commands.poll(10, TimeUnit.MILLISECONDS)
}
