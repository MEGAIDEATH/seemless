package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Version of the AutoMix analysis; cached analyses of older versions are redone. */
const val MIX_ANALYSIS_VERSION = 1

/**
 * What AutoMix knows about one track. Times are in seconds from the start of the file.
 * Computed once per file and cached; playback only reads it.
 */
data class MixAnalysis(
    val version: Int = MIX_ANALYSIS_VERSION,
    val durationSec: Double,
    /** First and last audible moments. */
    val soundStartSec: Double,
    val soundEndSec: Double,
    /** Tempo of the straight beat grid fitted through the tracked beats, or 0 when there is no steady beat. */
    val bpm: Double,
    /** 0..1: how steady the tempo is (1 = every beat within a few ms of a straight grid). */
    val tempoStability: Double,
    /** Time of a reference beat on the fitted grid; beats are at [firstBeatSec] + k · 60 / [bpm]. */
    val firstBeatSec: Double,
    /** Which beat of the bar (0..3) the grid's beat 0 is, i.e. the bar phase (4/4 assumed). */
    val downbeatPhase: Int,
    /** 0..1: how clearly one bar phase wins (low = downbeats unknown). */
    val downbeatConfidence: Double,
    /** Key as pitch class 0..11 (C = 0) and mode. */
    val keyRoot: Int,
    val keyMinor: Boolean,
    val keyConfidence: Double,
    /** Loudness per bar (dBFS RMS), from the first downbeat; used to find intros, outros and drops. */
    val barEnergyDb: List<Double>,
    /** Low-frequency (< ~150 Hz) share per bar, 0..1: a dominant bassline is a reason to swap lows during the mix. */
    val barBassShare: List<Double>,
    /** Busy mid-range (voice-like) share per bar, 0..1: a heuristic, not voice recognition. */
    val barMidBusy: List<Double>,
    /** End of the intro (first bar that reaches typical loudness), seconds. */
    val introEndSec: Double,
    /** Start of the outro (after the last bar at typical loudness), seconds. */
    val outroStartSec: Double,
) {
    val beatSec: Double get() = if (bpm > 0) 60.0 / bpm else 0.0
    val barSec: Double get() = beatSec * 4
    val hasSteadyBeat: Boolean get() = bpm > 0 && tempoStability >= 0.6

    /** Time of the downbeat that starts bar [bar] (bar 0 = the first downbeat at or after [firstBeatSec]). */
    fun downbeatSec(bar: Int): Double = firstDownbeatSec + bar * barSec
    /** Beats from [firstBeatSec] to the first downbeat (0–3). */
    val firstDownbeatSec: Double get() = firstBeatSec + downbeatPhase * beatSec

    /** Camelot-style distance between two keys (0 = same key or relative major/minor, 1 = neighbours). */
    fun keyDistance(o: MixAnalysis): Int {
        fun camelot(root: Int, minor: Boolean): Int = (if (minor) (root * 7 + 9) else (root * 7)) % 12 // position on the circle of fifths
        val a = camelot(keyRoot, keyMinor); val b = camelot(o.keyRoot, o.keyMinor)
        val d = abs(a - b) % 12
        return min(d, 12 - d)
    }

    /** Compact text form for the cache (key=value pairs separated by ';', lists comma-separated). */
    fun encode(): String = listOf(
        "v=$version", "dur=$durationSec", "s0=$soundStartSec", "s1=$soundEndSec", "bpm=$bpm", "stab=$tempoStability", "b0=$firstBeatSec",
        "dp=$downbeatPhase", "dc=$downbeatConfidence", "key=$keyRoot", "minor=$keyMinor", "kc=$keyConfidence",
        "e=" + barEnergyDb.joinToString(",") { "%.2f".format(java.util.Locale.ROOT, it) },
        "bass=" + barBassShare.joinToString(",") { "%.3f".format(java.util.Locale.ROOT, it) },
        "mid=" + barMidBusy.joinToString(",") { "%.3f".format(java.util.Locale.ROOT, it) },
        "intro=$introEndSec", "outro=$outroStartSec",
    ).joinToString(";")

    companion object {
        fun decode(s: String): MixAnalysis? = runCatching {
            val m = s.split(';').associate { it.substringBefore('=') to it.substringAfter('=') }
            fun d(k: String) = m.getValue(k).toDouble()
            fun l(k: String) = m.getValue(k).split(',').filter { it.isNotBlank() }.map { it.toDouble() }
            MixAnalysis(m.getValue("v").toInt(), d("dur"), d("s0"), d("s1"), d("bpm"), d("stab"), d("b0"), m.getValue("dp").toInt(), d("dc"),
                m.getValue("key").toInt(), m.getValue("minor").toBoolean(), d("kc"), l("e"), l("bass"), l("mid"), d("intro"), d("outro"))
        }.getOrNull()
    }
}

