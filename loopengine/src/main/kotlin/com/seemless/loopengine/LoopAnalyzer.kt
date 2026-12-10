package com.seemless.loopengine

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sqrt

/** Shortest loop Smart Loop offers, in seconds. */
const val MIN_LOOP_SECONDS = 8.0

data class LoopAnalysisConfig(
    /** Shortest loop worth offering. */
    val minLoopSeconds: Double = MIN_LOOP_SECONDS,
    /** Half-width of the region compared around A and B. */
    val contextSeconds: Double = 3.0,
    /** Resolution of the exhaustive coarse search (grows automatically for very long tracks). */
    val coarseSeconds: Double = 0.25,
    /** Files longer than this are analysed up to this point only. */
    val maxAnalysisSeconds: Double = 40 * 60.0,
    /** Candidates scoring below this are not recommended. */
    val minAcceptableScore: Double = 0.55,
    val maxCandidates: Int = 3,
    /** Thorough search: a finer coarse grid (0.1 s instead of 0.25 s). Slower, same scoring. */
    val exhaustive: Boolean = false,
)

/** Shared helper for loop length shown to the user. */
object SmartLoopRules {
    /** Share of the song between [startFrame] and [endFrame] (shown to the user, not a rule). */
    fun coverage(startFrame: Long, endFrame: Long, usableFrames: Long): Double =
        if (usableFrames <= 0) 0.0 else (endFrame - startFrame).toDouble() / usableFrames
}

/**
 * Smart Loop: the Seemless 1.0 section-loop detector (algorithm version 4 = the 1.0 detector, restored
 * in 1.2 at the user's request). Finds the best internal loop regions of a track, best score first.
 *
 * Pipeline (all streaming, constant memory with respect to audio length):
 *  1. Decode → mono → anti-aliased decimation to ~22–24 kHz.
 *  2. Per-hop (~23 ms) features: RMS, peak, ZCR, 32 log-spaced band energies, chroma, spectral flux.
 *  3. Tempo + beat grid from the onset envelope.
 *  4. Exhaustive coarse search over every (A, loop length) pair of a time-lag similarity matrix,
 *     scoring the *context* around A against the context around B (what precedes B must flow into
 *     what follows A).
 *  5. Hop-level refinement, beat/bar snapping, penalties (silence, fade-outs, level jumps).
 *  6. Sample-level seam alignment by waveform cross-correlation on re-decoded audio around A and B.
 *  7. Diversity-aware selection of the top three.
 */
class LoopAnalyzer(config: LoopAnalysisConfig = LoopAnalysisConfig()) {
    private val config = if (config.exhaustive) config.copy(coarseSeconds = min(config.coarseSeconds, 0.1)) else config

    companion object {
        const val NO_LONG_LOOP_MESSAGE = "No suitable loop found."
    }

    fun interface Progress {
        fun onProgress(fraction: Float)
    }

