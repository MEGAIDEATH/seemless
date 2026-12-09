package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.tan

/** Integrated loudness and true peak of one track. */
data class LoudnessResult(
    /** Integrated loudness (ITU-R BS.1770-4 / EBU R128), LUFS. -70 or lower means silence. */
    val integratedLufs: Double,
    /** Highest inter-sample peak (4x oversampled), dBTP. */
    val truePeakDb: Double,
    /** Highest sample peak, dBFS. */
    val samplePeakDb: Double,
    val sampleRate: Int,
    val channels: Int,
    val measuredSeconds: Double,
) {
    val isSilent: Boolean get() = integratedLufs <= LoudnessMeter.ABSOLUTE_GATE
}

/** How a track's gain was decided (for display). */
data class GainDecision(val automaticDb: Double, val manualDb: Double, val appliedDb: Double, val peakLimited: Boolean)

/**
 * Playback gain for loudness normalisation. The track is brought to [TARGET_LUFS] (the ReplayGain
 * 2.0 reference, which leaves headroom so quiet masters can be raised without limiting), but never
 * so far that its true peak would exceed [PEAK_CEILING_DB]: no limiter or compressor is used, so a
 * quiet track with high peaks is raised only as far as its peaks allow.
 */
object LoudnessNormalization {
    const val TARGET_LUFS = -18.0
    const val PEAK_CEILING_DB = -1.0
    const val MAX_BOOST_DB = 12.0
    const val MAX_CUT_DB = -24.0
    const val VERSION = 1

    fun gainDb(r: LoudnessResult, targetLufs: Double = TARGET_LUFS): Double = decide(r, targetLufs, 0.0).appliedDb

    /** Choices offered for the target loudness. */
    val TARGETS = listOf(-23.0, -18.0, -16.0, -14.0)
    const val MANUAL_RANGE_DB = 12.0

    /**
     * One fixed gain for the whole track: the automatic correction towards [targetLufs], plus the
     * user's own correction for this track, limited only so the true peak stays under
     * [PEAK_CEILING_DB] (no limiter or compressor; the music's dynamics are untouched).
     */
    fun decide(r: LoudnessResult?, targetLufs: Double, manualDb: Double): GainDecision {
        val auto = if (r == null || r.isSilent) 0.0 else (targetLufs - r.integratedLufs).coerceIn(MAX_CUT_DB, MAX_BOOST_DB)
        val wanted = auto + manualDb
        val peakLimit = if (r == null || r.isSilent) Double.POSITIVE_INFINITY else PEAK_CEILING_DB - r.truePeakDb
        val applied = min(wanted, peakLimit).coerceIn(MAX_CUT_DB - MANUAL_RANGE_DB, MAX_BOOST_DB + MANUAL_RANGE_DB)
        return GainDecision(auto, manualDb, applied, peakLimited = applied < wanted - 1e-9)
    }

    fun linear(gainDb: Double): Float = 10.0.pow(gainDb / 20.0).toFloat()

    /**
     * Album loudness from its tracks' measurements: the duration-weighted power average of their
     * integrated loudness (silent tracks left out) and the highest peak. Every track of the album
     * then gets the same gain, so the loudness differences between its songs stay as mastered.
     */
    fun album(tracks: List<Pair<LoudnessResult, Double>>): LoudnessResult? {
        val sound = tracks.filter { !it.first.isSilent && it.second > 0 }
        if (sound.isEmpty()) return null
        var power = 0.0; var dur = 0.0
        for ((r, d) in sound) { power += d * 10.0.pow(r.integratedLufs / 10); dur += d }
        val first = sound.first().first
        return LoudnessResult(10 * kotlin.math.log10(power / dur), sound.maxOf { it.first.truePeakDb }, sound.maxOf { it.first.samplePeakDb }, first.sampleRate, first.channels, dur)
    }

    /**
     * A ReplayGain tag as a measurement (ReplayGain 2 refers to -18 LUFS). Without a peak tag the
     * peak is unknown, so the gain is never raised above 0 dB.
     */
    fun fromReplayGain(gainDb: Double, peakLinear: Double?): LoudnessResult {
        val peakDb = peakLinear?.takeIf { it > 0 }?.let { 20 * kotlin.math.log10(it) } ?: PEAK_CEILING_DB
        return LoudnessResult(-18.0 - gainDb, peakDb, peakDb, 0, 0, 0.0)
    }
}

/** Whether songs are levelled one by one or album by album. */
enum class GainMode(val label: String) { TRACK("Track gain"), ALBUM("Album gain") }

/**
 * Streaming BS.1770-4 meter: K-weighting (high shelf + high pass designed for the actual sample
 * rate), 400 ms blocks with 75% overlap, absolute gate at -70 LUFS and relative gate 10 LU below
 * the absolute-gated loudness. Channel weights 1.0 for front channels, 1.41 for surrounds, LFE
 * excluded (WAV channel order assumed). True peak with a 4x polyphase interpolator (2x above
 * 96 kHz, none at 192 kHz and above).
 */
class LoudnessMeter(private val sampleRate: Int, private val channels: Int) {
    companion object {
        const val ABSOLUTE_GATE = -70.0

        /** Measures a whole source. */
        fun measure(source: PcmSource, cancel: CancellationSignal = CancellationSignal.NONE): LoudnessResult {
            val m = LoudnessMeter(source.sampleRate, source.channels)
            val buf = FloatArray(8192 * source.channels)
            source.seekTo(0)
            while (true) {
                if (cancel.isCancelled()) throw AnalysisCancelledException()
                val n = source.read(buf, 8192)
                if (n <= 0) break
                m.process(buf, n)
            }
            return m.result()
        }
    }