/** Analyses a track for AutoMix in one streaming decode (memory independent of track length). */
object MixAnalyzer {
    private val MAJOR = doubleArrayOf(6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88)
    private val MINOR = doubleArrayOf(6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17)

    fun analyze(factory: PcmSourceFactory, cancel: CancellationSignal = CancellationSignal.NONE): MixAnalysis {
        factory.open().use { src ->
            val sr = src.sampleRate; val ch = src.channels
            val decim = max(1, sr / 22050); val ar = sr / decim
            val ex = FeatureExtractor(ar, 2048, 256)
            val dm = Decimator(decim)
            val buf = FloatArray(8192 * ch); val mono = FloatArray(8192); val dec = FloatArray(8192)
            var read = 0L
            val fine = FineOnsets(ar)
            while (true) {
                if (cancel.isCancelled()) throw AnalysisCancelledException()
                val n = src.read(buf, 8192)
                if (n <= 0) break
                for (i in 0 until n) { var s = 0f; for (c in 0 until ch) s += buf[i * ch + c]; mono[i] = s / ch }
                val d = dm.process(mono, n, dec)
                ex.pushBlock(dec, d)
                fine.push(dec, d)
                read += n
            }
            val f = ex.finish()
            val dur = read.toDouble() / sr
            val hop = f.hopSeconds
            // frame k's analysis window is centred at k·hop + half a window
            val centre = 1024.0 / ar
            fun timeOf(frame: Double) = frame * hop + centre
            val silence = UsableLength.silenceDb(f)
            val first = (0 until f.frames).firstOrNull { f.rmsDb[it] > silence } ?: 0
            val last = UsableLength.lastAudibleHop(f).coerceAtLeast(first)
            val grid = BeatTracker.track(f)

            // straight grid fitted through the tracked beats (least squares), and how steady the beats are
            var bpm = 0.0; var stability = 0.0; var b0 = 0.0
            if (grid.beats.size >= 16 && grid.periodHops > 0) {
                val ts = grid.beats.map { timeOf(it.toDouble()) }
                val k0 = ts.indices.map { it.toDouble() }
                val n = ts.size.toDouble()
                val mk = k0.average(); val mt = ts.average()
                var num = 0.0; var den = 0.0
                for (i in ts.indices) { num += (k0[i] - mk) * (ts[i] - mt); den += (k0[i] - mk) * (k0[i] - mk) }
                val period = num / den
                b0 = mt - period * mk
                val resid = ts.indices.map { abs(ts[it] - (b0 + period * k0[it])) }.sorted()
                val median = resid[resid.size / 2]
                bpm = 60.0 / period
                // beats within ~20 ms of the straight line count as steady
                stability = (ts.indices.count { resid[it] < 0.02 + 0.05 * period }.toDouble() / n).coerceIn(0.0, 1.0) * exp(-median / 0.03)
                if (stability < 0.3) bpm = 0.0
                // the frame features place onsets up to a few tens of ms early; align the grid with
                // the attacks themselves (≈3 ms blocks), folded over every beat of the song
                if (bpm > 0) b0 = fine.alignPhase(b0, period, timeOf(first.toDouble()), timeOf(last.toDouble()))
            }
            val beatSec = if (bpm > 0) 60.0 / bpm else 0.0

            // downbeat phase: bars start where low-frequency onsets (kick, bass) and harmonic changes are strongest
            var phase = 0; var phaseConf = 0.0
            if (bpm > 0) {
                val lowOnset = DoubleArray(4); val chordChange = DoubleArray(4)
                var k = 0
                while (true) {
                    val t = b0 + k * beatSec
                    if (t > timeOf(last.toDouble())) break
                    if (t >= timeOf(first.toDouble())) {
                        // windows ending just before / starting just after the beat
                        val after = ((t + centre * 1.05 - centre) / hop).roundToInt().coerceIn(1, f.frames - 1)
                        val before = ((t - centre * 1.05 - centre) / hop).roundToInt().coerceIn(0, f.frames - 1)
                        var low = 0.0
                        for (b in 0 until 4) low += max(0.0, (f.bandsDb[after * f.bandCount + b] - f.bandsDb[before * f.bandCount + b]).toDouble())
                        var dot = 0.0
                        for (c in 0 until 12) dot += f.chroma[after * 12 + c] * f.chroma[before * 12 + c]
                        val p = ((k % 4) + 4) % 4
                        lowOnset[p] += low; chordChange[p] += 1 - dot
                    }
                    k++
                }
                val score = DoubleArray(4) { lowOnset[it] / (lowOnset.sum() + 1e-9) + chordChange[it] / (chordChange.sum() + 1e-9) }
                phase = score.indices.maxBy { score[it] }
                val sorted = score.sortedDescending()
                phaseConf = ((sorted[0] - sorted[1]) / (sorted[0] + 1e-9) * 4).coerceIn(0.0, 1.0)
            }

            // key (Krumhansl–Kessler profiles on the mean chroma of audible frames)
            val prof = DoubleArray(12)
            for (i in first..last) if (f.rmsDb[i] > silence) for (c in 0 until 12) prof[c] += f.chroma[i * 12 + c]
            var bestKey = 0; var bestMinor = false; var bestR = -2.0; var second = -2.0
            for (minor in listOf(false, true)) for (r in 0 until 12) {
                val ref = if (minor) MINOR else MAJOR
                val c = corr(prof) { ref[(it - r + 12) % 12] }
                if (c > bestR) { second = bestR; bestR = c; bestKey = r; bestMinor = minor } else if (c > second) second = c
            }
            val keyConf = ((bestR - second) * 5).coerceIn(0.0, 1.0)

            // per-bar energy, bass share and mid-range busyness
            val barSec = beatSec * 4
            val firstDown = if (bpm > 0) b0 + phase * beatSec else timeOf(first.toDouble())
            val step = if (bpm > 0) barSec else 2.0
            val energies = ArrayList<Double>(); val bass = ArrayList<Double>(); val mids = ArrayList<Double>()
            var t = firstDown
            while (t + step <= timeOf(f.frames - 1.0)) {
                val a = ((t - centre) / hop).toInt().coerceIn(0, f.frames - 1)
                val b = ((t + step - centre) / hop).toInt().coerceIn(a + 1, f.frames)
                var p = 0.0; var low = 0.0; var all = 0.0; var mid = 0.0
                for (i in a until b) {
                    p += 10.0.pow(f.rmsDb[i] / 10.0)
                    for (band in 0 until f.bandCount) {
                        val e = 10.0.pow(f.bandsDb[i * f.bandCount + band] / 10.0)
                        all += e
                        if (band < 6) low += e
                        if (band in 12..22) mid += e * (if (i > a) abs(f.bandsDb[i * f.bandCount + band] - f.bandsDb[(i - 1) * f.bandCount + band]) / 6.0 else 0.0)
                    }
                }
                energies += 10 * log10(p / (b - a) + 1e-12)
                bass += if (all > 0) low / all else 0.0
                mids += if (all > 0) (mid / all).coerceIn(0.0, 1.0) else 0.0
                t += step
            }
            val typical = energies.sorted().let { if (it.isEmpty()) -60.0 else it[(it.size * 0.6).toInt().coerceAtMost(it.size - 1)] }
            val introBars = energies.indexOfFirst { it >= typical - 4 }.coerceAtLeast(0)
            val outroBars = energies.indexOfLast { it >= typical - 4 }.let { if (it < 0) energies.size else it + 1 }
            return MixAnalysis(
                durationSec = dur, soundStartSec = timeOf(first.toDouble()) - centre, soundEndSec = (timeOf(last.toDouble()) + centre).coerceAtMost(dur),
                bpm = bpm, tempoStability = stability, firstBeatSec = b0, downbeatPhase = phase, downbeatConfidence = phaseConf,
                keyRoot = bestKey, keyMinor = bestMinor, keyConfidence = keyConf,
                barEnergyDb = energies, barBassShare = bass, barMidBusy = mids,
                introEndSec = firstDown + introBars * step, outroStartSec = firstDown + outroBars * step,
            )
        }
    }

