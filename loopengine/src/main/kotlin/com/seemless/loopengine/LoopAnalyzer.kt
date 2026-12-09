package com.seemless.loopengine

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sqrt

/** Shortest loop Smart Loop offers, in seconds: anything shorter is a stutter, not a loop of the song. */
const val MIN_LOOP_SECONDS = 8.0

data class LoopAnalysisConfig(
    /** Shortest loop in seconds. There is no minimum share of the song: the longest good loop wins. */
    val minLoopSeconds: Double = MIN_LOOP_SECONDS,
    /** Candidates below this compatibility are not recommended. */
    val minAcceptableScore: Double = 0.70,
    val maxCandidates: Int = 3,
    /**
     * Thorough search: every analysis frame is a possible A or B instead of beats and onsets only.
     * Several times slower; offered when the normal search finds nothing.
     */
    val exhaustive: Boolean = false,
    /** Files longer than this are analysed up to this point only. */
    val maxAnalysisSeconds: Double = 40 * 60.0,
)

/**
 * Smart Loop analysis (algorithm version 3). Finds loop regions A→B inside a song: the intro
 * 0..A plays once, A..B repeats, B..end is the outro.
 *
 * Design (independent implementation; the overall method follows the published approach of
 * PyMusicLooper, MIT licence: beat-anchored candidate pairs, bidirectional chroma similarity,
 * loudness-jump penalties and joint sample-level refinement of both loop points):
 *  1. One streaming decode: mono, anti-aliased decimation to ~22 kHz, 2048-point frames every 512
 *     samples (~23 ms): level, band energies (timbre), chroma (harmony), onset strength. Loudness for
 *     normalisation is measured in the same pass.
 *  2. Usable length T: the song up to its last audible sound (trailing silence of 0.3 s or more is
 *     not counted; the intro and quiet passages inside the song always count).
 *  3. Possible loop points: tracked beats, onset peaks and a ~90 ms grid (thorough search: every frame).
 *  4. Every pair (A, B) at least [MIN_LOOP_SECONDS] apart is considered; the two points must be the
 *     same musical moment (near-identical pitch-class profile, level within 3.5 dB).
 *  5. Scoring: what follows A against what follows B and what precedes A against what precedes B
 *     (weighted toward the boundary; chroma, band energies, onset pattern), loudness jumps over 0.2 s
 *     and 1 s, rhythmic fit of the loop length to the beat grid.
 *  6. The best pairs are refined to the sample on re-decoded audio: waveform cross-correlation, then a
 *     joint search of A and B (±5 ms) minimising the step and slope change at the jump in every
 *     channel. Residual clicks lower the score.
 *  7. Up to three distinct loops whose harmony around A and B is clearly alike (not just the same key)
 *     and whose score reaches [LoopAnalysisConfig.minAcceptableScore]. Of those good loops the longest
 *     is recommended first (no minimum share of the song). If none qualifies: "No suitable loop found."
 */
class LoopAnalyzer(private val config: LoopAnalysisConfig = LoopAnalysisConfig()) {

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
            val hop = frameSize / 4
            val maxFrames = (config.maxAnalysisSeconds * sr).roundToLong()
            val total = source.totalFrames
            val analysedFrames = if (total > 0) min(total, maxFrames) else maxFrames

