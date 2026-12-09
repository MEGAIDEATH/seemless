package com.seemless.app.playback.engine

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.util.Log
import com.seemless.loopengine.LoopRegion
import com.seemless.loopengine.LoopRenderer
import com.seemless.loopengine.MixPlan
import com.seemless.loopengine.MixStyle
import com.seemless.loopengine.MixTransition
import com.seemless.loopengine.PcmSourceFactory
import java.util.concurrent.LinkedBlockingQueue
import kotlin.math.max

/** What actually reaches Android's audio system, as opposed to what the source file contains. */
data class OutputInfo(
    /** How the source is decoded before output (decoder and sample format). */
    val decoded: String,
    val sampleRate: Int,
    val channels: Int,
    val sourceChannels: Int,
    val encoding: String,
    val bufferMs: Int,
    /** Native mixer rate reported by the platform (null if unknown). */
    val mixerSampleRate: Int?,
    val deviceName: String?,
    val deviceType: String?,
    val deviceSampleRates: List<Int>,
    val underruns: Int,
)

/**
 * Seemless's audio engine: one dedicated render thread pulls PCM from a [LoopRenderer] and writes
 * it to a single streaming [AudioTrack] (float PCM at the source sample rate, power-saving
 * performance mode). The render thread blocks on the AudioTrack while playing and on its command
 * queue while paused, so it consumes no CPU when idle and never polls.
 *
 * All public methods are thread-safe and asynchronous; listener callbacks arrive on the main thread.
 */
class SeemlessAudioEngine(context: Context) {

    interface Listener {
        fun onPlayingChanged(playing: Boolean)
        fun onEnded(token: Long)
        fun onError(token: Long, error: Throwable)
        fun onLoopTransition(token: Long) {}
        /** The track is about [NEAR_END_S] seconds from its end: the next one may be offered with [setNext]. */
        fun onNearEnd(token: Long) {}
        /** Playback moved from [from] into the track offered as [to] without a gap. */
        fun onGaplessAdvance(from: Long, to: Long) {}
    }

    private sealed interface Cmd {
        data class Load(val token: Long, val factory: PcmSourceFactory, val startMs: Long, val play: Boolean, val gain: Float) : Cmd
        data class Gain(val token: Long, val gain: Float) : Cmd
        data class Eq(val profile: com.seemless.loopengine.EqProfile?) : Cmd
        data object Play : Cmd
        data object Pause : Cmd
        data class Seek(val token: Long, val ms: Long) : Cmd
        data class SetLoop(val token: Long, val region: ((Int) -> LoopRegion)?, val enabled: Boolean, val jumpToStart: Boolean, val seekToMs: Long?) : Cmd
        data class Volume(val v: Float) : Cmd
        data object Stop : Cmd
        data object Release : Cmd
        data class Next(val forToken: Long, val token: Long, val factory: PcmSourceFactory, val gain: Float, val mix: MixPlan?, val mixBeatSec: Double) : Cmd
        data object ClearNext : Cmd
    }

    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val commands = LinkedBlockingQueue<Cmd>()
    private val audioManager = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val wakeLock = (app.getSystemService(Context.POWER_SERVICE) as PowerManager)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Seemless:playback").apply { setReferenceCounted(false) }
    private var wakeLockAt = 0L

    @Volatile var listener: Listener? = null

    // ---- state visible to other threads ----
    @Volatile var token: Long = 0; private set
    @Volatile var isPlaying: Boolean = false; private set
    @Volatile var isLoaded: Boolean = false; private set
    @Volatile var ended: Boolean = false; private set
    @Volatile var outputInfo: OutputInfo? = null; private set
    @Volatile var loopActive: Boolean = false; private set
    @Volatile private var lastKnownPositionMs = 0L

    // ---- render-thread state ----
    private var renderer: LoopRenderer? = null
    private var track: AudioTrack? = null
    private var trackRate = 0
    private var trackChannels = 0
    private var sourceChannels = 0
    private var wantPlay = false
    private var volume = 1f
    /** Normalisation gain now and where it is gliding to (render thread). */
    private var gain = 1f
    private var targetGain = 1f
    /** Equalizer (render thread); rebuilt when the output format changes. Null profile = bypass. */
    private var eqProfile: com.seemless.loopengine.EqProfile? = null
    private var eq: com.seemless.loopengine.GraphicEqualizer? = null