    fun analyze(
        factory: PcmSourceFactory,
        cancel: CancellationSignal = CancellationSignal.NONE,
        progress: Progress = Progress { },
    ): LoopAnalysisResult {
        val t0 = System.currentTimeMillis()
        factory.open().use { source ->
            val sr = source.sampleRate
            val ch = source.channels
            require(sr > 0 && ch > 0) { "Invalid audio format" }
            val decim = max(1, sr / 22050)
            val ar = sr / decim
            val frameSize = if (ar >= 16000) 2048 else 1024
            val maxFrames = (config.maxAnalysisSeconds * sr).roundToLong()
            val total = source.totalFrames
            val analysedFrames = if (total > 0) min(total, maxFrames) else maxFrames
            val hop = if (total > 0) max(frameSize / 4, ceil(analysedFrames.toDouble() / decim / 24000.0).toInt()) else frameSize / 4

            // plain chroma, exactly as in 1.0 (AutoMix uses the octave-weighted one)
            val extractor = FeatureExtractor(ar, frameSize, hop, weightChroma = false)
            val decimator = Decimator(decim)
            val chunk = 8192
            val buf = FloatArray(chunk * ch)
            val mono = FloatArray(chunk)
            val dec = FloatArray(chunk)
            var read = 0L
            var truncated = false
            // loudness for normalisation is measured in the same decoding pass (no second decode)
            val meter = LoudnessMeter(sr, ch)
            source.seekTo(0)
            while (true) {
                if (cancel.isCancelled()) throw AnalysisCancelledException()
                val n = source.read(buf, chunk)
                if (n <= 0) break
                meter.process(buf, n)
                for (f in 0 until n) {
                    var s = 0f
                    val base = f * ch
                    for (c in 0 until ch) s += buf[base + c]
                    mono[f] = s / ch
                }
                val m = decimator.process(mono, n, dec)
                extractor.pushBlock(dec, m)
                read += n
                if (total > 0) progress.onProgress((0.8 * read / analysedFrames).toFloat().coerceAtMost(0.8f))
                if (read >= maxFrames) { truncated = total < 0 || total > maxFrames; break }
            }
            val features = extractor.finish()
            val loudness = if (truncated) null else meter.result()
            val totalFrames = if (total > 0) total else read
            val waveform = buildWaveform(features)
            if (features.frames < 16) {
                return LoopAnalysisResult(
                    LoopAnalysisOutcome.NO_SUITABLE_LOOP, emptyList(), sr, ch, totalFrames, null, 0.0,
                    waveform, features.hopSeconds, System.currentTimeMillis() - t0,
                    message = "The track is too short to contain a loop.", truncated = truncated, loudness = loudness, exhaustive = config.exhaustive,
                )
            }
            if (cancel.isCancelled()) throw AnalysisCancelledException()
            val grid = BeatTracker.track(features)
            progress.onProgress(0.84f)
            val toSourceFrame = { hopIndex: Double -> ((hopIndex * hop + frameSize / 2.0) * decim).roundToLong() }
            val search = CandidateSearch(features, grid, config, cancel)
            val coarse = search.findCoarse()
            progress.onProgress(0.9f)
            val refined = coarse.map { search.refine(it) }
            val prelim = refined.sortedByDescending { it.preScore }.take(12)
            val refiner = SeamRefiner(source, hop * decim)
            val finals = ArrayList<LoopCandidate>()
            for ((i, r) in prelim.withIndex()) {
                if (cancel.isCancelled()) throw AnalysisCancelledException()
                val a = toSourceFrame(r.a.toDouble())
                val b = a + (r.length * hop * decim).roundToLong()
                if (b > totalFrames - 1 || a < 0) continue
                val seam = refiner.align(a, b)
                val start = (a + seam.shift).coerceAtLeast(0)
                val seamScore = (0.7 * seam.correlation.coerceAtLeast(0.0) + 0.3 * exp(-abs(seam.levelDiffDb) / 2.0))
                val bd = r.breakdown.copy(seam = seamScore)
                val score = (0.30 * bd.timbre + 0.20 * bd.harmony + 0.10 * bd.energy + 0.20 * bd.seam +
                    0.10 * bd.beat + 0.10 * bd.length) * bd.penalty
                val loopMs = (b - start) * 1000 / sr
                val xf = Crossfade.recommendedMs(seam.correlation, loopMs)
                finals += LoopCandidate(
                    startFrame = start, endFrame = b, sampleRate = sr, score = score.coerceIn(0.0, 1.0),
                    breakdown = bd, seamCorrelation = seam.correlation, crossfadeMs = xf, beats = r.beats,
                    explanation = explain(bd, r, grid, seam, xf),
                    coverage = SmartLoopRules.coverage(start, b, totalFrames), confidence = score.coerceIn(0.0, 1.0),
                )
                progress.onProgress(0.9f + 0.1f * (i + 1) / prelim.size)
            }
            val chosen = selectDiverse(finals.sortedByDescending { it.score }, sr)
            val accepted = chosen.filter { it.score >= config.minAcceptableScore }
            val outcome = if (accepted.isEmpty()) LoopAnalysisOutcome.NO_SUITABLE_LOOP else LoopAnalysisOutcome.FOUND
            val message = when {
                accepted.isNotEmpty() -> null
                chosen.isEmpty() -> "No section repeats closely enough to loop without an audible change."
                else -> "The closest match scored ${(chosen.first().score * 100).roundToInt()}%, below the " +
                    "${(config.minAcceptableScore * 100).roundToInt()}% needed for a seamless loop. You can still set a loop manually."
            }
            return LoopAnalysisResult(
                outcome = outcome,
                candidates = accepted,
                sampleRate = sr,
                channels = ch,
                totalFrames = totalFrames,
                tempoBpm = if (grid.isReliable) grid.bpm else null,
                tempoConfidence = grid.confidence,
                waveform = waveform,
                waveformHopSeconds = features.hopSeconds * waveformPool(features.frames),
                analysisMillis = System.currentTimeMillis() - t0,
                message = message,
                truncated = truncated, loudness = loudness, exhaustive = config.exhaustive,
            )
        }
    }

