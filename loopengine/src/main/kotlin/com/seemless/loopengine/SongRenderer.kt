package com.seemless.loopengine

import java.io.Closeable
import kotlin.math.min

/**
 * Produces a continuous PCM stream that repeats a WHOLE SONG, joining its ending to its own
 * introduction with a [SongTransition].
 *
 * Playback always runs through the song as recorded: from frame 0 (or wherever the user seeks)
 * to the transition point near the end. Shortly before that point a second, independent decoder
 * is positioned sample-accurately at the introduction's entry point. Across the overlap both
 * decoders run in lock-step and are mixed with the transition's gain curve ([TransitionGains],
 * the same curves the analysis measured); afterwards the second decoder simply carries on through
 * the rest of the song and the first is kept as a spare for the next repetition. No seek ever
 * happens in the audible path, so there is no gap, no decoder priming glitch and no click.
 *
 *  - Repeat off: the song plays to its real end and stops.
 *  - Repeat on without a transition: ordinary repeat — at the real end the song restarts at 0.
 *  - Repeat switched on after the transition point (or a seek into the ending): the transition
 *    starts immediately, as long as the remaining audio allows.
 *  - Repeat switched off during a transition: the transition completes (a clean exit) and the
 *    song then plays on to its end.
 *
 * Not thread-safe: call every method from the audio render thread.
 */
class SongRenderer(private val factory: PcmSourceFactory) : Closeable {

    data class Jump(val outputFrame: Long, val sourceFrame: Long)

    private var primary: PcmSource = factory.open()
    private var spare: PcmSource? = null
    private var incoming: PcmSource? = null
    private var incomingStart = -1L

    val sampleRate: Int = primary.sampleRate
    val channels: Int = primary.channels
    val totalFrames: Long = primary.totalFrames
    val decodedFormat: String get() = primary.decodedFormat

    var transition: SongTransition? = null
        private set
    var repeatEnabled: Boolean = false
        private set

    /** Lead time at which the second decoder is positioned ahead of the transition. */
    var prepareLeadFrames: Long = sampleRate * 2L

    /** Number of completed end→beginning transitions since the last seek (diagnostics/tests). */
    var transitionsCompleted: Int = 0
        private set

    private var outputFrames = 0L
    private val pendingJumps = ArrayDeque<Jump>()

    private class Active(val length: Int, val midSource: Long, val gIn: FloatArray, val gOut: FloatArray) {
        var done = 0
        var jumpRecorded = false
    }

    private var active: Active? = null

    /** Silent frames emitted after the file ended, when the transition point lies just beyond it. */
    private var eofPad = 0L
    private var sinceRestart = -1L
    private var bufA = FloatArray(4096 * channels)
    private var bufB = FloatArray(4096 * channels)

    /** Source frame of the next frame that [render] will output. */
    val sourcePosition: Long
        get() {
            val a = active
            return if (a != null && a.done >= a.length / 2) (incoming?.position ?: primary.position) else primary.position
        }

    /** True while the ending and the introduction are being mixed. */
    val inTransition: Boolean get() = active != null

    fun setTransition(t: SongTransition?, enabled: Boolean) {
        val c = t?.let { clamp(it) }
        transition = c
        repeatEnabled = enabled
        if (incoming != null && active == null && (c == null || incomingStart != c.inStartFrame)) recycleIncoming()
    }

    fun setRepeatEnabled(enabled: Boolean) = setTransition(transition, enabled)

    fun seekTo(frame: Long) {
        eofPad = 0
        if (active != null) {
            active = null
            recycleIncoming()
        }
        primary.seekTo(frame.coerceIn(0, if (totalFrames > 0) totalFrames else Long.MAX_VALUE))
        transitionsCompleted = 0
        pendingJumps.addLast(Jump(outputFrames, primary.position))
    }

    /** Discontinuities in the output→source mapping since the last call (for position reporting). */
    fun drainJumps(): List<Jump> {
        if (pendingJumps.isEmpty()) return emptyList()
        val out = pendingJumps.toList()
        pendingJumps.clear()
        return out
    }

    /** Total frames rendered so far. */
    val renderedFrames: Long get() = outputFrames

    /**
     * Renders up to [frames] interleaved frames into [dst]. Returns the number rendered; fewer than
     * requested only when the real end of the song is reached with repeat off.
     */
    fun render(dst: FloatArray, frames: Int): Int {
        ensureBuffers(min(frames, 4096))
        var produced = 0
        while (produced < frames) {
            val a = active
            if (a != null) {
                produced += mix(a, dst, produced, frames - produced)
                continue
            }
            val t = transition
            val pos = primary.position + eofPad
            var limit = frames - produced
            if (t != null && repeatEnabled) {
                when {
                    pos < t.outStartFrame -> {
                        val until = t.outStartFrame - pos
                        if (until <= prepareLeadFrames && incoming == null) prepareIncoming(t.inStartFrame)
                        limit = min(limit.toLong(), until).toInt()
                    }
                    else -> {
                        begin(t, late = pos > t.outStartFrame)
                        eofPad = 0
                        continue
                    }
                }
            }
            val got = readInto(primary, dst, produced, limit)
            if (got <= 0) {
                if (t == null && repeatEnabled) {
                    if (sinceRestart == 0L) break // nothing to play at all
                    // ordinary repeat: start again from the beginning
                    primary.seekTo(0)
                    pendingJumps.addLast(Jump(outputFrames, 0))
                    transitionsCompleted++
                    sinceRestart = 0
                    continue
                }
                if (t != null && repeatEnabled) {
                    val gap = t.outStartFrame - pos
                    if (gap in 1..(sampleRate / 10).toLong()) {
                        // the beat grid puts the transition a moment after the file's last sample:
                        // keep the grid by holding silence until then
                        val n = min(limit.toLong(), gap).toInt()
                        java.util.Arrays.fill(dst, produced * channels, (produced + n) * channels, 0f)
                        produced += n
                        outputFrames += n
                        eofPad += n
                        continue
                    }
                    // reached the real end without a transition (e.g. repeat enabled in the last frames)
                    eofPad = 0
                    swapToIncoming(t, 0)
                    continue
                }
                break
            }
            produced += got
            outputFrames += got
            sinceRestart += got
        }
        return produced
    }