    /** Equalizer profile for everything played from now on (null or flat = bypassed, untouched audio). */
    fun setEqualizer(p: com.seemless.loopengine.EqProfile?) = commands.put(Cmd.Eq(p?.takeUnless { it.isFlat }))

    private fun applyEq(frames: Int, ch: Int, rate: Int) {
        val p = eqProfile
        if (p == null) { eq = null; return }
        var e = eq
        if (e == null || e.sampleRate != rate || e.channels != ch) { e = com.seemless.loopengine.GraphicEqualizer(rate, ch).apply { setProfile(p) }; eq = e }
        e.process(buf, frames)
    }

    /** Applies the normalisation gain; no limiter is needed because the gain respects the true peak. */
    private fun applyGain(samples: Int, ch: Int, rate: Int) {
        if (gain == 1f && targetGain == 1f) return
        if (gain == targetGain) { for (i in 0 until samples) buf[i] *= gain; return }
        val dir = if (targetGain > gain) 1f else -1f
        val perFrame = kotlin.math.abs(targetGain - gain) / (0.75f * rate)
        var i = 0
        while (i < samples) {
            for (c in 0 until ch) buf[i + c] *= gain
            gain += dir * perFrame
            if ((dir > 0 && gain >= targetGain) || (dir < 0 && gain <= targetGain)) gain = targetGain
            i += ch
        }
    }
    private var buf = FloatArray(0)
    private var outBuf = FloatArray(0)
    private var released = false
    private var transitionsSeen = 0

    // ---- output-frame → source-frame mapping (guarded by [lock]) ----
    private val lock = Any()
    private val anchors = ArrayDeque<LoopRenderer.Jump>()
    private var outputAtFlush = 0L
    private var sampleRate = 44100
    private var totalFrames = -1L

    private val thread = Thread({ runLoop() }, "SeemlessAudio").apply { start() }

    // ------------------------------------------------------------------ API

    /**
     * Loudness-normalisation gain (linear) for the track identified by [token]. A change while the
     * track plays glides over ~0.75 s, so a measurement that finishes mid-song never jumps.
     */
    fun setGain(token: Long, gain: Float) = commands.put(Cmd.Gain(token, gain))

    /**
     * Gapless: the track that follows the one playing as [forToken]. It is opened now and takes over
     * at the exact last sample of the current one (same sample rate and channel layout only; otherwise
     * the usual end-and-load happens).
     */
    fun setNext(forToken: Long, token: Long, factory: PcmSourceFactory, gain: Float) = commands.put(Cmd.Next(forToken, token, factory, gain, null, 0.5))

    /**
     * Like [setNext], with an AutoMix transition: from the plan's mix-out point the two songs play
     * together (see [MixTransition]); the incoming one becomes the current track at the middle of
     * the overlap. A plan of style NONE, or one whose mix-out point has already passed, is a plain
     * gapless start. [beatSec] is the incoming song's beat length.
     */
    fun setNextMix(forToken: Long, token: Long, factory: PcmSourceFactory, gain: Float, plan: MixPlan, beatSec: Double) =
        commands.put(Cmd.Next(forToken, token, factory, gain, plan, beatSec))

    /** True while two songs are being mixed. */
    @Volatile var mixing: Boolean = false; private set
    fun clearNext() = commands.put(Cmd.ClearNext)

    /** Tests only: receives every block of samples exactly as it goes to the AudioTrack (render thread). */
    @androidx.annotation.VisibleForTesting
    @Volatile var tap: ((FloatArray, Int) -> Unit)? = null

    /** Visualizer: band levels are computed only while this is on. */
    @Volatile var visualize: Boolean = false
    @Volatile private var spectrum: com.seemless.loopengine.SpectrumAnalyzer? = null
    /** Current band levels (0..1), or null when nothing has been analysed. */
    fun spectrumLevels(): FloatArray? = spectrum?.levels()
    fun waveform(points: Int = 128): FloatArray? = spectrum?.waveform(points)

    private class Pending(val token: Long, val renderer: LoopRenderer, val gain: Float, var mix: MixPlan?, val beatSec: Double)
    private var next: Pending? = null