    private fun waveformPool(frames: Int) = max(1, ceil(frames / 30000.0).toInt())

    private fun buildWaveform(f: AudioFeatures): ByteArray {
        val pool = waveformPool(f.frames)
        val n = (f.frames + pool - 1) / pool
        return ByteArray(n) { i ->
            var pk = 0f
            for (j in i * pool until min(f.frames, (i + 1) * pool)) pk = max(pk, f.peak[j])
            (sqrt(pk.coerceIn(0f, 1f)) * 255f).roundToInt().toByte()
        }
    }

    private fun selectDiverse(sorted: List<LoopCandidate>, sr: Int): List<LoopCandidate> {
        val out = ArrayList<LoopCandidate>()
        for (c in sorted) {
            val distinct = out.all { o ->
                val dl = abs(c.durationMs - o.durationMs) / 1000.0
                val da = abs(c.startMs - o.startMs) / 1000.0
                dl > 2.0 || da > max(4.0, 0.25 * o.durationMs / 1000.0)
            }
            if (distinct) out += c
            if (out.size == config.maxCandidates) break
        }
        return out
    }

    private fun explain(bd: ScoreBreakdown, r: RefinedCandidate, grid: BeatGrid, seam: SeamAlignment, xfMs: Int): String {
        val parts = ArrayList<String>()
        val beats = r.beats
        if (beats != null && grid.isReliable) {
            val bpm = grid.bpm.roundToInt()
            parts += if (beats % 4 == 0) "Spans ${beats / 4} bars ($beats beats) at about $bpm BPM"
            else "Spans $beats beats at about $bpm BPM"
        } else {
            parts += "No steady beat detected, so the loop is matched on sound texture"
        }
        parts += "Sound and timbre match ${pct(bd.timbre)}, harmony match ${pct(bd.harmony)}"
        parts += if (seam.correlation >= 0.8) "Waveforms line up at the seam (correlation ${"%.2f".format(seam.correlation)})"
        else "Seam blended with a ${xfMs} ms crossfade tuned to the material"
        parts += "Loudness changes by ${"%.1f".format(r.seamLevelDiffDb)} dB across the jump"
        if (bd.penalty < 0.99) parts += "Score reduced: ${r.penaltyReason}"
        return parts.joinToString(". ") + "."
    }

    private fun pct(v: Double) = "${(v * 100).roundToInt()}%"
}

internal data class CoarseCandidate(val a: Int, val length: Int, val d: Double)

internal data class RefinedCandidate(
    val a: Int,
    /** Loop length in hops (may be fractional after beat snapping). */
    val length: Double,
    val breakdown: ScoreBreakdown,
    val preScore: Double,
    val beats: Int?,
    val seamLevelDiffDb: Double,
    val penaltyReason: String,
)