    /** Energy in ≈3 ms blocks, full band and below ≈150 Hz, for placing the beat grid on the attacks. */
    private class FineOnsets(private val sr: Int) {
        val block = max(16, sr / 344)
        private var all = FloatArray(1 shl 14); private var low = FloatArray(1 shl 14); var n = 0; private set
        private var accA = 0.0; private var accL = 0.0; private var k = 0; private var lp = 0.0
        private val a = 1 - exp(-2 * PI * 150.0 / sr)
        fun push(x: FloatArray, count: Int) {
            for (i in 0 until count) {
                val v = x[i].toDouble()
                lp += a * (v - lp)
                accA += v * v; accL += lp * lp
                if (++k == block) {
                    if (n == all.size) { all = all.copyOf(n * 2); low = low.copyOf(n * 2) }
                    all[n] = (accA / block).toFloat(); low[n] = (accL / block).toFloat(); n++
                    accA = 0.0; accL = 0.0; k = 0
                }
            }
        }
        /** Strength of an attack starting in block i: log rise over the few blocks before. */
        private fun strength(e: FloatArray, i: Int): Double {
            if (i < 4 || i >= n) return 0.0
            val before = (e[i - 4] + e[i - 3] + e[i - 2]) / 3.0
            val now = max(e[i].toDouble(), e[min(i + 1, n - 1)].toDouble())
            return max(0.0, ln((now + 1e-10) / (before + 1e-10)))
        }
        fun alignPhase(b0: Double, period: Double, from: Double, to: Double): Double {
            val bs = block.toDouble() / sr
            var best = 0.0; var bestScore = -1.0
            var d = -0.06
            while (d <= 0.06 + 1e-9) {
                var score = 0.0
                var t = b0 + d
                while (t < from) t += period
                while (t <= to) {
                    val i = (t / bs).roundToInt()
                    score += strength(low, i) + 0.5 * strength(all, i)
                    t += period
                }
                if (score > bestScore) { bestScore = score; best = d }
                d += bs
            }
            return b0 + best
        }
    }

