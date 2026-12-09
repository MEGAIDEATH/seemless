package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin
import kotlin.random.Random

/**
 * Builds test songs from named parts (intro, verse, chorus, bridge…) so loop detection can be checked
 * against a known structure. A part's content depends only on the part itself, so a repeated part is
 * the same music again (hi-hats get fresh noise every time, as in a real recording).
 */
object SongBuilder {
    const val SR = 44100

    data class Part(
        val name: String,
        val bars: Int,
        /** Root MIDI note per bar (cycled). */
        val roots: IntArray,
        val minor: BooleanArray = BooleanArray(roots.size),
        val melodySeed: Int = 0,
        val drums: Boolean = true,
        val bass: Boolean = true,
        val pad: Boolean = true,
        val melody: Boolean = true,
        val gain: Double = 1.0,
        /** Fade to silence over the part. */
        val fadeOut: Boolean = false,
        val transpose: Int = 0,
        /** Overrides the song tempo for this part. */
        val bpm: Double? = null,
    )

    class Built(val samples: FloatArray, val channels: Int, val starts: List<Pair<String, Double>>, val seconds: Double, val soundEndSec: Double) {
        fun start(name: String, occurrence: Int = 0) = starts.filter { it.first == name }[occurrence].second
    }

    private fun hz(m: Double) = 440.0 * 2.0.pow((m - 69) / 12)
    private val major = intArrayOf(0, 2, 4, 5, 7, 9, 11)

    fun build(bpm: Double, parts: List<Part>, leadingSilenceSec: Double = 0.0, trailingSilenceSec: Double = 0.0, hatSeed: Int = 5): Built {
        var soundSec = leadingSilenceSec
        for (p in parts) soundSec += p.bars * 4 * 60.0 / (p.bpm ?: bpm)
        val total = soundSec + trailingSilenceSec
        val n = (total * SR).toInt()
        val l = FloatArray(n); val r = FloatArray(n)
        val hats = Random(hatSeed)
        val starts = ArrayList<Pair<String, Double>>()
        var t = leadingSilenceSec
        for (p in parts) {
            starts += p.name to t
            val beat = 60.0 / (p.bpm ?: bpm)
            val bar = beat * 4
            val partStart = (t * SR).toInt()
            val partLen = (p.bars * bar * SR).toInt()
            val pl = FloatArray(partLen); val pr = FloatArray(partLen)
            fun padd(i: Int, v: Double, pan: Double) { if (i in 0 until partLen) { pl[i] += (v * (1 - pan)).toFloat(); pr[i] += (v * (1 + pan)).toFloat() } }
            for (bi in 0 until p.bars) {
                val ci = bi % p.roots.size
                val root = (p.roots[ci] + p.transpose).toDouble()
                val third = root + if (p.minor[ci]) 3 else 4
                val fifth = root + 7
                val bs = (bi * bar * SR).toInt()
                val bl = (bar * SR).toInt()
                if (p.pad) for (k in 0 until bl) {
                    val tt = (bs + k).toDouble() / SR
                    val ramp = minOf(1.0, k / (0.01 * SR), (bl - k) / (0.01 * SR))
                    padd(bs + k, (sin(2 * PI * hz(root) * tt) + 0.8 * sin(2 * PI * hz(third) * tt) + 0.7 * sin(2 * PI * hz(fifth) * tt)) * 0.05 * ramp, -0.2)
                }
                val mel = Random(p.melodySeed * 1000 + bi)
                for (b in 0 until 4) {
                    val s = bs + (b * beat * SR).toInt()
                    if (p.bass) for (k in 0 until (beat * SR).toInt()) {
                        val tt = k.toDouble() / SR
                        padd(s + k, sin(2 * PI * hz(root - 24) * tt) * 0.25 * exp(-tt * 6) * minOf(1.0, k / 44.0), 0.1)
                    }
                    if (p.drums) {
                        if (b == 0 || b == 2) {
                            var ph = 0.0
                            for (k in 0 until (0.2 * SR).toInt()) { val tt = k.toDouble() / SR; ph += 2 * PI * (50 + 70 * exp(-tt * 30)) / SR; padd(s + k, sin(ph) * 0.5 * exp(-tt * 18), 0.0) }
                        } else {
                            val sn = Random(1000 + b)
                            for (k in 0 until (0.15 * SR).toInt()) { val tt = k.toDouble() / SR; padd(s + k, (sn.nextDouble() * 2 - 1) * 0.25 * exp(-tt * 25) + sin(2 * PI * 190 * tt) * 0.1 * exp(-tt * 30), 0.0) }
                        }
                        for (h in 0 until 2) {
                            val hs = s + (h * beat / 2 * SR).toInt(); var prev = 0.0
                            for (k in 0 until (0.04 * SR).toInt()) { val x = hats.nextDouble() * 2 - 1; padd(hs + k, (x - prev) * 0.04 * exp(-k / (0.008 * SR)), 0.3); prev = x }
                        }
                    }
                    if (p.melody) for (h in 0 until 2) {
                        val deg = mel.nextInt(7); val oct = if (mel.nextInt(4) == 0) 12 else 0
                        val note = root + 12 + major[deg] + oct
                        val ms = s + (h * beat / 2 * SR).toInt(); val len = (beat / 2 * SR).toInt()
                        for (k in 0 until len) {
                            val tt = k.toDouble() / SR
                            val env = minOf(1.0, k / 200.0) * exp(-tt * 3) * minOf(1.0, (len - k) / 200.0)
                            padd(ms + k, (sin(2 * PI * hz(note) * tt) + 0.3 * sin(4 * PI * hz(note) * tt)) * 0.07 * env, -0.3)
                        }
                    }
                }
            }
            for (k in 0 until partLen) {
                val g = p.gain * if (p.fadeOut) 1.0 - k.toDouble() / partLen else 1.0
                val i = partStart + k
                if (i < n) { l[i] += (pl[k] * g).toFloat(); r[i] += (pr[k] * g).toFloat() }
            }
            t += p.bars * bar
        }
        val out = FloatArray(n * 2)
        for (i in 0 until n) { out[2 * i] = l[i]; out[2 * i + 1] = r[i] }
        return Built(out, 2, starts, total, soundSec)
    }