            val extractor = FeatureExtractor(ar, frameSize, hop)
            val decimator = Decimator(decim)
            val chunk = 8192
            val buf = FloatArray(chunk * ch)
            val mono = FloatArray(chunk)
            val dec = FloatArray(chunk)
            var read = 0L
            var truncated = false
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
                if (total > 0) progress.onProgress((0.6 * read / analysedFrames).toFloat().coerceAtMost(0.6f))
                if (read >= maxFrames) { truncated = total < 0 || total > maxFrames; break }
            }
            val f = extractor.finish()
            val loudness = if (truncated) null else meter.result()
            val totalFrames = if (total > 0) total else read
            val waveform = buildWaveform(f)
            val hopFrames = hop.toDouble() * decim
            val toSource = { h: Double -> ((h * hop + frameSize / 2.0) * decim).roundToLong() }
            val usableHops = UsableLength.lastAudibleHop(f) + 1
            val usableFrames = if (usableHops <= 0) 0L else UsableLength.usableFrames(f, totalFrames, hopFrames, frameSize * decim)

            fun result(outcome: LoopAnalysisOutcome, cands: List<LoopCandidate>, grid: BeatGrid?, message: String?) = LoopAnalysisResult(
                outcome = outcome, candidates = cands, sampleRate = sr, channels = ch, totalFrames = totalFrames,
                tempoBpm = grid?.takeIf { it.isReliable }?.bpm, tempoConfidence = grid?.confidence ?: 0.0,
                waveform = waveform, waveformHopSeconds = f.hopSeconds * waveformPool(f.frames),
                analysisMillis = System.currentTimeMillis() - t0, message = message, truncated = truncated,
                loudness = loudness, usableFrames = usableFrames, exhaustive = config.exhaustive,
            )

            if (f.frames < 64 || usableFrames < ceil(config.minLoopSeconds * sr).toLong() + sr) {
                return result(LoopAnalysisOutcome.NO_SUITABLE_LOOP, emptyList(), null, "The track is too short for a loop.")
            }
            if (cancel.isCancelled()) throw AnalysisCancelledException()
            val grid = BeatTracker.track(f)
            progress.onProgress(0.65f)

            val search = PairSearch(f, grid, config, cancel, usableHops)
            val scored = search.search { p -> progress.onProgress(0.65f + 0.2f * p) }
            if (scored.isEmpty()) {
                return result(LoopAnalysisOutcome.NO_SUITABLE_LOOP, emptyList(), grid, NO_LONG_LOOP_MESSAGE)
            }

            // sample-level refinement of the best pairs, on re-decoded audio
            val refiner = SampleRefiner(source, sr, ch)
            val minFrames = ceil(config.minLoopSeconds * sr).toLong()
            val finals = ArrayList<LoopCandidate>()
            val top = scored.take(MAX_REFINED)
            for ((i, p) in top.withIndex()) {
                if (cancel.isCancelled()) throw AnalysisCancelledException()
                val a = toSource(p.a.toDouble())
                val b = toSource(p.b.toDouble())
                if (a < 0 || b >= totalFrames - 1 || b - a < minFrames) continue
                val seam = refiner.refine(a, b)
                val start = seam.start
                val end = seam.end
                if (end - start < minFrames || start < 0 || end > totalFrames) continue
                val seamScore = (0.6 * seam.correlation.coerceIn(0.0, 1.0) + 0.4 * exp(-seam.crackle / 0.05)).coerceIn(0.0, 1.0)
                val crackPenalty = 0.06 * (min(1.0, seam.crackle / 0.15)).pow(2)
                val score = (0.88 * p.score + 0.12 * seamScore - crackPenalty).coerceIn(0.0, 1.0)
                val coverage = (end - start).toDouble() / usableFrames
                val agreement = if (max(p.ahead, p.behind) > 1e-9) min(p.ahead, p.behind) / max(p.ahead, p.behind) else 0.0
                val confidence = (0.4 * agreement + 0.3 * seam.correlation.coerceIn(0.0, 1.0) +
                    0.3 * (if (grid.isReliable) grid.confidence.coerceIn(0.0, 1.0) else 0.3)).coerceIn(0.0, 1.0)
                val loopMs = (end - start) * 1000 / sr
                val xf = if (seam.correlation >= 0.9 && seam.crackle < 0.02) 6 else Crossfade.recommendedMs(seam.correlation, loopMs)
                val bd = ScoreBreakdown(
                    timbre = p.timbre, harmony = p.harmony, energy = p.energy, seam = seamScore,
                    beat = p.rhythm, length = coverage.coerceIn(0.0, 1.0), penalty = 1.0 - p.loudnessPenalty - crackPenalty,
                )
                finals += LoopCandidate(
                    startFrame = start, endFrame = end, sampleRate = sr, score = score, breakdown = bd,
                    seamCorrelation = seam.correlation, crossfadeMs = xf, beats = p.beats,
                    explanation = explain(p, grid, seam, coverage, xf),
                    coverage = coverage, confidence = confidence,
                )
                progress.onProgress(0.85f + 0.15f * (i + 1) / top.size)
            }
            val chosen = select(finals.filter { it.breakdown.harmony >= MIN_CONTEXT_HARMONY })
            val accepted = chosen.filter { it.score >= config.minAcceptableScore }
            return if (accepted.isEmpty()) result(LoopAnalysisOutcome.NO_SUITABLE_LOOP, emptyList(), grid, NO_LONG_LOOP_MESSAGE)
            else result(LoopAnalysisOutcome.FOUND, accepted, grid, null)
        }
    }

    /**
     * Longest good loop first (see [longestGoodOrder]); candidates must differ by more than 1 s at A or B.
     */
    private fun select(all: List<LoopCandidate>): List<LoopCandidate> {
        if (all.isEmpty()) return emptyList()
        val sorted = longestGoodOrder(all.filter { it.score >= config.minAcceptableScore })
        val out = ArrayList<LoopCandidate>()
        for (c in sorted) {
            val sr = c.sampleRate.toDouble()
            if (out.all { o -> abs(c.startFrame - o.startFrame) / sr > 1.0 || abs(c.endFrame - o.endFrame) / sr > 1.0 }) out += c
            if (out.size == config.maxCandidates) break
        }
        return out
    }

    private fun explain(p: ScoredPair, grid: BeatGrid, seam: SampleSeam, coverage: Double, xfMs: Int): String {
        val parts = ArrayList<String>()
        parts += "Repeats ${pct(coverage)} of the song"
        val beats = p.beats
        if (beats != null && grid.isReliable) {
            val bpm = grid.bpm.roundToInt()
            parts += if (beats % 4 == 0) "${beats / 4} bars at about $bpm BPM" else "$beats beats at about $bpm BPM"
        } else parts += "No steady beat, matched on harmony and sound"
        parts += "Harmony ${pct(p.harmony)} and sound ${pct(p.timbre)} alike around A and B"
        parts += if (seam.correlation >= 0.9) "The waveforms continue across the jump (${"%.2f".format(seam.correlation)})"
        else "Joined with a $xfMs ms crossfade"
        parts += "Level change at the jump ${"%.1f".format(p.levelJumpDb)} dB"
        return parts.joinToString(". ") + "."
    }

    private fun pct(v: Double) = "${(v * 100).roundToInt()}%"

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

    companion object {
        const val NO_LONG_LOOP_MESSAGE = "No suitable loop found."
        /**
         * Orders good loops longest first. Loops almost as long as the longest remaining one (within 3 %
         * or half a second) count as the same length, and among those the better score goes first.
         */
        fun longestGoodOrder(good: List<LoopCandidate>): List<LoopCandidate> {
            fun len(c: LoopCandidate) = (c.endFrame - c.startFrame).toDouble() / c.sampleRate
            val left = good.sortedWith(compareByDescending<LoopCandidate> { len(it) }.thenByDescending { it.score }).toMutableList()
            val out = ArrayList<LoopCandidate>(left.size)
            while (left.isNotEmpty()) {
                val longest = len(left.first())
                val pick = left.filter { len(it) >= longest * 0.97 - 0.5 }.maxBy { it.score }
                left.remove(pick); out += pick
            }
            return out
        }
        /** How many of the best pairs are refined to the sample. */
        const val MAX_REFINED = 24
    }
}