    private fun corr(x: DoubleArray, y: (Int) -> Double): Double {
        val mx = x.average(); var my = 0.0; for (i in 0 until 12) my += y(i); my /= 12
        var n = 0.0; var dx = 0.0; var dy = 0.0
        for (i in 0 until 12) { val a = x[i] - mx; val b = y(i) - my; n += a * b; dx += a * a; dy += b * b }
        return n / sqrt(dx * dy + 1e-12)
    }
}

/** How a transition between two songs is made. */
enum class MixStyle(val label: String) {
    /** Beats and bars aligned, incoming tempo matched, lows exchanged. */
    BEAT_MATCHED("Beat-matched mix"),
    /** Equal-power crossfade without tempo change. */
    CROSSFADE("Crossfade"),
    /** The next song simply starts (gapless when possible). */
    NONE("No transition"),
}

/** Why AutoMix chose a simpler transition (null reason = full AutoMix). */
enum class MixBypass(val label: String) {
    SAME_ALBUM("Next track of the same album: played gaplessly as the album intends"),
    DISABLED("AutoMix is off"),
    NO_TRANSITION_PREFERENCE("You chose no transition"),
    CROSSFADE_PREFERENCE("You chose a simple crossfade"),
    NO_STEADY_BEAT("One of the songs has no steady beat"),
    TEMPO_TOO_FAR("The tempos are too far apart to match without an audible change"),
    TOO_SHORT("One of the songs is too short for a mix"),
}