    // ---- the test catalogue ----

    private val verse = intArrayOf(60, 57, 53, 55)
    private val verseMinor = booleanArrayOf(false, true, false, false)
    private val chorus = intArrayOf(53, 55, 60, 60, 53, 55, 57, 55)
    private val chorusMinor = booleanArrayOf(false, false, false, false, false, false, true, false)
    private val bridge = intArrayOf(62, 64, 65, 67)
    private val bridgeMinor = booleanArrayOf(true, true, false, false)

    fun intro(bars: Int = 4) = Part("intro", bars, intArrayOf(52), booleanArrayOf(true), drums = false, bass = false, melody = false)
    fun partA(bars: Int = 8) = Part("A", bars, verse, verseMinor, melodySeed = 1)
    fun partB(bars: Int = 8) = Part("B", bars, chorus, chorusMinor, melodySeed = 2)
    fun partC(bars: Int = 8) = Part("C", bars, bridge, bridgeMinor, melodySeed = 3, drums = false)
    fun partD(bars: Int = 8) = Part("D", bars, intArrayOf(57, 53, 60, 55), booleanArrayOf(true, false, false, false), melodySeed = 4)

    /** Game-music form: intro, a long body (A B C), then the body starts again and fades. Loop: A → second A. */
    fun loopForm(trailingSilenceSec: Double = 0.0, quietC: Boolean = false) = build(
        120.0, listOf(intro(), partA(), partB(), partC().let { if (quietC) it.copy(gain = 0.08) else it }, partA(4).copy(fadeOut = true)),
        trailingSilenceSec = trailingSilenceSec,
    )

    /** Pop form where only the chorus and verse repeat, so its best loop covers well under 70 % of the song. */
    fun popShortRepeats() = build(120.0, listOf(intro(), partA(), partB(), partA(), partB(), partC(), partB(), partD(4).copy(fadeOut = true)))

    /** Verse/chorus three times; the outro restarts the verse and fades. Loop: first verse → outro. */
    fun popLongRepeat() = build(126.0, listOf(intro(2), partA(), partB(), partA(), partB(), partA(), partB(), partA(4).copy(fadeOut = true)))

    /** Drums and bass only, the same two-bar groove throughout, after a pad intro. */
    fun percussion() = build(100.0, listOf(intro(2), Part("groove", 24, intArrayOf(45), pad = false, melody = false), Part("groove", 4, intArrayOf(45), pad = false, melody = false, fadeOut = true)))

    /** First half and second half in different tempo and key: nothing long enough repeats. */
    fun incompatibleHalves() = build(100.0, listOf(intro(2), partA(), partB(), partD().copy(transpose = 6, bpm = 140.0), partC().copy(transpose = 6, bpm = 140.0, drums = true)))

    /** Body followed by a long (20 s) fade-out of the restarted body. */
    fun longFade() = build(120.0, listOf(intro(), partA(), partB(), partC(), partD(), partA(10).copy(fadeOut = true)))
}