    /** An AutoMix transition in progress; [swapped] once the incoming song is the current track. */
    private class Mixing(val a: LoopRenderer, val b: Pending, val tr: MixTransition, val boundaryOut: Long) { var swapped = false }
    private var mix: Mixing? = null
    private var nearEndSent = false

    fun load(token: Long, factory: PcmSourceFactory, startMs: Long, play: Boolean, gain: Float = 1f) {
        this.token = token
        isLoaded = false
        ended = false
        commands.removeIf { it !is Cmd.Eq } // a pending equalizer change still applies to the new track
        commands.put(Cmd.Load(token, factory, startMs, play, gain))
    }

    fun play() = commands.put(Cmd.Play)
    fun pause() = commands.put(Cmd.Pause)
    fun seekTo(token: Long, ms: Long) {
        lastKnownPositionMs = ms
        commands.put(Cmd.Seek(token, ms))
    }

    /**
     * Applies a loop to the track identified by [token]; ignored if another track is loaded.
     * [region] receives the decoder's sample rate and returns the region in that rate's frames.
     */
    fun setLoop(token: Long, region: ((Int) -> LoopRegion)?, enabled: Boolean, jumpToStart: Boolean = false, seekToMs: Long? = null) =
        commands.put(Cmd.SetLoop(token, region, enabled, jumpToStart, seekToMs))

    fun setVolume(v: Float) = commands.put(Cmd.Volume(v))
    fun stop() { commands.clear(); commands.put(Cmd.Stop) }
    fun release() { commands.clear(); commands.put(Cmd.Release) }

    /** Current playback position of the audible output, in source milliseconds. */
    fun positionMs(): Long {
        synchronized(lock) {
            val t = track ?: return lastKnownPositionMs
            if (!isLoaded) return lastKnownPositionMs
            val head = runCatching { t.playbackHeadPosition.toLong() and 0xffffffffL }.getOrElse { return lastKnownPositionMs }
            val played = outputAtFlush + head
            var anchor: LoopRenderer.Jump? = null
            for (a in anchors) if (a.outputFrame <= played) anchor = a else break
            val a = anchor ?: return lastKnownPositionMs
            var src = a.sourceFrame + (played - a.outputFrame)
            if (totalFrames > 0) src = src.coerceIn(0, totalFrames)
            val ms = src * 1000 / sampleRate
            lastKnownPositionMs = ms
            return ms
        }
    }

    // ------------------------------------------------------------------ render thread