/**
 * A planned transition from song A (outgoing) to song B (incoming). During [overlapSec] both play;
 * the outgoing song A runs at [stretch] × its speed (pitch unchanged) so its beats fall on B's. B is
 * never stretched: once A has faded out, B simply continues at its own tempo.
 */
data class MixPlan(
    val style: MixStyle,
    val bypass: MixBypass?,
    /** Where A starts to blend out. */
    val outStartSec: Double,
    /** Where B starts (its first downbeat after any silence, or 0). */
    val inStartSec: Double,
    val overlapSec: Double,
    /** Playback speed of A during the overlap (B's tempo / A's tempo); 1 = unchanged. */
    val stretch: Double,
    /** Exchange the low frequencies at the middle of the overlap instead of letting two basslines add up. */
    val bassSwap: Boolean,
    /** 0..1: how well the songs fit (tempo, key, structure). */
    val compatibility: Double,
    val explanation: String,
) {
    /** Where A has faded out (A runs at [stretch] during the overlap). */
    val outEndSec: Double get() = outStartSec + overlapSec * stretch
}

data class MixPreferences(
    val enabled: Boolean = true,
    /** NONE forces no transition, CROSSFADE forces a simple crossfade, BEAT_MATCHED lets AutoMix decide. */
    val style: MixStyle = MixStyle.BEAT_MATCHED,
    val crossfadeSec: Double = 6.0,
    /** Largest tempo change applied to the outgoing song during a mix. */
    val maxStretch: Double = 0.06,
)