/** Where the song ends: its last audible sound, not trailing silence. */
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

internal class ScoredPair(
    val a: Int, val b: Int,
    val score: Double, val ahead: Double, val behind: Double,
    val harmony: Double, val timbre: Double, val energy: Double, val rhythm: Double,
    val loudnessPenalty: Double, val levelJumpDb: Double, val beats: Int?,
)

/** Candidate generation and frame-level scoring of loop pairs. */
/** Cosine equivalent of a chroma distance of 15 % (unit vectors: |a−b|² = 2 − 2cos). */
internal const val POINT_COS = 1.0 - 0.15 * 0.15 / 2

/**
 * The harmony around A and B (best direction, weighted toward the jump) must be at least this alike.
 * Two different sections in the same key (a verse and a chorus) reach about 0.75–0.8; a real repeat of
 * the same music is well above 0.85.
 */
internal const val MIN_CONTEXT_HARMONY = 0.82

internal class PairSearch(
    private val f: AudioFeatures,
    private val grid: BeatGrid,
    private val config: LoopAnalysisConfig,
    private val cancel: CancellationSignal,
    private val usableHops: Int,
) {
    private val nb = f.bandCount
    private val silence = UsableLength.silenceDb(f)
    private val bandFloor: Float = run { var mx = -200f; for (v in f.bandsDb) if (v > mx) mx = v; mx - 80f }
    private val minLen = max(2, ceil(config.minLoopSeconds / f.hopSeconds).toInt())
    /** Comparison window on each side of a loop point: ~12 beats, 2–8 s. */
    private val window: Int = run {
        val sec = if (grid.isReliable) 12 * grid.periodHops * f.hopSeconds else 6.0
        (sec.coerceIn(2.0, 8.0) / f.hopSeconds).roundToInt().coerceAtMost(max(8, f.frames / 4))
    }
    private val weights = DoubleArray(window) { k -> (max(2.0, window / 12.0)).pow(1.0 - k.toDouble() / max(1, window - 1)) }
    private val powerCsum = DoubleArray(f.frames + 1).also { cs -> for (i in 0 until f.frames) cs[i + 1] = cs[i] + 10.0.pow(f.rmsDb[i] / 10.0) }
    private val onsetNorm: FloatArray = run {
        val s = f.onset.copyOf().also { it.sort() }
        val ref = max(1e-6f, s[(s.size * 0.95).toInt().coerceAtMost(s.size - 1)])
        FloatArray(f.frames) { (f.onset[it] / ref).coerceAtMost(2f) }
    }

    /** Candidate loop points in hops. */
    private fun positions(): IntArray {
        val end = usableHops
        if (config.exhaustive) {
            val step = if (end > 16000) 2 else 1
            return IntArray((end + step - 1) / step) { it * step }
        }
        val set = java.util.TreeSet<Int>()
        for (b in grid.beats) if (b in 0 until end) set += b
        // a regular grid (~90 ms) so music without a clear beat still gets candidates
        val gridStep = max(2, (0.09 / f.hopSeconds).roundToInt())
        var g = 0
        while (g < end) { set += g; g += gridStep }
        // onset peaks: local maxima above the median, at least ~70 ms apart
        val sorted = f.onset.copyOf().also { it.sort() }
        val median = sorted[sorted.size / 2]
        val gap = max(2, (0.07 / f.hopSeconds).roundToInt())
        var last = -gap
        for (i in 1 until min(end, f.frames - 1)) {
            val o = f.onset[i]
            if (o > median && o >= f.onset[i - 1] && o > f.onset[i + 1] && i - last >= gap) { set += i; last = i }
        }
        set += 0
        return set.toIntArray()
    }

    private fun silent(i: Int) = f.rmsDb[i] < silence

    private fun chromaDot(i: Int, j: Int): Double {
        var d = 0.0
        val bi = i * 12; val bj = j * 12
        for (k in 0 until 12) d += f.chroma[bi + k] * f.chroma[bj + k]
        return d
    }

    /** Cosine similarity of the pitch-class profiles (silence matches only silence). */
    private fun harmonySim(i: Int, j: Int): Double {
        val si = silent(i); val sj = silent(j)
        if (si && sj) return 1.0
        if (si || sj) return 0.0
        return chromaDot(i, j).coerceIn(0.0, 1.0)
    }

    /** Band energies smoothed over ~0.12 s, so single transients do not dominate the comparison of sound colour. */
    private val smoothBands: FloatArray = run {
        val w = max(1, (0.06 / f.hopSeconds).roundToInt())
        val out = FloatArray(f.frames * nb)
        for (b in 0 until nb) {
            var sum = 0.0; var cnt = 0
            for (i in 0 until min(f.frames, w + 1)) { sum += max(f.bandsDb[i * nb + b], bandFloor); cnt++ }
            for (i in 0 until f.frames) {
                out[i * nb + b] = (sum / cnt).toFloat()
                val add = i + w + 1; val rem = i - w
                if (add < f.frames) { sum += max(f.bandsDb[add * nb + b], bandFloor); cnt++ }
                if (rem >= 0) { sum -= max(f.bandsDb[rem * nb + b], bandFloor); cnt-- }
            }
        }
        out
    }

    private fun timbreSim(i: Int, j: Int): Double {
        var d = 0.0
        val bi = i * nb; val bj = j * nb
        for (b in 0 until nb) d += abs(smoothBands[bi + b] - smoothBands[bj + b])
        return exp(-(d / nb) / 10.0)
    }

    /** Weighted similarity of the frames following (dir = +1) or preceding (dir = −1) two loop points. */
    private fun direction(a: Int, b: Int, dir: Int, out: DoubleArray) {
        var wsum = 0.0; var h = 0.0; var t = 0.0; var o = 0.0
        var used = 0
        for (k in 0 until window) {
            val i = if (dir > 0) a + k else a - 1 - k
            val j = if (dir > 0) b + k else b - 1 - k
            if (i < 0 || j < 0 || i >= f.frames || j >= f.frames) break
            val w = weights[k]
            h += w * harmonySim(i, j)
            t += w * timbreSim(i, j)
            o += w * (1.0 - min(1.0, abs(onsetNorm[i] - onsetNorm[j]).toDouble()))
            wsum += w; used++
        }
        // windows clipped by the file's start or end: count missing frames as dissimilar, but only
        // when less than a quarter of the window is available
        if (used < window / 4 || wsum <= 0) { out[0] = 0.0; out[1] = 0.0; out[2] = 0.0; return }
        out[0] = h / wsum; out[1] = t / wsum; out[2] = o / wsum
    }

    private fun meanDb(from: Int, to: Int): Double? {
        val a = from.coerceIn(0, f.frames); val b = to.coerceIn(0, f.frames)
        if (b <= a) return null
        return 10 * log10((powerCsum[b] - powerCsum[a]) / (b - a) + 1e-12)
    }

    private fun quadPenalty(db: Double, cap: Double, ref: Double) = cap * min(1.0, max(0.0, db) / ref).pow(2)

    fun search(progress: (Float) -> Unit): List<ScoredPair> {
        val pos = positions()
        if (minLen <= 0 || pos.isEmpty()) return emptyList()
        // 1. pairs long enough, prefiltered on the harmony and level at the two points
        val keep = if (config.exhaustive) 30000 else 15000
        val heap = java.util.PriorityQueue<LongArray>(compareByDescending { Double.fromBits(it[2]) })
        var considered = 0L
        for ((ia, a) in pos.withIndex()) {
            if (cancel.isCancelled()) throw AnalysisCancelledException()
            if (a + minLen >= usableHops) break
            if (silent(a)) continue
            for (ib in pos.size - 1 downTo ia + 1) {
                val b = pos[ib]
                if (b - a < minLen) break
                if (b >= f.frames || silent(b)) continue
                considered++
                // the two points must be the same musical moment: near-identical pitch-class profile
                // (distance at most 15 % of the vector, cosine ≥ ~0.989) and level within 3.5 dB
                val cd = chromaDot(a, b)
                if (cd < POINT_COS) continue
                val ld = abs(f.rmsDb[a] - f.rmsDb[b])
                if (ld > 3.5) continue
                // the best-matching points, with longer pairs favoured so the longest good loop is kept
                val cost = (1.0 - cd) * 10 + ld / 3.5 - 0.5 * (b - a).toDouble() / usableHops
                if (heap.size < keep) heap += longArrayOf(a.toLong(), b.toLong(), cost.toRawBits())
                else if (cost < Double.fromBits(heap.peek()[2])) { heap.poll(); heap += longArrayOf(a.toLong(), b.toLong(), cost.toRawBits()) }
            }
            if (ia % 32 == 0) progress(0.5f * ia / pos.size)
        }
        // 2. score every remaining pair
        val ahead = DoubleArray(3); val behind = DoubleArray(3)
        val bw = max(2, (0.2 / f.hopSeconds).roundToInt())
        val mw = max(4, (1.0 / f.hopSeconds).roundToInt())
        val out = ArrayList<ScoredPair>(heap.size)
        var n = 0
        val total = heap.size
        for (e in heap) {
            if (++n % 512 == 0) { if (cancel.isCancelled()) throw AnalysisCancelledException(); progress(0.5f + 0.5f * n / total) }
            val a = e[0].toInt(); val b = e[1].toInt()
            direction(a, b, +1, ahead); direction(a, b, -1, behind)
            // loudness jump just after and just before the two points (0.2 s)
            val post = run { val x = meanDb(a, a + bw); val y = meanDb(b, b + bw); if (x != null && y != null) abs(x - y) else null }
            val pre = run { val x = meanDb(a - bw, a); val y = meanDb(b - bw, b); if (x != null && y != null) abs(x - y) else null }
            val aheadScore = max(0.0, 0.75 * ahead[0] + 0.20 * ahead[1] + 0.05 * ahead[2] - quadPenalty(post ?: pre ?: 0.0, 0.08, 3.5))
            val behindScore = max(0.0, 0.75 * behind[0] + 0.20 * behind[1] + 0.05 * behind[2] - quadPenalty(pre ?: post ?: 0.0, 0.08, 3.5))
            val best = max(aheadScore, behindScore); val other = min(aheadScore, behindScore)
            // the heard transition is "before B" → "after A": a loud body falling into a quiet start is a cliff
            val cliff = run {
                val beforeB = meanDb(b - mw, b); val afterA = meanDb(a, a + mw); val afterB = meanDb(b, b + mw)
                if (beforeB == null || afterA == null) 0.0
                else if (afterB != null) min(abs(beforeB - afterA), abs(afterB - afterA)) else abs(beforeB - afterA)
            }
            val cliffPenalty = quadPenalty(cliff, 0.12, 5.0)
            val rhythm: Double
            val beats: Int?
            if (grid.isReliable && grid.periodHops > 0) {
                val lenBeats = (b - a) / grid.periodHops
                val r = lenBeats.roundToInt()
                val onGrid = exp(-abs(lenBeats - r) / 0.08)
                val onBeat = exp(-(grid.distanceToBeat(a.toDouble()) + grid.distanceToBeat(b.toDouble())) / (grid.periodHops * 0.25))
                rhythm = 0.5 * onGrid + 0.3 * onBeat + 0.2 * (if (r % 4 == 0) 1.0 else 0.0)
                beats = r
            } else { rhythm = 0.5; beats = null }
            val core = 0.94 * best + 0.06 * other
            val score = (0.85 * core + 0.15 * rhythm - cliffPenalty).coerceIn(0.0, 1.0)
            val dirH = if (aheadScore >= behindScore) ahead else behind
            out += ScoredPair(
                a, b, score, aheadScore, behindScore,
                harmony = dirH[0], timbre = dirH[1], energy = exp(-cliff / 3.0), rhythm = rhythm,
                loudnessPenalty = cliffPenalty, levelJumpDb = max(post ?: 0.0, pre ?: 0.0), beats = beats,
            )
        }
        // 3. good pairs first, longest first among them (the refined score moves a little, hence the
        // margin), then the rest by score; near-duplicates (within ~50 ms at both points) removed
        val margin = config.minAcceptableScore - 0.05
        out.sortWith(compareByDescending<ScoredPair> { it.score >= margin }
            .thenByDescending { if (it.score >= margin) it.b - it.a else 0 }
            .thenByDescending { it.score })
        val dedup = ArrayList<ScoredPair>()
        val tol = max(1, (0.05 / f.hopSeconds).roundToInt())
        for (p in out) {
            if (dedup.none { abs(it.a - p.a) <= tol && abs(it.b - p.b) <= tol }) dedup += p
            if (dedup.size >= 4 * LoopAnalyzer.MAX_REFINED) break
        }
        return dedup
    }
}