internal class CandidateSearch(
    private val f: AudioFeatures,
    private val grid: BeatGrid,
    private val config: LoopAnalysisConfig,
    private val cancel: CancellationSignal,
) {
    private val nb = f.bandCount
    private val bandFloor: Float
    private val silenceDb: Float
    private val loudRef: Float

    init {
        var mx = -200f
        for (v in f.bandsDb) if (v > mx) mx = v
        bandFloor = mx - 80f
        val sorted = f.rmsDb.copyOf().also { it.sort() }
        loudRef = sorted[(sorted.size * 0.95).toInt().coerceAtMost(sorted.size - 1)]
        silenceDb = max(-60f, loudRef - 45f)
    }

    // ---------- frame similarity on arbitrary (aggregated) feature arrays ----------

    private class Level(val n: Int, val bands: FloatArray, val chroma: FloatArray, val rms: FloatArray)

    /**
     * Coarse level: one frame every [c] hops, each averaging a window of [span] hops centred on it.
     * The window is several times wider than the step so that rhythmic content stays comparable when
     * a loop length is not an exact multiple of the coarse step.
     */
    private fun aggregate(c: Int, span: Int): Level {
        if (c == 1 && span == 1) return Level(f.frames, f.bandsDb, f.chroma, f.rmsDb)
        val n = f.frames / c
        val bands = FloatArray(n * nb)
        val chroma = FloatArray(n * 12)
        val rms = FloatArray(n)
        for (i in 0 until n) {
            val centre = i * c + c / 2
            val from = max(0, centre - span / 2)
            val to = min(f.frames, from + span)
            val cnt = to - from
            var p = 0.0
            for (j in from until to) {
                p += 10.0.pow(f.rmsDb[j] / 10.0)
                for (b in 0 until nb) bands[i * nb + b] += max(f.bandsDb[j * nb + b], bandFloor) / cnt
                for (k in 0 until 12) chroma[i * 12 + k] += f.chroma[j * 12 + k]
            }
            rms[i] = (10 * log10(p / cnt + 1e-12)).toFloat()
            var norm = 0.0
            for (k in 0 until 12) norm += chroma[i * 12 + k] * chroma[i * 12 + k]
            norm = sqrt(norm)
            if (norm > 1e-9) for (k in 0 until 12) chroma[i * 12 + k] = (chroma[i * 12 + k] / norm).toFloat()
        }
        return Level(n, bands, chroma, rms)
    }

    private fun timbreSim(l: Level, i: Int, j: Int): Double {
        var d = 0.0
        val bi = i * nb; val bj = j * nb
        for (b in 0 until nb) d += abs(max(l.bands[bi + b], bandFloor) - max(l.bands[bj + b], bandFloor))
        return exp(-(d / nb) / 6.0)
    }

    private fun chromaSim(l: Level, i: Int, j: Int): Double {
        val si = l.rms[i] < silenceDb; val sj = l.rms[j] < silenceDb
        if (si && sj) return 1.0
        if (si || sj) return 0.0
        var dot = 0.0
        for (k in 0 until 12) dot += l.chroma[i * 12 + k] * l.chroma[j * 12 + k]
        return dot.coerceIn(0.0, 1.0)
    }

    private fun energySim(l: Level, i: Int, j: Int): Double = exp(-abs(l.rms[i] - l.rms[j]) / 3.0)

    private fun sim(l: Level, i: Int, j: Int): Double =
        0.5 * timbreSim(l, i, j) + 0.3 * chromaSim(l, i, j) + 0.2 * energySim(l, i, j)

    // ---------- coarse exhaustive search ----------

    private val fine = Level(f.frames, f.bandsDb, f.chroma, f.rmsDb)

    fun findCoarse(): List<CoarseCandidate> {
        val duration = f.frames * f.hopSeconds
        val coarseSec = max(config.coarseSeconds, duration / 2400.0)
        val c = max(1, (coarseSec / f.hopSeconds).roundToInt())
        val lv = aggregate(c, max(c, (1.0 / f.hopSeconds).roundToInt()))
        val n = lv.n
        val cs = c * f.hopSeconds
        val w = max(1, (config.contextSeconds / cs).roundToInt())
        val lMin = max(2 * w, ceil(config.minLoopSeconds / cs).toInt())
        val all = ArrayList<CoarseCandidate>()
        val s = DoubleArray(n)
        val prefix = DoubleArray(n + 1)
        for (len in lMin until n) {
            if (len % 64 == 0 && cancel.isCancelled()) throw AnalysisCancelledException()
            val m = n - len
            if (m <= 0) break
            for (t in 0 until m) s[t] = sim(lv, t, t + len)
            prefix[0] = 0.0
            for (t in 0 until m) prefix[t + 1] = prefix[t] + s[t]
            var prev = -1.0
            var prevT = -1
            var rising = false
            for (t in 0 until m) {
                val lo = max(0, t - w); val hi = min(m - 1, t + w)
                // require at least half the context to exist on both sides of the seam
                if (t - lo < w / 2 || hi - t < w / 2) { prev = -1.0; continue }
                val d = (prefix[hi + 1] - prefix[lo]) / (hi - lo + 1)
                if (d >= prev) { rising = true } else if (rising && prevT >= 0) {
                    if (prev > 0.55) all += CoarseCandidate(prevT * c, len * c, prev)
                    rising = false
                }
                prev = d; prevT = t
            }
            if (rising && prevT >= 0 && prev > 0.55) all += CoarseCandidate(prevT * c, len * c, prev)
        }
        all.sortByDescending { it.d }
        // non-maximum suppression in (A, length) space
        val picked = ArrayList<CoarseCandidate>()
        val supA = (2.0 / f.hopSeconds).toInt()
        val supL = (1.0 / f.hopSeconds).toInt()
        for (cand in all) {
            if (picked.none { abs(it.a - cand.a) < supA && abs(it.length - cand.length) < supL }) picked += cand
            if (picked.size >= 24) break
        }
        return picked
    }

    // ---------- hop-level refinement ----------

    private val wFine = max(2, (config.contextSeconds / f.hopSeconds).roundToInt())

    private fun windowScore(a: Int, len: Int): Double {
        val n = f.frames
        if (a < 0 || len <= 0 || a + len >= n) return -1.0
        var sum = 0.0; var cnt = 0
        val step = max(1, wFine / 32)
        var k = -wFine
        while (k <= wFine) {
            val i = a + k; val j = a + len + k
            if (i >= 0 && j < n) { sum += sim(fine, i, j); cnt++ }
            k += step
        }
        return if (cnt < 4) -1.0 else sum / cnt
    }

    private fun componentMeans(a: Int, len: Int): Triple<Double, Double, Int> {
        var t = 0.0; var h = 0.0; var cnt = 0
        for (k in -wFine..wFine) {
            val i = a + k; val j = a + len + k
            if (i >= 0 && j < f.frames) { t += timbreSim(fine, i, j); h += chromaSim(fine, i, j); cnt++ }
        }
        return Triple(if (cnt > 0) t / cnt else 0.0, if (cnt > 0) h / cnt else 0.0, cnt)
    }

    private fun meanDb(from: Int, to: Int): Double {
        val a = from.coerceIn(0, f.frames); val b = to.coerceIn(0, f.frames)
        if (b <= a) return -120.0
        var p = 0.0
        for (i in a until b) p += 10.0.pow(f.rmsDb[i] / 10.0)
        return 10 * log10(p / (b - a) + 1e-12)
    }

    fun refine(c: CoarseCandidate): RefinedCandidate {
        var a = c.a
        var len = c.length
        var best = windowScore(a, len)
        val radius = max(2, (0.3 / f.hopSeconds).roundToInt())
        repeat(2) {
            var bestLen = len
            for (dl in -radius..radius) {
                val v = windowScore(a, len + dl)
                if (v > best) { best = v; bestLen = len + dl }
            }
            len = bestLen
            var bestA = a
            for (da in -radius..radius) {
                val v = windowScore(a + da, len)
                if (v > best) { best = v; bestA = a + da }
            }
            a = bestA
        }
        var lenD = len.toDouble()
        var beats: Int? = null
        var beatScore = 0.5
        if (grid.isReliable) {
            val p = grid.periodHops
            // Snap both boundaries to tracked beats (the tracker follows tempo drift, unlike n * period).
            val snappedA = grid.nearestBeat(a.toDouble())
            val snappedB = grid.nearestBeat((a + len).toDouble())
            if (snappedB > snappedA) {
                val vSnap = windowScore(snappedA, snappedB - snappedA)
                if (vSnap >= best - 0.03) {
                    a = snappedA; lenD = (snappedB - snappedA).toDouble(); best = max(best, vSnap)
                }
            }
            val b = a + lenD
            val dA = grid.distanceToBeat(a.toDouble())
            val dB = grid.distanceToBeat(b)
            // Length as a whole number of beats (local period), or both ends on tracked beats.
            val byPeriod = abs(lenD / p - (lenD / p).roundToInt())
            val byGrid = (dA + dB) / p
            val lenErr = min(byPeriod, byGrid)
            val nBeats = if (byGrid <= byPeriod) max(1, grid.beatsBetween(a.toDouble(), b)) else max(1, (lenD / p).roundToInt())
            val posScore = exp(-(dA / p / 0.15).pow(2))
            val barFactor = when {
                nBeats % 32 == 0 -> 1.0
                nBeats % 16 == 0 -> 0.9
                nBeats % 4 == 0 -> 0.8
                nBeats % 2 == 0 -> 0.55
                else -> 0.4
            }
            beatScore = exp(-(lenErr / 0.1).pow(2)) * (0.4 + 0.6 * barFactor) * (0.7 + 0.3 * posScore)
            beats = nBeats
        }
        val lenI = lenD.roundToInt()
        val (timbre, harmony, _) = componentMeans(a, lenI)
        val half = max(1, (0.5 / f.hopSeconds).roundToInt())
        val b = a + lenI
        val beforeB = meanDb(b - half, b)
        val afterA = meanDb(a, a + half)
        val beforeA = meanDb(a - half, a)
        val afterB = meanDb(b, b + half)
        // The listener hears "before B" followed by "after A". The seam is natural when the level
        // leading into the jump matches the level that originally led into A.
        val seamDiff = abs(beforeB - beforeA)
        val consistency = if (afterB > -119) abs(afterB - afterA) else seamDiff
        val energy = exp(-(0.7 * seamDiff + 0.3 * consistency) / 3.0)
        var penalty = 1.0
        val reasons = ArrayList<String>()
        if (beforeB < silenceDb || afterA < silenceDb) {
            penalty *= 0.5; reasons += "the seam falls in near-silence"
        }
        if (b > f.frames * 0.85) {
            val trend = meanDb(b - (10 / f.hopSeconds).toInt(), b - (5 / f.hopSeconds).toInt()) - beforeB
            if (trend > 6) { penalty *= 0.75; reasons += "B sits inside the fade-out" }
        }
        if (seamDiff > 4) {
            penalty *= 1.0 - min(0.4, (seamDiff - 4) / 20); reasons += "loudness jumps at the seam"
        }
        val lenSec = lenD * f.hopSeconds
        val lengthScore = sqrt(((lenSec - config.minLoopSeconds) / 60.0).coerceIn(0.0, 1.0))
        val bd = ScoreBreakdown(timbre, harmony, energy, 0.0, beatScore, lengthScore, penalty)
        val pre = (0.30 * timbre + 0.20 * harmony + 0.10 * energy + 0.10 * beatScore + 0.10 * lengthScore + 0.20 * best) * penalty
        return RefinedCandidate(a, lenD, bd, pre, beats, seamDiff, reasons.joinToString(", "))
    }
}

