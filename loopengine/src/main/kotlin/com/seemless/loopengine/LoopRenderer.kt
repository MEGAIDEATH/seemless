package com.seemless.loopengine

import java.io.Closeable
import kotlin.math.min

/**
 * Produces a continuous PCM stream from a track, repeating a loop region indefinitely with
 * sample-accurate, crossfaded transitions.
 *
 * Design: a *dual-decoder* renderer. The primary source plays forward. Shortly before the loop
 * end B, a second, independent decoder is positioned (sample-accurately) at the matching point
 * before A. Across the crossfade window both are decoded in lock-step and mixed with the
 * correlation-adaptive constant-power curve from [Crossfade]; afterwards the second decoder
 * becomes the primary and the old one is kept as a spare for the next transition. Nothing is
 * ever seeked "in the audible path", so there is no gap, no decoder priming glitch and no click.
 *
 * Behaviour:
 *  - Playback before A (the intro) plays once; the loop engages when B is reached.
 *  - If looping is enabled while the playhead is already past the loop's crossfade start,
 *    a longer musical fade brings playback back to A (it never reaches the physical end).
 *  - Disabling the loop lets playback continue past B to the real end of the track. A transition
 *    already in progress is completed so the exit is always clean.
 *
 * Not thread-safe: call every method from the audio render thread.
 */
class LoopRenderer(private val factory: PcmSourceFactory) : Closeable {

    data class Jump(val outputFrame: Long, val sourceFrame: Long)

    private var primary: PcmSource = factory.open()
    private var spare: PcmSource? = null
    private var incoming: PcmSource? = null
    private var incomingStart = -1L

    val sampleRate: Int = primary.sampleRate
    val channels: Int = primary.channels
    val totalFrames: Long = primary.totalFrames
    val decodedFormat: String get() = primary.decodedFormat

    var region: LoopRegion? = null
        private set
    var loopEnabled: Boolean = false
        private set

    /** Lead time at which the second decoder is positioned ahead of the crossfade. */
    var prepareLeadFrames: Long = sampleRate * 2L

    /** Fade used when the loop is engaged from a position beyond its end. */
    var lateEngageFrames: Int = (sampleRate * 1.5).toInt()

    /** Number of completed B→A transitions since the last seek (diagnostics/tests). */
    var transitionsCompleted: Int = 0
        private set

    private var outputFrames = 0L
    private val pendingJumps = ArrayDeque<Jump>()

    private class Transition(val length: Int, val midSource: Long, val gIn: FloatArray, val gOut: FloatArray) {
        var done = 0
        var jumpRecorded = false
    }

    private var transition: Transition? = null
    private var bufA = FloatArray(4096 * channels)
    private var bufB = FloatArray(4096 * channels)

    /** Source frame of the next frame that [render] will output. */
    val sourcePosition: Long
        get() {
            val t = transition
            return if (t != null && t.done >= t.length / 2) (incoming?.position ?: primary.position) else primary.position
        }

    fun setLoop(region: LoopRegion?, enabled: Boolean) {
        val r = region?.let { clampRegion(it) }
        this.region = r
        this.loopEnabled = enabled && r != null
        // A prepared decoder positioned for an old region is simply re-positioned on next use.
        if (incoming != null && transition == null && (r == null || incomingStart != prepTarget(r))) {
            recycleIncoming()
        }
    }

    fun setLoopEnabled(enabled: Boolean) = setLoop(region, enabled)

