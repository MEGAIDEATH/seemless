package com.seemless.loopengine

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * A straight beat grid fitted to an onset envelope by searching period and phase together
 * (a comb filter over the envelope). Robust to stray onsets, because every beat contributes
 * a little and no single onset decides where a beat is.
 *
 * Positions are in hops of the envelope.
 */
class CombGrid private constructor(
    val periodHops: Double,
    val phaseHops: Double,
    /** Mean envelope on the grid divided by the mean envelope (1 = no relation to the beat). */
    val contrast: Double,
    /** Contrast of the half-period shifted grid; close to [contrast] means beats vs off-beats are ambiguous. */
    val offbeatContrast: Double,
    private val env: FloatArray,
    private val strongThreshold: Double,
) {
    val bpm: Double get() = 0.0
    val reliable: Boolean get() = contrast >= MIN_CONTRAST
    val confidence: Double get() = ((contrast - 1.0) / 1.6).coerceIn(0.0, 1.0)

    /** True when the envelope at hop [h] holds a clear onset (used to pick beats worth refining). */
    fun strongAt(h: Double): Boolean {
        val i = h.roundToInt()
        if (i < 0 || i >= env.size) return false
        var m = env[i]
        if (i > 0) m = max(m, env[i - 1])
        if (i + 1 < env.size) m = max(m, env[i + 1])
        return m >= strongThreshold
    }

    companion object {
        const val MIN_CONTRAST = 1.75
        private const val MIN_BPM = 55.0
        private const val MAX_BPM = 200.0

        /**
         * Fits a grid to `onset[from until to]`. [hint] is a period (hops) from a beat tracker,
         * if one is available. Returns null when the stretch is too short or has no onsets.
         */
        fun fit(onset: FloatArray, from: Int, to: Int, hopSeconds: Double, hint: Double?): CombGrid? {
            val n = to - from
            if (n < 64) return null
            // local-mean removed, half-wave rectified envelope (the same normalisation the beat tracker uses)
            val win = max(1, (1.0 / hopSeconds).roundToInt())
            val prefix = DoubleArray(n + 1)
            for (i in 0 until n) prefix[i + 1] = prefix[i] + onset[from + i]
            val env = FloatArray(onset.size)
            var mean = 0.0
            for (i in 0 until n) {
                val a = max(0, i - win); val b = min(n, i + win + 1)
                val v = max(0.0, onset[from + i] - (prefix[b] - prefix[a]) / (b - a))
                env[from + i] = v.toFloat()
                mean += v
            }
            mean /= n
            if (mean <= 1e-9) return null

            val minP = 60.0 / MAX_BPM / hopSeconds
            val maxP = 60.0 / MIN_BPM / hopSeconds
            val bases = LinkedHashSet<Double>()
            fun addBase(p: Double) { if (p in minP..maxP) bases += p }
            hint?.let { addBase(it); addBase(it / 2); addBase(it * 2); addBase(it * 2 / 3); addBase(it * 3 / 2) }
            for (p in acfPeaks(env, from, to, minP, maxP)) { addBase(p); addBase(p / 2); addBase(p * 2) }
            if (bases.isEmpty()) return null

            var bestP = 0.0; var bestPhase = 0.0; var bestScore = -1.0
            val scored = ArrayList<Triple<Double, Double, Double>>()
            for (base in bases) {
                var s = -0.03
                var localBest = Triple(0.0, 0.0, -1.0)
                while (s <= 0.0301) {
                    val p = base * (1 + s)
                    val (ph, sc) = bestPhase(env, from, to, p)
                    if (sc > localBest.third) localBest = Triple(p, ph, sc)
                    s += 0.0015
                }
                scored += localBest
                if (localBest.third > bestScore) { bestScore = localBest.third; bestP = localBest.first; bestPhase = localBest.second }
            }
            // Octave choice: a faster pulse that explains the onsets almost as well is the beat (a slow
            // grid scores well on any music whose beat it subdivides). Prefer tempos in 75-180 BPM.
            fun bpmOf(p: Double) = 60.0 / (p * hopSeconds)
            fun prior(p: Double): Double { val o = ln(bpmOf(p) / 120.0) / ln(2.0); return 1.0 - 0.12 * o * o }
            var choice = scored.maxByOrNull { it.third * prior(it.first) }!!
            for (c in scored) {
                if (c.first < choice.first * 0.6 && c.first > choice.first * 0.4 && c.third >= choice.third * 0.85 && bpmOf(c.first) <= 180) choice = c
            }
            bestP = choice.first; bestPhase = choice.second; bestScore = choice.third
            // If the points halfway between the chosen beats also carry clear onsets, those are beats
            // too (kick on 1 and 3 with snare on 2 and 4 makes the half-tempo grid score highest).
            while (bpmOf(bestP / 2) <= 180) {
                val mid = combMean(env, from, to, bestP, (bestPhase + bestP / 2) % bestP) / mean
                if (mid < 1.35) break
                bestP /= 2
                bestPhase %= bestP
                bestScore = combMean(env, from, to, bestP, bestPhase)
            }
            val off = combMean(env, from, to, bestP, (bestPhase + bestP / 2) % bestP)
            val strong = mean * 2.0
            return CombGrid(bestP, bestPhase + from.toDouble(), bestScore / mean, off / mean, env, strong).also {
                // phase is relative to `from` inside bestPhase(); make it absolute
            }
        }

        private fun bestPhase(env: FloatArray, from: Int, to: Int, p: Double): Pair<Double, Double> {
            var best = -1.0; var arg = 0.0
            var ph = 0.0
            while (ph < p) {
                val v = combMean(env, from, to, p, ph)
                if (v > best) { best = v; arg = ph }
                ph += 0.25
            }
            // refine around the best phase
            var f = arg - 0.25
            while (f <= arg + 0.25) {
                val v = combMean(env, from, to, p, (f + p) % p)
                if (v > best) { best = v; arg = (f + p) % p }
                f += 0.05
            }
            return arg to best
        }

        /** Mean of the envelope (linear interpolation, ±1 hop max) at from + phase + k·p. */
        private fun combMean(env: FloatArray, from: Int, to: Int, p: Double, phase: Double): Double {
            var sum = 0.0; var cnt = 0
            var x = from + phase
            while (x < to - 1) {
                val i = floor(x).toInt(); val fr = x - i
                val v = env[i] * (1 - fr) + env[i + 1] * fr
                // tolerate small timing deviations: take the max of the interpolated value and its neighbours, discounted
                val nb = max(if (i > from) env[i - 1].toDouble() else 0.0, if (i + 2 < to) env[i + 2].toDouble() else 0.0) * 0.5
                sum += max(v.toDouble(), nb)
                cnt++
                x += p
            }
            return if (cnt == 0) 0.0 else sum / cnt
        }

        /** The strongest autocorrelation lags of the envelope (fractional, by parabolic interpolation). */
        private fun acfPeaks(env: FloatArray, from: Int, to: Int, minP: Double, maxP: Double): List<Double> {
            val n = to - from
            val lo = max(2, floor(minP).toInt()); val hi = min(n / 3, maxP.toInt() + 1)
            if (hi <= lo + 2) return emptyList()
            val acf = DoubleArray(hi + 2)
            for (lag in lo - 1..hi + 1) {
                var s = 0.0
                for (i in from until to - lag) s += env[i] * env[i + lag]
                acf[lag] = s / (n - lag)
            }
            val peaks = ArrayList<Pair<Double, Double>>()
            for (lag in lo..hi) {
                if (acf[lag] > acf[lag - 1] && acf[lag] >= acf[lag + 1]) {
                    val y0 = acf[lag - 1]; val y1 = acf[lag]; val y2 = acf[lag + 1]
                    val d = y0 - 2 * y1 + y2
                    val fr = if (abs(d) > 1e-12) (0.5 * (y0 - y2) / d).coerceIn(-0.5, 0.5) else 0.0
                    peaks += (lag + fr) to y1
                }
            }
            return peaks.sortedByDescending { it.second }.take(4).map { it.first }
        }

        @Suppress("unused")
        private fun sd(a: DoubleArray): Double { val m = a.average(); return sqrt(a.sumOf { (it - m) * (it - m) } / a.size) }
    }
}