internal class SampleSeam(val start: Long, val end: Long, val correlation: Double, val crackle: Double)

/**
 * Refines A and B to the sample on the decoded audio: first B is shifted (±~11 ms) so the waveform
 * leading into the jump lines up with the waveform at A; then A and B are moved together (±5 ms, loop
 * length unchanged) and, if a step remains, independently (±3 ms) to minimise the worst channel's jump
 * in level and slope.
 */
internal class SampleRefiner(private val source: PcmSource, private val sr: Int, private val ch: Int) {
    private val maxLag = min(512, max(1, sr / 80))
    private val half = 1024
    private val radius = max(1, sr / 200)
    private val drift = max(1, 3 * sr / 1000)
    private val pad = maxLag + half + radius + drift + 8

    fun refine(a: Long, b: Long): SampleSeam {
        val aFrom = (a - pad).coerceAtLeast(0)
        val bFrom = (b - pad).coerceAtLeast(0)
        val len = 2 * pad
        val ra = source.readRegion(aFrom, len)
        val rb = source.readRegion(bFrom, len)
        val na = ra.size / ch; val nb = rb.size / ch
        fun ya(frame: Long, c: Int): Double { val i = (frame - aFrom).toInt(); return if (i in 0 until na) ra[i * ch + c].toDouble() else 0.0 }
        fun yb(frame: Long, c: Int): Double { val i = (frame - bFrom).toInt(); return if (i in 0 until nb) rb[i * ch + c].toDouble() else 0.0 }
        fun ma(frame: Long): Double { var s = 0.0; for (c in 0 until ch) s += ya(frame, c); return s / ch }
        fun mb(frame: Long): Double { var s = 0.0; for (c in 0 until ch) s += yb(frame, c); return s / ch }

        // stage 1: align the waveform before B with the waveform before A
        var e = b
        var corr = 0.0
        run {
            var ta = 0.0; for (k in -half until half) ta += ma(a + k)
            val mean = ta / (2 * half)
            var tn = 0.0; for (k in -half until half) { val v = ma(a + k) - mean; tn += v * v }
            if (tn < 1e-9) return@run
            var best = -2.0; var bestLag = 0
            for (lag in -maxLag..maxLag) {
                var dot = 0.0; var sn = 0.0; var sm = 0.0
                for (k in -half until half) sm += mb(b + lag + k)
                val m2 = sm / (2 * half)
                for (k in -half until half) {
                    val x = ma(a + k) - mean; val y = mb(b + lag + k) - m2
                    dot += x * y; sn += y * y
                }
                val c = if (sn > 1e-12) dot / sqrt(tn * sn) else 0.0
                if (c > best) { best = c; bestLag = lag }
            }
            corr = best
            if (best >= 0.5) e = b + bestLag
        }
        var peak = 1e-9
        for (v in ra) peak = max(peak, abs(v.toDouble()))
        for (v in rb) peak = max(peak, abs(v.toDouble()))

        // cost of jumping from frame e−1 (B side) to frame s (A side)
        fun cost(s: Long, en: Long): Double {
            var worst = 0.0
            for (c in 0 until ch) {
                val ym2 = yb(en - 2, c); val ym1 = yb(en - 1, c); val ye = yb(en, c)
                val ys1 = ya(s - 1, c); val y0 = ya(s, c); val yp1 = ya(s + 1, c)
                val curvature = max(abs(y0 - 2 * ym1 + ym2), abs(yp1 - 2 * y0 + ym1))
                val continuation = 0.5 * (abs(y0 - ye) + abs(ys1 - ym1))
                worst = max(worst, (curvature + continuation) / peak)
            }
            return worst
        }
        var bestS = a; var bestE = e; var bestCost = cost(a, e)
        for (k in -radius..radius) {
            val s = a + k; val en = e + k
            if (s < 1) continue
            val c = cost(s, en) + 1e-4 * (abs(k).toDouble() / radius)
            if (c < bestCost) { bestCost = c; bestS = s; bestE = en }
        }
        if (bestCost > 0.01) {
            val baseLen = e - a
            var cs = bestS; var ce = bestE; var cc = bestCost
            var s = a - radius
            while (s <= a + radius) {
                if (s >= 1) {
                    var en = s + baseLen - drift
                    while (en <= s + baseLen + drift) {
                        val c = cost(s, en) + 2e-3 * abs((en - s) - baseLen).toDouble() / drift
                        if (c < cc) { cc = c; cs = s; ce = en }
                        en += 4
                    }
                }
                s += 4
            }
            for (s2 in cs - 4..cs + 4) for (e2 in ce - 4..ce + 4) {
                if (s2 < 1 || abs((e2 - s2) - baseLen) > drift) continue
                val c = cost(s2, e2) + 2e-3 * abs((e2 - s2) - baseLen).toDouble() / drift
                if (c < bestCost) { bestCost = c; bestS = s2; bestE = e2 }
            }
        }
        return SampleSeam(bestS, bestE, corr.coerceIn(-1.0, 1.0), crackle(bestS, bestE, ::ya, ::yb, peak))
    }