    private fun mix(a: Active, dst: FloatArray, offset: Int, maxFrames: Int): Int {
        val inc = incoming ?: error("transition without the introduction's decoder")
        val n = minOf(maxFrames, a.length - a.done, bufA.size / channels)
        val gotOut = readFully(primary, bufA, n)
        val gotIn = readFully(inc, bufB, n)
        for (i in gotOut until n) for (c in 0 until channels) bufA[i * channels + c] = 0f
        for (i in gotIn until n) for (c in 0 until channels) bufB[i * channels + c] = 0f
        for (i in 0 until n) {
            val gi = a.gIn[a.done + i]
            val go = a.gOut[a.done + i]
            val base = i * channels
            val d = (offset + i) * channels
            for (c in 0 until channels) dst[d + c] = bufA[base + c] * go + bufB[base + c] * gi
        }
        val half = a.length / 2
        if (!a.jumpRecorded && a.done + n > half) {
            pendingJumps.addLast(Jump(outputFrames + (half - a.done), a.midSource))
            a.jumpRecorded = true
        }
        a.done += n
        outputFrames += n
        if (a.done >= a.length) {
            val old = primary
            primary = inc
            incoming = null
            incomingStart = -1
            spare?.close()
            spare = old
            active = null
            transitionsCompleted++
        }
        return n
    }

    private fun begin(t: SongTransition, late: Boolean) {
        val pos = primary.position + eofPad
        var length = t.crossfadeFrames
        var shape = t.shape
        var rho = t.correlation
        if (late) {
            // engaged after the transition point: blend now with whatever ending remains
            val remaining = if (totalFrames > 0) totalFrames - pos else length.toLong()
            length = min(length.toLong(), remaining).toInt().coerceAtLeast(0)
            shape = FadeShape.EQUAL_POWER
            rho = 0.0
        }
        if (incoming == null || incomingStart != t.inStartFrame) prepareIncoming(t.inStartFrame)
        if (length <= 0) {
            swapToIncoming(t, 0)
            return
        }
        val gIn = FloatArray(length)
        val gOut = FloatArray(length)
        TransitionGains.fill(shape, length, rho, sampleRate, gIn, gOut)
        active = Active(length, t.inStartFrame + length / 2, gIn, gOut)
    }

    /** Switches to the prepared introduction without overlap (only when no ending audio is left). */
    private fun swapToIncoming(t: SongTransition, length: Int) {
        if (incoming == null || incomingStart != t.inStartFrame) prepareIncoming(t.inStartFrame)
        val inc = incoming!!
        val old = primary
        primary = inc
        incoming = null
        incomingStart = -1
        spare?.close()
        spare = old
        pendingJumps.addLast(Jump(outputFrames, t.inStartFrame + length))
        transitionsCompleted++
    }

    private fun clamp(t: SongTransition): SongTransition {
        if (totalFrames <= 0) return t
        val out = min(t.outStartFrame, totalFrames + sampleRate / 10)
        val xf = min(t.crossfadeFrames.toLong(), (out - t.inStartFrame - 1).coerceAtLeast(0)).toInt()
        return if (out == t.outStartFrame && xf == t.crossfadeFrames) t else t.copy(outStartFrame = out, crossfadeFrames = xf)
    }

    private fun prepareIncoming(target: Long) {
        val src = incoming ?: spare?.also { spare = null } ?: factory.open()
        src.seekTo(target.coerceAtLeast(0))
        incoming = src
        incomingStart = target
    }

    private fun recycleIncoming() {
        val inc = incoming ?: return
        incoming = null
        incomingStart = -1
        if (spare == null) spare = inc else inc.close()
    }

    private fun ensureBuffers(frames: Int) {
        val need = frames * channels
        if (bufA.size < need) { bufA = FloatArray(need); bufB = FloatArray(need) }
    }

    private fun readInto(src: PcmSource, dst: FloatArray, offsetFrames: Int, frames: Int): Int {
        var total = 0
        while (total < frames) {
            val n = min(frames - total, bufA.size / channels)
            val got = src.read(bufA, n)
            if (got <= 0) break
            System.arraycopy(bufA, 0, dst, (offsetFrames + total) * channels, got * channels)
            total += got
        }
        return total
    }

    private fun readFully(src: PcmSource, dst: FloatArray, frames: Int): Int {
        var total = 0
        val tmp = if (dst === bufA) tmpFor(0) else tmpFor(1)
        while (total < frames) {
            val got = src.read(tmp, frames - total)
            if (got <= 0) break
            System.arraycopy(tmp, 0, dst, total * channels, got * channels)
            total += got
        }
        return total
    }

    private var tmpA = FloatArray(0)
    private var tmpB = FloatArray(0)
    private fun tmpFor(k: Int): FloatArray {
        if (k == 0) { if (tmpA.size < bufA.size) tmpA = FloatArray(bufA.size); return tmpA }
        if (tmpB.size < bufB.size) tmpB = FloatArray(bufB.size); return tmpB
    }

    override fun close() {
        primary.close()
        incoming?.close()
        spare?.close()
        incoming = null
        spare = null
    }
}