internal data class SeamAlignment(val shift: Long, val correlation: Double, val levelDiffDb: Double)

/** Sample-level alignment of loop start A against loop end B by normalised cross-correlation. */
internal class SeamRefiner(private val source: PcmSource, maxShiftFrames: Int) {
    private val sr = source.sampleRate
    private val maxShift = maxShiftFrames.coerceAtMost(sr / 20)
    private val win = (sr * 0.04).toInt()

    fun align(a: Long, b: Long): SeamAlignment {
        val regionB = source.readRegion(b - win / 2, win).toMono(source.channels)
        val startA = a - maxShift - win / 2
        val regionA = source.readRegion(startA.coerceAtLeast(0), 2 * maxShift + win).toMono(source.channels)
        val padA = (0 - startA).coerceAtLeast(0).toInt() // frames missing at file start
        if (regionB.size < win) return SeamAlignment(0, 0.0, 0.0)
        fun corrAt(shift: Int): Double {
            val off = maxShift + shift - padA
            if (off < 0 || off + win > regionA.size) return -2.0
            return Crossfade.correlation(regionB, regionA, 0, off, win)
        }
        var best = -2.0; var bestShift = 0
        var s = -maxShift
        while (s <= maxShift) { val v = corrAt(s); if (v > best) { best = v; bestShift = s }; s += 4 }
        for (d in -4..4) { val v = corrAt(bestShift + d); if (v > best) { best = v; bestShift += d } }
        if (best < -1.5) return SeamAlignment(0, 0.0, 0.0)
        val off = maxShift + bestShift - padA
        val level = rmsDb(regionB) - rmsDb(regionA, off, win)
        return SeamAlignment(bestShift.toLong(), best, level)
    }
}