object MixPlanner {
    /**
     * Plans the transition from [a] to [b]. [sameAlbumInOrder]: B is the next track of A's album in
     * album order, which is played gaplessly (the album's own transition is kept).
     */
    fun plan(a: MixAnalysis, b: MixAnalysis, sameAlbumInOrder: Boolean, prefs: MixPreferences = MixPreferences()): MixPlan {
        fun none(reason: MixBypass) = MixPlan(MixStyle.NONE, reason, a.durationSec, 0.0, 0.0, 1.0, false, 0.0, reason.label)
        if (!prefs.enabled) return none(MixBypass.DISABLED)
        if (sameAlbumInOrder) return none(MixBypass.SAME_ALBUM)
        if (prefs.style == MixStyle.NONE) return none(MixBypass.NO_TRANSITION_PREFERENCE)
        if (a.soundEndSec - a.soundStartSec < 30 || b.soundEndSec - b.soundStartSec < 30) return none(MixBypass.TOO_SHORT)

        fun crossfade(reason: MixBypass?): MixPlan {
            val len = prefs.crossfadeSec.coerceIn(1.0, 12.0)
            val out = (a.soundEndSec - len).coerceAtLeast(a.soundStartSec + 10)
            val compat = 0.5 * keyFit(a, b)
            return MixPlan(MixStyle.CROSSFADE, reason, out, b.soundStartSec, len, 1.0, false, compat,
                "Crossfade of ${"%.0f".format(len)} s" + (reason?.let { ": ${it.label.replaceFirstChar { c -> c.lowercase() }}" } ?: ""))
        }
        if (prefs.style == MixStyle.CROSSFADE) return crossfade(MixBypass.CROSSFADE_PREFERENCE)
        if (!a.hasSteadyBeat || !b.hasSteadyBeat) return crossfade(MixBypass.NO_STEADY_BEAT)
        // A's speed during the mix so its beats fall on B's (half/double time allowed)
        val ratios = listOf(1.0, 2.0, 0.5).map { k -> (b.bpm * k) / a.bpm to k }
        val (stretch, octave) = ratios.minBy { abs(ln(it.first)) }
        if (abs(stretch - 1) > prefs.maxStretch) return crossfade(MixBypass.TEMPO_TOO_FAR)

        // mix-out: a phrase start (8-bar boundary) in A's outro, leaving room for an 8–16-bar overlap
        val barA = a.barSec
        val overlapBars = if (a.soundEndSec - a.outroStartSec >= 12 * barA) 16 else 8
        val overlap = overlapBars * barA
        val latestStart = a.soundEndSec - overlap
        var bar = ((latestStart - a.firstDownbeatSec) / barA).toInt()
        bar -= ((bar % 8) + 8) % 8 // back to a phrase boundary
        var out = a.downbeatSec(bar)
        // prefer the outro: if the phrase start is well before the outro, move to the outro's first phrase
        if (out < a.outroStartSec - 2 * barA) {
            var ob = ((a.outroStartSec - a.firstDownbeatSec) / barA).roundToInt()
            ob += (8 - ((ob % 8) + 8) % 8) % 8
            if (a.downbeatSec(ob) <= latestStart) out = a.downbeatSec(ob)
        }
        if (out < a.soundStartSec + 20) return crossfade(MixBypass.TOO_SHORT)
        // mix-in: B's first downbeat at or after its first sound
        var inBar = 0
        while (b.downbeatSec(inBar) < b.soundStartSec - 0.05) inBar++
        val inStart = b.downbeatSec(inBar).coerceAtLeast(0.0)

        val tempoFit = 1 - abs(stretch - 1) / prefs.maxStretch
        val keys = keyFit(a, b)
        val structure = (0.5 + 0.25 * a.downbeatConfidence + 0.25 * b.downbeatConfidence).coerceAtMost(1.0)
        val compat = (0.45 * tempoFit + 0.3 * keys + 0.25 * structure).coerceIn(0.0, 1.0)
        // two strong basslines at once sound muddy: exchange the lows at the middle instead
        val bassA = a.barBassShare.drop(max(0, bar)).take(overlapBars).averageOrZero()
        val bassB = b.barBassShare.take(overlapBars).averageOrZero()
        val swap = bassA > 0.25 && bassB > 0.25
        val why = buildString {
            append("$overlapBars-bar beat-matched mix at ${"%.0f".format(a.bpm)} BPM")
            if (abs(stretch - 1) > 0.002) append(", the ending song ${if (stretch > 1) "+" else "−"}${"%.1f".format(abs(stretch - 1) * 100)} % tempo while it fades (pitch unchanged)")
            if (octave != 1.0) append(", ${if (octave > 1) "double" else "half"}-time match")
            if (swap) append(", basslines exchanged")
            append(". Keys ${if (keys >= 0.8) "compatible" else if (keys >= 0.5) "related" else "distant"}.")
        }
        // the overlap lasts overlapBars of B's bars (A is stretched onto B's tempo)
        return MixPlan(MixStyle.BEAT_MATCHED, null, out, inStart, overlap / stretch, stretch, swap, compat, why)
    }

    /** 1 for the same or a neighbouring key on the circle of fifths, falling with distance. */
    fun keyFit(a: MixAnalysis, b: MixAnalysis): Double {
        if (a.keyConfidence < 0.1 || b.keyConfidence < 0.1) return 0.6
        return when (a.keyDistance(b)) { 0, 1 -> 1.0; 2 -> 0.7; 3 -> 0.5; else -> 0.3 }
    }

    private fun List<Double>.averageOrZero() = if (isEmpty()) 0.0 else average()
}