    /** Jump curvature above the music's own (95th percentile over 64 samples either side), relative to peak. */
    private fun crackle(s: Long, e: Long, ya: (Long, Int) -> Double, yb: (Long, Int) -> Double, peak: Double): Double {
        var worst = 0.0
        for (c in 0 until ch) {
            val jump = max(abs(ya(s, c) - 2 * yb(e - 1, c) + yb(e - 2, c)), abs(ya(s + 1, c) - 2 * ya(s, c) + yb(e - 1, c))) / peak
            val natural = ArrayList<Double>(128)
            for (k in 2 until 64) natural += abs(yb(e - k, c) - 2 * yb(e - k - 1, c) + yb(e - k - 2, c)) / peak
            for (k in 1 until 63) natural += abs(ya(s + k + 1, c) - 2 * ya(s + k, c) + ya(s + k - 1, c)) / peak
            natural.sort()
            val p95 = natural[(natural.size * 0.95).toInt().coerceAtMost(natural.size - 1)]
            worst = max(worst, jump - p95)
        }
        return max(0.0, worst)
    }
}

/** Shared helpers for loop length. There is no minimum share of the song. */
object SmartLoopRules {
    /** Share of the usable song between [startFrame] and [endFrame] (shown to the user, not a rule). */
    fun coverage(startFrame: Long, endFrame: Long, usableFrames: Long): Double =
        if (usableFrames <= 0) 0.0 else (endFrame - startFrame).toDouble() / usableFrames
}