    private fun runLoop() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
        while (!released) {
            val rendering = renderer != null && wantPlay && !ended && isLoaded
            val cmd = if (rendering) commands.poll() else runCatching { commands.take() }.getOrNull()
            if (cmd != null) {
                try { handle(cmd) } catch (t: Throwable) { fail(t) }
                continue
            }
            if (!rendering) continue
            try { renderChunk() } catch (t: Throwable) { fail(t) }
        }
    }

    private fun fail(t: Throwable) {
        Log.e(TAG, "Playback error", t)
        val tok = token
        closeRenderer()
        isLoaded = false
        setPlaying(false)
        wantPlay = false
        main.post { listener?.onError(tok, t) }
    }

    private fun handle(cmd: Cmd) {
        when (cmd) {
            is Cmd.Load -> {
                closeRenderer()
                ended = false
                val r = LoopRenderer(cmd.factory)
                // a new track starts at its own gain at once (the previous track has ended or was left)
                gain = cmd.gain; targetGain = cmd.gain
                renderer = r
                transitionsSeen = 0
                sourceChannels = r.channels
                ensureTrack(r.sampleRate, if (r.channels > 2) 2 else r.channels)
                track?.let { it.pause(); it.flush() }
                val startFrame = cmd.startMs * r.sampleRate / 1000
                synchronized(lock) {
                    sampleRate = r.sampleRate
                    totalFrames = r.totalFrames
                    anchors.clear()
                    outputAtFlush = r.renderedFrames
                    if (startFrame > 0) r.seekTo(startFrame)
                    anchors.addAll(r.drainJumps())
                    if (anchors.isEmpty()) anchors.addLast(LoopRenderer.Jump(0, 0))
                }
                lastKnownPositionMs = cmd.startMs
                isLoaded = true
                loopActive = false
                wantPlay = cmd.play
                if (wantPlay) startTrack()
            }
            Cmd.Play -> {
                if (!isLoaded || ended) return
                wantPlay = true
                startTrack()
            }
            Cmd.Pause -> {
                wantPlay = false
                track?.pause()
                setPlaying(false)
            }
            is Cmd.Seek -> if (cmd.token == token && isLoaded) seekInternal(cmd.ms * sampleRate / 1000)
            is Cmd.SetLoop -> {
                val r = renderer ?: return
                if (cmd.token != token) return
                val region = cmd.region?.invoke(r.sampleRate)
                r.setLoop(region, cmd.enabled)
                loopActive = r.loopEnabled
                mix?.let { if (!it.swapped && r.loopEnabled) cancelMix(it) }
                when {
                    cmd.seekToMs != null -> seekInternal(cmd.seekToMs * sampleRate / 1000)
                    // never jump while a mix is still blending the previous song out
                    cmd.jumpToStart && mix == null && region != null && r.loopEnabled && r.sourcePosition < region.startFrame -> seekInternal(region.startFrame)
                }
                if (ended && r.loopEnabled) ended = false
            }
            is Cmd.Volume -> { volume = cmd.v; track?.setVolume(cmd.v) }
            is Cmd.Gain -> if (cmd.token == token) targetGain = cmd.gain
            is Cmd.Eq -> { eqProfile = cmd.profile; eq?.setProfile(cmd.profile); if (cmd.profile == null) eq = null }
            is Cmd.Next -> {
                val r = renderer
                if (r == null || cmd.forToken != token) return
                // already mixing into the next song: it can no longer be replaced
                if (mix?.swapped == false) return
                dropNext()
                val n = runCatching { LoopRenderer(cmd.factory) }.getOrNull() ?: return
                if (n.sampleRate != r.sampleRate || minOf(n.channels, 2) != minOf(r.channels, 2) || (n.channels > 2) != (r.channels > 2)) { n.close(); return }
                next = Pending(cmd.token, n, cmd.gain, cmd.mix?.takeIf { it.style != MixStyle.NONE && n.channels == r.channels }, cmd.mixBeatSec)
            }
            Cmd.ClearNext -> {
                // what follows changed while mixing into it: the outgoing song plays on alone
                mix?.let { if (!it.swapped) cancelMix(it) }
                dropNext(); nearEndSent = false
            }
            Cmd.Stop -> {
                wantPlay = false
                closeRenderer()
                isLoaded = false
                track?.let { it.pause(); it.flush() }
                setPlaying(false)
            }
            Cmd.Release -> {
                closeRenderer()
                track?.release()
                track = null
                setPlaying(false)
                released = true
            }
        }
    }

    private fun seekInternal(frame: Long) {
        mix?.let { cancelMix(it) }
        val r = renderer ?: return
        val t = track ?: return
        t.pause()
        t.flush()
        synchronized(lock) {
            r.seekTo(frame)
            outputAtFlush = r.renderedFrames
            anchors.clear()
            anchors.addAll(r.drainJumps())
        }
        ended = false
        if (wantPlay) startTrack()
    }

    private fun startTrack() {
        val t = track ?: return
        if (t.playState != AudioTrack.PLAYSTATE_PLAYING) t.play()
        setPlaying(true)
    }

    private fun renderChunk() {
        val r = renderer ?: return
        val t = track ?: return
        if (t.playState != AudioTrack.PLAYSTATE_PLAYING) startTrack()
        mix?.let { renderMix(it, t); return }
        var frames = CHUNK_FRAMES
        if (buf.size < frames * r.channels) buf = FloatArray(frames * r.channels)
        // AutoMix: render exactly up to the mix-out point, then hand over to the transition
        val nxMix = next?.takeIf { !r.loopEnabled }
        val plan = nxMix?.mix
        if (nxMix != null && plan != null) {
            val outStart = (plan.outStartSec * r.sampleRate).toLong()
            val pos = r.sourcePosition
            when {
                pos > outStart + r.sampleRate / 20 -> nxMix.mix = null // past it (after a seek): plain gapless start
                pos >= outStart -> { startMix(r, nxMix, plan); renderMix(mix!!, t); return }
                else -> frames = minOf(frames.toLong(), outStart - pos).toInt()
            }
        }
        val n = r.render(buf, frames)
        val jumps = r.drainJumps()
        if (jumps.isNotEmpty()) synchronized(lock) {
            anchors.addAll(jumps)
            while (anchors.size > 32) anchors.removeFirst()
        }
        if (r.transitionsCompleted > transitionsSeen) {
            transitionsSeen = r.transitionsCompleted
            val tok = token
            main.post { listener?.onLoopTransition(tok) }
        }
        if (n > 0) {
            applyGain(n * r.channels, r.channels, r.sampleRate); applyEq(n, r.channels, r.sampleRate)
            if (visualize) {
                val sp = spectrum?.takeIf { it.sampleRate == r.sampleRate } ?: com.seemless.loopengine.SpectrumAnalyzer(r.sampleRate).also { spectrum = it }
                sp.feed(buf, n, r.channels)
            }
            write(t, n, r.channels)
        }
        refreshWakeLock()
        if (!nearEndSent && !r.loopEnabled && r.totalFrames > 0 && r.totalFrames - r.sourcePosition < r.sampleRate.toLong() * NEAR_END_S) {
            nearEndSent = true
            val tok = token
            main.post { listener?.onNearEnd(tok) }
        }
        if (n < frames) {
            val nx = next
            if (nx != null && !r.loopEnabled) swapTo(r, nx) else drainAndEnd(t)
        }
    }

    /** Continues straight into the pre-opened next track: the AudioTrack is never stopped or flushed. */
    private fun swapTo(old: LoopRenderer, nx: Pending) {
        val from = token
        next = null
        nearEndSent = false
        synchronized(lock) {
            // frames written to the AudioTrack (since its last flush) before the new track's first frame
            val boundary = old.renderedFrames - outputAtFlush
            old.close()
            renderer = nx.renderer
            token = nx.token
            totalFrames = nx.renderer.totalFrames
            outputAtFlush = nx.renderer.renderedFrames - boundary
            anchors.clear()
            anchors.addAll(nx.renderer.drainJumps())
            if (anchors.isEmpty()) anchors.addLast(LoopRenderer.Jump(0, 0))
            lastKnownPositionMs = 0
        }
        gain = nx.gain; targetGain = nx.gain
        transitionsSeen = 0
        sourceChannels = nx.renderer.channels
        loopActive = false
        main.post { listener?.onGaplessAdvance(from, nx.token) }
    }

    private fun startMix(a: LoopRenderer, nx: Pending, plan: MixPlan) {
        val b = nx.renderer
        val inStart = (plan.inStartSec * b.sampleRate).toLong().coerceIn(0, maxOf(0L, b.totalFrames - 1))
        if (inStart > 0) b.seekTo(inStart)
        b.drainJumps()
        a.drainJumps()
        next = null
        nearEndSent = true
        val boundaryOut = synchronized(lock) {
            // during the mix the outgoing song's position advances with the output (its small tempo
            // change is not shown); the incoming song takes over the position at the middle
            anchors.addLast(LoopRenderer.Jump(a.renderedFrames, a.sourcePosition))
            while (anchors.size > 32) anchors.removeFirst()
            a.renderedFrames - outputAtFlush
        }
        val tr = MixTransition({ d, k -> a.render(d, k) }, { d, k -> b.render(d, k) }, a.channels, a.sampleRate, plan, targetGain, nx.gain, nx.beatSec)
        mix = Mixing(a, nx, tr, boundaryOut)
        mixing = true
    }

    private fun renderMix(m: Mixing, t: AudioTrack) {
        val ch = m.a.channels
        if (buf.size < CHUNK_FRAMES * ch) buf = FloatArray(CHUNK_FRAMES * ch)
        val n = m.tr.render(buf, CHUNK_FRAMES)
        m.a.drainJumps()
        val bj = m.b.renderer.drainJumps()
        if (m.swapped && bj.isNotEmpty()) synchronized(lock) {
            anchors.addAll(bj)
            while (anchors.size > 32) anchors.removeFirst()
        }
        if (!m.swapped && m.tr.done >= m.tr.totalFrames / 2) swapMix(m)
        if (n > 0) {
            applyEq(n, ch, m.a.sampleRate)
            if (visualize) {
                val sp = spectrum?.takeIf { it.sampleRate == m.a.sampleRate } ?: com.seemless.loopengine.SpectrumAnalyzer(m.a.sampleRate).also { spectrum = it }
                sp.feed(buf, n, ch)
            }
            write(t, n, ch)
        }
        refreshWakeLock()
        if (m.tr.finished || n == 0) {
            if (!m.swapped) swapMix(m)
            m.a.close()
            mix = null
            mixing = false
        }
    }

    /** The incoming song becomes the current track (position, token, loop control, gain after the mix). */
    private fun swapMix(m: Mixing) {
        val from = token
        val b = m.b.renderer
        synchronized(lock) {
            val written = m.boundaryOut + m.tr.done
            renderer = b
            token = m.b.token
            totalFrames = b.totalFrames
            outputAtFlush = b.renderedFrames - written
            anchors.clear()
            anchors.addLast(LoopRenderer.Jump(b.renderedFrames, b.sourcePosition))
            lastKnownPositionMs = b.sourcePosition * 1000 / b.sampleRate
        }
        m.swapped = true
        gain = m.b.gain; targetGain = m.b.gain
        transitionsSeen = 0
        sourceChannels = b.channels
        loopActive = false
        nearEndSent = false
        main.post { listener?.onGaplessAdvance(from, m.b.token) }
    }

    /** Stops a mix early: before the middle the outgoing song plays on alone, after it the incoming one. */
    private fun cancelMix(m: Mixing) {
        mix = null
        mixing = false
        if (m.swapped) { m.a.close(); return }
        m.b.renderer.close()
        val a = m.a
        synchronized(lock) {
            outputAtFlush = a.renderedFrames - (m.boundaryOut + m.tr.done)
            anchors.addLast(LoopRenderer.Jump(a.renderedFrames, a.sourcePosition))
            while (anchors.size > 32) anchors.removeFirst()
        }
        nearEndSent = false
    }

    private fun dropNext() {
        next?.renderer?.close()
        next = null
    }

    private fun write(t: AudioTrack, frames: Int, ch: Int) {
        val data: FloatArray
        val count: Int
        if (ch <= 2) { data = buf; count = frames * ch }
        else {
            if (outBuf.size < frames * 2) outBuf = FloatArray(frames * 2)
            downmix(buf, ch, outBuf, frames)
            data = outBuf; count = frames * 2
        }
        tap?.invoke(data, count)
        if (trackIsFloat) {
            var off = 0
            while (off < count) {
                val w = t.write(data, off, count - off, AudioTrack.WRITE_BLOCKING)
                if (w < 0) throw IllegalStateException("AudioTrack write failed: $w")
                if (w == 0 && t.playState != AudioTrack.PLAYSTATE_PLAYING) break
                off += w
            }
        } else {
            if (shortBuf.size < count) shortBuf = ShortArray(count)
            for (i in 0 until count) shortBuf[i] = (data[i].coerceIn(-1f, 1f) * 32767f).toInt().toShort()
            var off = 0
            while (off < count) {
                val w = t.write(shortBuf, off, count - off)
                if (w < 0) throw IllegalStateException("AudioTrack write failed: $w")
                if (w == 0 && t.playState != AudioTrack.PLAYSTATE_PLAYING) break
                off += w
            }
        }
    }

    private var trackIsFloat = true
    private var shortBuf = ShortArray(0)

    /** 5.1 → stereo (ITU-style coefficients); other layouts average even/odd channels. */
    private fun downmix(src: FloatArray, ch: Int, dst: FloatArray, frames: Int) {
        for (f in 0 until frames) {
            val b = f * ch
            if (ch == 6) {
                val c = src[b + 2] * 0.707f
                dst[f * 2] = (src[b] + c + src[b + 4] * 0.707f) / 2.414f
                dst[f * 2 + 1] = (src[b + 1] + c + src[b + 5] * 0.707f) / 2.414f
            } else {
                var l = 0f; var rr = 0f; var nl = 0; var nr = 0
                for (c in 0 until ch) if (c % 2 == 0) { l += src[b + c]; nl++ } else { rr += src[b + c]; nr++ }
                dst[f * 2] = l / max(1, nl); dst[f * 2 + 1] = rr / max(1, nr)
            }
        }
    }

    /** End of the track: let the AudioTrack play out what was written, staying responsive to commands. */
    private fun drainAndEnd(t: AudioTrack) {
        t.stop() // plays remaining data, then stops
        val deadline = SystemClock.elapsedRealtime() + 3000
        while (t.playState == AudioTrack.PLAYSTATE_PLAYING && SystemClock.elapsedRealtime() < deadline) {
            val cmd = commands.poll(20, java.util.concurrent.TimeUnit.MILLISECONDS)
            if (cmd != null) {
                // a command (seek, load, pause, loop enable) interrupts the ending
                handle(cmd)
                return
            }
        }
        ended = true
        setPlaying(false)
        val tok = token
        main.post { listener?.onEnded(tok) }
    }

    private fun ensureTrack(rate: Int, channels: Int) {
        if (track != null && trackRate == rate && trackChannels == channels) return
        track?.release()
        track = null
        val mask = if (channels == 1) AudioFormat.CHANNEL_OUT_MONO else AudioFormat.CHANNEL_OUT_STEREO
        val attrs = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build()
        var created: AudioTrack? = null
        for (enc in intArrayOf(AudioFormat.ENCODING_PCM_FLOAT, AudioFormat.ENCODING_PCM_16BIT)) {
            val minBuf = AudioTrack.getMinBufferSize(rate, mask, enc)
            if (minBuf <= 0) continue
            val bytesPerFrame = channels * (if (enc == AudioFormat.ENCODING_PCM_FLOAT) 4 else 2)
            val size = max(minBuf * 2, rate * bytesPerFrame * BUFFER_MS / 1000)
            created = runCatching {
                AudioTrack.Builder()
                    .setAudioAttributes(attrs)
                    .setAudioFormat(AudioFormat.Builder().setEncoding(enc).setSampleRate(rate).setChannelMask(mask).build())
                    .setBufferSizeInBytes(size)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_POWER_SAVING)
                    .build()
            }.getOrNull()?.takeIf { it.state == AudioTrack.STATE_INITIALIZED }
            if (created != null) { trackIsFloat = enc == AudioFormat.ENCODING_PCM_FLOAT; break }
        }
        val t = created ?: throw IllegalStateException("This device cannot output $rate Hz audio")
        t.setVolume(volume)
        track = t
        trackRate = rate
        trackChannels = channels
        updateOutputInfo()
    }

    private fun updateOutputInfo() {
        val t = track ?: return
        val device: AudioDeviceInfo? = t.routedDevice
        val mixer = audioManager.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)?.toIntOrNull()
        outputInfo = OutputInfo(
            decoded = renderer?.decodedFormat.orEmpty(),
            sampleRate = t.sampleRate,
            channels = t.channelCount,
            sourceChannels = sourceChannels,
            encoding = if (trackIsFloat) "32-bit float PCM" else "16-bit PCM",
            bufferMs = (t.bufferSizeInFrames * 1000L / max(1, t.sampleRate)).toInt(),
            mixerSampleRate = mixer,
            deviceName = device?.productName?.toString(),
            deviceType = device?.let { deviceTypeName(it.type) },
            deviceSampleRates = device?.sampleRates?.toList() ?: emptyList(),
            underruns = t.underrunCount,
        )
    }

    /** Refreshes output details (route and underrun count); safe to call from any thread. */
    fun refreshOutputInfo(): OutputInfo? { runCatching { updateOutputInfo() }; return outputInfo }

    private fun deviceTypeName(type: Int) = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Phone speaker"
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Wired headphones"
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "Bluetooth (A2DP)"
        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET -> "USB audio"
        AudioDeviceInfo.TYPE_HDMI -> "HDMI"
        else -> "Other ($type)"
    }

    private fun closeRenderer() {
        mix?.let { if (it.swapped) it.a.close() else it.b.renderer.close() }
        mix = null
        mixing = false
        dropNext()
        nearEndSent = false
        renderer?.close()
        renderer = null
        loopActive = false
    }

    private fun setPlaying(p: Boolean) {
        if (p) refreshWakeLock() else if (wakeLock.isHeld) wakeLock.release()
        if (isPlaying == p) return
        isPlaying = p
        main.post { listener?.onPlayingChanged(p) }
    }

    private fun refreshWakeLock() {
        val now = SystemClock.elapsedRealtime()
        if (!wakeLock.isHeld || now - wakeLockAt > 5 * 60_000) {
            wakeLock.acquire(10 * 60_000L)
            wakeLockAt = now
        }
    }

    companion object {
        private const val TAG = "SeemlessAudio"
        const val CHUNK_FRAMES = 2048
        const val BUFFER_MS = 350
        const val NEAR_END_S = 8
    }
}