/** Where the song ends: its last audible sound, not trailing silence (used by AutoMix). */
object UsableLength {
    /** Trailing silence shorter than this is part of the song. */
    const val MIN_TRAILING_SILENCE_S = 0.3

    fun silenceDb(f: AudioFeatures): Float {
        val sorted = f.rmsDb.copyOf().also { it.sort() }
        val loud = sorted[(sorted.size * 0.95).toInt().coerceAtMost(sorted.size - 1)]
        return max(-65f, loud - 45f)
    }

    /** Index of the last hop above the silence level (−1 if the file is silent). */
    fun lastAudibleHop(f: AudioFeatures): Int {
        if (f.frames == 0) return -1
        val th = silenceDb(f)
        for (i in f.frames - 1 downTo 0) if (f.rmsDb[i] > th) return i
        return -1
    }

    fun usableFrames(f: AudioFeatures, totalFrames: Long, hopFrames: Double, windowFrames: Int): Long {
        val last = lastAudibleHop(f)
        if (last < 0) return 0
        val endOfSound = (last * hopFrames + windowFrames).roundToLong()
        val trailing = (totalFrames - endOfSound).toDouble() / (hopFrames / f.hopSeconds)
        return if (trailing >= MIN_TRAILING_SILENCE_S) endOfSound.coerceAtMost(totalFrames) else totalFrames
    }
}