    private class Biquad(val b0: Double, val b1: Double, val b2: Double, val a1: Double, val a2: Double) {
        var z1 = 0.0; var z2 = 0.0
        fun process(x: Double): Double { val y = b0 * x + z1; z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y; return y }
    }

    private val shelf = Array(channels) { kShelf(sampleRate.toDouble()) }
    private val highPass = Array(channels) { kHighPass(sampleRate.toDouble()) }
    private val weights = DoubleArray(channels) { c ->
        when {
            channels == 5 && c >= 3 -> 1.41          // 5.0: L R C Ls Rs
            channels == 6 && c == 3 -> 0.0           // LFE
            channels == 6 && c >= 4 -> 1.41          // surrounds
            channels == 8 && c == 3 -> 0.0
            channels == 8 && c >= 4 -> 1.41
            else -> 1.0
        }
    }

    // 100 ms sub-blocks; a 400 ms block is four consecutive sub-blocks
    private val subLen = max(1, sampleRate / 10)
    private var subPos = 0
    private val subSum = DoubleArray(channels)
    private val recent = ArrayDeque<DoubleArray>()
    private val blocks = ArrayList<Double>(4096)
    private var frames = 0L

    private val oversample = when { sampleRate >= 192_000 -> 1; sampleRate >= 96_000 -> 2; else -> 4 }
    private val tpTaps = 12
    private val tpFilter: Array<DoubleArray> = designInterpolator(oversample, tpTaps)
    private val tpHistory = Array(channels) { DoubleArray(tpTaps) }
    private var tpIdx = 0
    private var truePeak = 0.0
    private var samplePeak = 0.0

    fun process(interleaved: FloatArray, frameCount: Int) {
        for (f in 0 until frameCount) {
            val base = f * channels
            for (c in 0 until channels) {
                val x = interleaved[base + c].toDouble()
                val a = abs(x)
                if (a > samplePeak) samplePeak = a
                // true peak
                val h = tpHistory[c]
                h[tpIdx] = x
                if (oversample > 1) {
                    for (ph in 0 until oversample) {
                        val coef = tpFilter[ph]
                        var acc = 0.0
                        var k = tpIdx
                        for (t in 0 until tpTaps) { acc += coef[t] * h[k]; k = if (k == 0) tpTaps - 1 else k - 1 }
                        val aa = abs(acc)
                        if (aa > truePeak) truePeak = aa
                    }
                } else if (a > truePeak) truePeak = a
                // K-weighting
                if (weights[c] > 0) {
                    val y = highPass[c].process(shelf[c].process(x))
                    subSum[c] += y * y
                }
            }
            tpIdx = (tpIdx + 1) % tpTaps
            frames++
            if (++subPos == subLen) {
                recent.addLast(subSum.copyOf()); subSum.fill(0.0); subPos = 0
                if (recent.size > 4) recent.removeFirst()
                if (recent.size == 4) {
                    var z = 0.0
                    for (c in 0 until channels) {
                        var s = 0.0
                        for (sb in recent) s += sb[c]
                        z += weights[c] * s / (4.0 * subLen)
                    }
                    blocks += z
                }
            }
        }
    }

    fun result(): LoudnessResult {
        fun lufs(z: Double) = -0.691 + 10 * log10(z + 1e-20)
        val absGated = blocks.filter { lufs(it) > ABSOLUTE_GATE }
        val integrated = if (absGated.isEmpty()) -120.0 else {
            val rel = lufs(absGated.average()) - 10.0
            val gated = absGated.filter { lufs(it) > rel }
            if (gated.isEmpty()) -120.0 else lufs(gated.average())
        }
        // max with the sample peak: the interpolator's group delay can trail the very last samples
        val tp = max(truePeak, samplePeak)
        return LoudnessResult(integrated, 20 * log10(tp + 1e-20), 20 * log10(samplePeak + 1e-20), sampleRate, channels, frames.toDouble() / sampleRate)
    }

    private fun kShelf(fs: Double): Biquad {
        val f0 = 1681.974450955533; val g = 3.999843853973347; val q = 0.7071752369554196
        val k = tan(PI * f0 / fs); val vh = 10.0.pow(g / 20.0); val vb = vh.pow(0.4996667741545416)
        val a0 = 1.0 + k / q + k * k
        return Biquad((vh + vb * k / q + k * k) / a0, 2.0 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0, 2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0)
    }

    private fun kHighPass(fs: Double): Biquad {
        val f0 = 38.13547087602444; val q = 0.5003270373238773
        val k = tan(PI * f0 / fs)
        val a0 = 1.0 + k / q + k * k
        return Biquad(1.0, -2.0, 1.0, 2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0)
    }

    /** Windowed-sinc polyphase interpolator: phase p estimates x(n - D + p/L). */
    private fun designInterpolator(l: Int, taps: Int): Array<DoubleArray> {
        if (l <= 1) return arrayOf(DoubleArray(taps).also { it[0] = 1.0 })
        val total = l * taps
        val center = (total - 1) / 2.0
        val h = DoubleArray(total) { n ->
            val x = (n - center) / l
            val sinc = if (abs(x) < 1e-12) 1.0 else sin(PI * x) / (PI * x)
            val w = 0.5 - 0.5 * kotlin.math.cos(2 * PI * (n + 0.5) / total)
            sinc * w
        }
        return Array(l) { p -> DoubleArray(taps) { t -> h[t * l + p] } }
    }
}