    fun seekTo(frame: Long) {
        if (transition != null) {
            transition = null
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
     * requested only when the physical end of the track is reached with looping inactive.
     */
    fun render(dst: FloatArray, frames: Int): Int {
        ensureBuffers(min(frames, 4096))
        var produced = 0
        while (produced < frames) {
            val tr = transition
            if (tr != null) {
                produced += mixTransition(tr, dst, produced, frames - produced)
                continue
            }
            val r = region
            val pos = primary.position
            var limit = frames - produced
            if (r != null && loopEnabled) {
                val (pre, _) = splitCrossfade(r)
                val xfStart = r.endFrame - pre
                when {
                    pos < xfStart -> {
                        val untilXf = xfStart - pos
                        if (untilXf <= prepareLeadFrames && incoming == null) prepareIncoming(prepTarget(r))
                        limit = min(limit.toLong(), untilXf).toInt()
                    }
                    pos == xfStart -> {
                        startTransition(r, late = false)
                        continue
                    }
                    else -> {
                        startTransition(r, late = true)
                        continue
                    }
                }
            }
            val got = readInto(primary, dst, produced, limit)
            if (got <= 0) break // physical end of track
            produced += got
            outputFrames += got
        }
        return produced
    }

    private fun mixTransition(tr: Transition, dst: FloatArray, offset: Int, maxFrames: Int): Int {
        val inc = incoming ?: error("transition without incoming source")
        val n = minOf(maxFrames, tr.length - tr.done, bufA.size / channels)
        val gotOut = readFully(primary, bufA, n)
        val gotIn = readFully(inc, bufB, n)
        for (i in gotOut until n) for (c in 0 until channels) bufA[i * channels + c] = 0f
        for (i in gotIn until n) for (c in 0 until channels) bufB[i * channels + c] = 0f
        for (i in 0 until n) {
            val gi = tr.gIn[tr.done + i]
            val go = tr.gOut[tr.done + i]
            val base = i * channels
            val d = (offset + i) * channels
            for (c in 0 until channels) dst[d + c] = bufA[base + c] * go + bufB[base + c] * gi
        }
        val half = tr.length / 2
        if (!tr.jumpRecorded && tr.done + n > half) {
            pendingJumps.addLast(Jump(outputFrames + (half - tr.done), tr.midSource))
            tr.jumpRecorded = true
        }
        tr.done += n
        outputFrames += n
        if (tr.done >= tr.length) {
            val old = primary
            primary = inc
            incoming = null
            incomingStart = -1
            spare?.close()
            spare = old
            transition = null
            transitionsCompleted++
        }
        return n
    }

    private fun startTransition(r: LoopRegion, late: Boolean) {
        val length: Int
        val target: Long
        val rho: Double
        if (late) {
            length = lateEngageFrames
            target = r.startFrame
            rho = 0.0
            recycleIncoming()
        } else {
            val (pre, post) = splitCrossfade(r)
            length = (pre + post).toInt()
            target = prepTarget(r)
            rho = r.correlation
        }
        if (length <= 0) {
            // zero-length crossfade: sample-exact cut (only when the region leaves no room at all)
            primary.seekTo(r.startFrame)
            pendingJumps.addLast(Jump(outputFrames, r.startFrame))
            transitionsCompleted++
            return
        }
        if (incoming == null || incomingStart != target) prepareIncoming(target)
        val gIn = FloatArray(length)
        val gOut = FloatArray(length)
        Crossfade.gains(length, rho, gIn, gOut)
        transition = Transition(length, target + length / 2, gIn, gOut)
    }

    private fun prepTarget(r: LoopRegion): Long = r.startFrame - splitCrossfade(r).first

    /** Splits the crossfade around the seam, respecting file boundaries. Returns (pre, post). */
    private fun splitCrossfade(r: LoopRegion): Pair<Long, Long> {
        val x = r.crossfadeFrames.toLong()
        val room = if (totalFrames > 0) totalFrames - r.endFrame else x
        var post = min(x / 2, room)
        val pre = min(x - post, r.startFrame)
        if (pre + post < x) post = min(x - pre, room)
        return pre to post
    }

    private fun clampRegion(r: LoopRegion): LoopRegion {
        val end = if (totalFrames > 0) min(r.endFrame, totalFrames) else r.endFrame
        val start = r.startFrame.coerceIn(0, end - 1)
        val maxXf = ((end - start) / 2).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
        return LoopRegion(start, end, min(r.crossfadeFrames, maxXf), r.correlation)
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
        val tmp = if (dst === bufA) bufTmpA() else bufTmpB()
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
    private fun bufTmpA(): FloatArray { if (tmpA.size < bufA.size) tmpA = FloatArray(bufA.size); return tmpA }
    private fun bufTmpB(): FloatArray { if (tmpB.size < bufB.size) tmpB = FloatArray(bufB.size); return tmpB }

    override fun close() {
        primary.close()
        incoming?.close()
        spare?.close()
        incoming = null
        spare = null
    }
}
