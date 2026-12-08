package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlin.math.sin
import kotlin.math.sqrt

data class TransitionAnalysisConfig(
    /** Audio analysed at the start of the song. */
    val introSeconds: Double = 45.0,
    /** Audio analysed at the end of the song. */
    val endingSeconds: Double = 75.0,
    /** The transition may begin at most this long before the end (and never before the song's midpoint). */
    val endingWindowSeconds: Double = 45.0,
    /** Repetitions may enter the introduction at most this far after its first audible sound. */
    val maxIntroEntrySeconds: Double = 4.0,
    /** Audible music (louder than 20 dB below the song) that a transition may leave out, in total. */
    val maxSkippedAudibleSeconds: Double = 2.0,
    val minCrossfadeSeconds: Double = 0.12,
    val maxCrossfadeSeconds: Double = 12.0,
    /** Estimated quality from which a transition is offered as seamless. */
    val seamlessQuality: Double = 0.70,
    /** Below this a transition is not offered at all. */
    val minOfferQuality: Double = 0.40,
    /** Longer files are analysed at both ends only (the middle is not decoded). */
    val fullDecodeLimitSeconds: Double = 20 * 60.0,
    val maxCandidates: Int = 3,
)

/**
 * Finds how the END of a song can flow back into its own BEGINNING, so the whole song can repeat
 * without an audible restart. It never looks for a section inside the song to repeat: the
 * transition always starts in the ending and lands in the introduction.
 *
 * Pipeline:
 *  1. One decoding pass: a whole-song level/peak envelope and stereo image, plus decimated mono
 *     audio (≈22 kHz) of the first [TransitionAnalysisConfig.introSeconds] and the last
 *     [TransitionAnalysisConfig.endingSeconds].
 *  2. Boundaries: leading/trailing silence, fade-in, fade-out or long final decay.
 *  3. For each end: spectral features, tempo and beat grid (refined to sample-accurate onsets),
 *     downbeat phase, and key (Krumhansl–Kessler profiles).
 *  4. Candidate transitions (where the ending starts to give way, where the introduction enters,
 *     how long they overlap). With matching tempos the introduction's beats are placed exactly
 *     on the ending's beat grid, bar lines aligned.
 *  5. Feature scoring: timbre, harmony/key, loudness continuity, rhythm, clashing transients,
 *     how much audible music would be skipped, stereo image.
 *  6. Each promising candidate is rendered from the decoded audio with both crossfade shapes and
 *     measured: loudness path through the overlap (dips from phase cancellation, bumps from
 *     summing), and silence.
 *  7. The best, mutually different candidates are returned; honest NONE/BEST_AVAILABLE outcomes
 *     when nothing reaches seamless quality.
 */
class TransitionAnalyzer(private val config: TransitionAnalysisConfig = TransitionAnalysisConfig()) {

    fun interface Progress {
        fun onProgress(fraction: Float)
    }

    fun analyze(
        factory: PcmSourceFactory,
        cancel: CancellationSignal = CancellationSignal.NONE,
        progress: Progress = Progress { },
    ): TransitionAnalysisResult {
        val t0 = System.currentTimeMillis()
        factory.open().use { source ->
            val sr = source.sampleRate
            val ch = source.channels
            require(sr > 0 && ch > 0) { "Invalid audio format" }
            val songDecoder = SongDecoder(source, config, cancel, progress)
            val decoded = songDecoder.decode()
            val loudness = songDecoder.loudness
            progress.onProgress(0.75f)
            val total = decoded.totalFrames
            val waveform = decoded.waveform()
            fun none(msg: String, b: SongBoundaries? = null) = TransitionAnalysisResult(
                TransitionOutcome.NONE, emptyList(), sr, ch, total, b, null, null, null, null,
                waveform, SongDecoder.ENV_SECONDS, System.currentTimeMillis() - t0, message = msg, loudness = loudness,
            )
            if (total < sr * 8L) return none("The song is too short for a transition between its end and its beginning.")
            if (decoded.songLevelDb < -70) return none("The file is silent.")

            val head = decoded.head!!
            val tail = decoded.tail!!
            val ctx = SongContext(decoded, head, tail, config, sr)
            if (cancel.isCancelled()) throw AnalysisCancelledException()
            val boundaries = ctx.boundaries
            if (boundaries.contentEndFrame - boundaries.introStartFrame < sr * 6L) {
                return none("The song has too little audible music for a transition.", boundaries)
            }
            progress.onProgress(0.82f)
            val search = TransitionSearch(ctx, config, cancel)
            val scored = search.run()
            progress.onProgress(0.95f)

            val chosen = selectDiverse(scored, sr)
            val seamless = chosen.filter { it.quality >= config.seamlessQuality }
            val offered = if (seamless.isNotEmpty()) seamless.take(config.maxCandidates)
            else chosen.filter { it.quality >= config.minOfferQuality }.take(2)
            val outcome = when {
                seamless.isNotEmpty() -> TransitionOutcome.SEAMLESS
                offered.isNotEmpty() -> TransitionOutcome.BEST_AVAILABLE
                else -> TransitionOutcome.NONE
            }
            val message = when (outcome) {
                TransitionOutcome.SEAMLESS -> null
                TransitionOutcome.BEST_AVAILABLE -> "No high-quality transition was found: ${ctx.weakness(offered.first())}. " +
                    "The best available transition is offered with lower confidence; you can use it or plain repeat."
                TransitionOutcome.NONE -> "No usable transition was found: " +
                    (scored.firstOrNull()?.let { ctx.weakness(it) } ?: ctx.structuralReason()) + ". Plain repeat is the honest choice for this song."
            }
            progress.onProgress(1f)
            return TransitionAnalysisResult(
                outcome = outcome,
                loudness = loudness,
                candidates = offered,
                sampleRate = sr,
                channels = ch,
                totalFrames = total,
                boundaries = boundaries,
                introTempoBpm = ctx.headGrid.takeIf { it.reliable }?.bpm,
                endingTempoBpm = ctx.tailGrid.takeIf { it.reliable }?.bpm,
                introKey = ctx.headKey.takeIf { it.clarity >= KeyEstimate.CLEAR }?.name,
                endingKey = ctx.tailKey.takeIf { it.clarity >= KeyEstimate.CLEAR }?.name,
                waveform = waveform,
                waveformHopSeconds = SongDecoder.ENV_SECONDS,
                analysisMillis = System.currentTimeMillis() - t0,
                message = message,
            )
        }
    }

    private fun selectDiverse(sorted: List<TransitionCandidate>, sr: Int): List<TransitionCandidate> {
        val out = ArrayList<TransitionCandidate>()
        for (c in sorted) {
            val t = c.transition
            val distinct = out.all { o ->
                val u = o.transition
                val lRatio = max(t.crossfadeFrames, 1).toDouble() / max(u.crossfadeFrames, 1)
                abs(t.outStartFrame - u.outStartFrame) > sr || abs(t.inStartFrame - u.inStartFrame) > sr * 0.4 || lRatio >= 2.0 || lRatio <= 0.5
            }
            if (distinct) out += c
            if (out.size >= config.maxCandidates) break
        }
        return out
    }
}

// ============================================================================ decoding

/** Decimated mono audio of one end of the song, with its features. */
internal class EndRegion(
    /** Source frame of decimated sample 0's input. */
    val startFrame: Long,
    val mono: FloatArray,
    val decim: Int,
    val rate: Int,
) {
    private val delay = if (decim > 1) Decimator.TAPS / 2 else 0
    val frameSize = if (rate >= 16000) 2048 else 1024
    val hop = frameSize / 4
    lateinit var features: AudioFeatures

    /** Source frame of decimated sample [j]. */
    fun frameOf(j: Double): Long = startFrame + ((j + 1) * decim - 1 - delay).roundToLong()

    /** Decimated sample index of source frame [f]. */
    fun idxOf(f: Long): Double = (f - startFrame + 1 + delay).toDouble() / decim - 1

    val endIdx: Int get() = mono.size
    fun hopOf(j: Double): Double = (j - frameSize / 2.0) / hop
    fun idxOfHop(h: Double): Double = h * hop + frameSize / 2.0

    fun computeFeatures() {
        val ex = FeatureExtractor(rate, frameSize, hop)
        var i = 0
        while (i < mono.size) {
            val n = min(8192, mono.size - i)
            ex.pushBlock(mono.copyOfRange(i, i + n), n)
            i += n
        }
        features = ex.finish()
        buildPrefix()
    }

    // prefix sums over hops for fast region means
    private lateinit var pPow: DoubleArray
    private lateinit var pBands: DoubleArray
    private lateinit var pChroma: DoubleArray
    private lateinit var pOnset: DoubleArray

    private fun buildPrefix() {
        val f = features
        val n = f.frames
        val nb = f.bandCount
        pPow = DoubleArray(n + 1)
        pBands = DoubleArray((n + 1) * nb)
        pChroma = DoubleArray((n + 1) * 12)
        pOnset = DoubleArray(n + 1)
        for (h in 0 until n) {
            val pw = 10.0.pow(f.rmsDb[h] / 10.0)
            pPow[h + 1] = pPow[h] + pw
            pOnset[h + 1] = pOnset[h] + f.onset[h]
            for (b in 0 until nb) pBands[(h + 1) * nb + b] = pBands[h * nb + b] + f.bandsDb[h * nb + b]
            // power-weighted chroma so quiet hops do not dominate
            for (c in 0 until 12) pChroma[(h + 1) * 12 + c] = pChroma[h * 12 + c] + f.chroma[h * 12 + c] * sqrt(pw)
        }
    }

    /** Hop range [a, b) covering decimated samples [from, to); empty if outside. */
    private fun hops(from: Double, to: Double): IntRange {
        val n = features.frames
        val a = hopOf(from).roundToInt().coerceIn(0, n)
        val b = hopOf(to).roundToInt().coerceIn(0, n)
        return a until max(a, b)
    }

    fun levelDb(from: Double, to: Double): Double {
        val r = hops(from, to)
        if (r.isEmpty()) return -120.0
        return 10 * log10((pPow[r.last + 1] - pPow[r.first]) / (r.last + 1 - r.first) + 1e-12)
    }

    fun bands(from: Double, to: Double): DoubleArray? {
        val r = hops(from, to)
        if (r.isEmpty()) return null
        val nb = features.bandCount
        val cnt = (r.last + 1 - r.first).toDouble()
        return DoubleArray(nb) { b -> (pBands[(r.last + 1) * nb + b] - pBands[r.first * nb + b]) / cnt }
    }

    fun chroma(from: Double, to: Double): DoubleArray? {
        val r = hops(from, to)
        if (r.isEmpty()) return null
        return DoubleArray(12) { c -> pChroma[(r.last + 1) * 12 + c] - pChroma[r.first * 12 + c] }
    }

    fun onsetMean(from: Double, to: Double): Double {
        val r = hops(from, to)
        if (r.isEmpty()) return 0.0
        return (pOnset[r.last + 1] - pOnset[r.first]) / (r.last + 1 - r.first)
    }

    /** Hop-level dB level at decimated sample [j] (−120 outside). */
    fun hopLevel(j: Double): Double {
        val h = hopOf(j).roundToInt()
        return if (h in 0 until features.frames) features.rmsDb[h].toDouble() else -120.0
    }

    /** Seconds within [from, to) whose hop level exceeds [thresholdDb]. */
    fun audibleSeconds(from: Double, to: Double, thresholdDb: Double): Double {
        val r = hops(from, to)
        var n = 0
        for (h in r) if (features.rmsDb[h] > thresholdDb) n++
        return n * hop.toDouble() / rate
    }

    /**
     * Moves an approximate beat position to the sample where the energy actually rises, within
     * ±[radius] samples. Returns the input when no clear onset is there.
     */
    fun refineOnset(center: Double, radius: Int): Double {
        val w = max(16, rate / 500) // 2 ms
        val step = max(1, w / 4)
        val c = center.roundToInt()
        var best = Double.NEGATIVE_INFINITY
        var bestPos = -1
        var k = c - radius
        while (k <= c + radius) {
            if (k - w >= 0 && k + w <= mono.size) {
                var before = 1e-9; var after = 1e-9
                for (q in k - w until k) before += mono[q] * mono[q]
                for (q in k until k + w) after += mono[q] * mono[q]
                val rise = ln(after / before)
                if (rise > best) { best = rise; bestPos = k }
            }
            k += step
        }
        return if (bestPos >= 0 && best > ln(2.0)) bestPos.toDouble() else center
    }
}

internal class DecodedSong(
    val totalFrames: Long,
    val sampleRate: Int,
    val channels: Int,
    val envPeak: FloatArray,
    val envRmsDb: FloatArray,
    /** Stereo width per envelope block: 10·log10(side/mid) energy, or NaN for mono/silence. */
    val envWidthDb: FloatArray,
    val head: EndRegion?,
    val tail: EndRegion?,
    val songLevelDb: Double,
) {
    fun waveform(): ByteArray = ByteArray(envPeak.size) { i -> (sqrt(envPeak[i].toDouble().coerceIn(0.0, 1.0)) * 255).roundToInt().toByte() }

    fun widthDb(fromFrame: Long, toFrame: Long): Double? {
        val blk = (SongDecoder.ENV_SECONDS * sampleRate).toLong()
        val a = (fromFrame / blk).toInt().coerceIn(0, envWidthDb.size)
        val b = (toFrame / blk).toInt().coerceIn(a, envWidthDb.size)
        var s = 0.0; var n = 0
        for (i in a until b) if (!envWidthDb[i].isNaN()) { s += envWidthDb[i]; n++ }
        return if (n == 0) null else s / n
    }
}

internal class SongDecoder(
    private val source: PcmSource,
    private val config: TransitionAnalysisConfig,
    private val cancel: CancellationSignal,
    private val progress: TransitionAnalyzer.Progress,
) {
    companion object { const val ENV_SECONDS = 0.05 }

    private val sr = source.sampleRate
    private val ch = source.channels
    private val decim = max(1, sr / 22050)
    private val ar = sr / decim
    private val blk = (ENV_SECONDS * sr).toInt().coerceAtLeast(1)
    /** Loudness is measured in the same decoding pass (whole song only). */
    val meter = LoudnessMeter(sr, ch)
    var loudness: LoudnessResult? = null
        private set

    private class Capture(val start: Long, val end: Long, decim: Int) {
        val dec = Decimator(decim)
        val out = FloatList(1 shl 16)
        private val tmp = FloatArray(8192)
        fun push(mono: FloatArray, from: Int, count: Int) {
            var i = 0
            while (i < count) {
                val n = min(4096, count - i)
                val m = dec.process(mono.copyOfRange(from + i, from + i + n), n, tmp)
                for (k in 0 until m) out.add(tmp[k])
                i += n
            }
        }
    }

    // envelope accumulators
    private val peaks = FloatList(4096)
    private val rmsDb = FloatList(4096)
    private val widths = FloatList(4096)
    private var bPeak = 0f; private var bSq = 0.0; private var bMid = 0.0; private var bSide = 0.0; private var bN = 0

    private fun flushBlock() {
        if (bN == 0) return
        peaks.add(bPeak)
        rmsDb.add((10 * log10(bSq / bN + 1e-12)).toFloat())
        widths.add(if (ch < 2 || bMid < 1e-9 * bN) Float.NaN else (10 * log10((bSide + 1e-12) / bMid)).toFloat())
        bPeak = 0f; bSq = 0.0; bMid = 0.0; bSide = 0.0; bN = 0
    }

    fun decode(): DecodedSong {
        val known = source.totalFrames
        val headLen = (config.introSeconds * sr).toLong()
        val tailLen = (config.endingSeconds * sr).toLong()
        val head = Capture(0, headLen, decim)
        var tail: Capture? = if (known > 0) Capture(max(0, known - tailLen), Long.MAX_VALUE, decim) else null
        var captureHead = true
        val fullDecode = known <= 0 || known <= config.fullDecodeLimitSeconds * sr
        val chunk = 8192
        val buf = FloatArray(chunk * ch)
        val mono = FloatArray(chunk)
        var pos = 0L
        source.seekTo(0)

        fun run(limit: Long, envelope: Boolean) {
            while (pos < limit) {
                if (cancel.isCancelled()) throw AnalysisCancelledException()
                val want = min(chunk.toLong(), limit - pos).toInt()
                val n = source.read(buf, want)
                if (n <= 0) break
                if (envelope && fullDecode) meter.process(buf, n)
                for (f in 0 until n) {
                    var s = 0f
                    val base = f * ch
                    for (c in 0 until ch) s += buf[base + c]
                    val m = s / ch
                    mono[f] = m
                    if (envelope) {
                        val a = abs(m)
                        if (a > bPeak) bPeak = a
                        bSq += m * m
                        if (ch >= 2) {
                            val l = buf[base]; val r = buf[base + 1]
                            val mid = (l + r) * 0.5; val side = (l - r) * 0.5
                            bMid += mid * mid; bSide += side * side
                        }
                        if (++bN == blk) flushBlock()
                    }
                }
                for (cap in listOfNotNull(head.takeIf { captureHead }, tail)) {
                    val a = max(pos, cap.start)
                    val b = min(pos + n, cap.end)
                    if (b > a) cap.push(mono, (a - pos).toInt(), (b - a).toInt())
                }
                pos += n
                if (known > 0) progress.onProgress((0.7 * pos / known).toFloat().coerceAtMost(0.7f))
            }
        }

        if (fullDecode) {
            run(Long.MAX_VALUE, envelope = true)
            flushBlock()
        } else {
            // very long file: both ends only; the middle of the envelope stays empty
            run(headLen, envelope = true)
            flushBlock()
            val tailStart = known - tailLen
            val skipBlocks = ((tailStart - pos) / blk).toInt()
            repeat(max(0, skipBlocks)) { peaks.add(0f); rmsDb.add(-120f); widths.add(Float.NaN) }
            pos = pos + skipBlocks.toLong() * blk
            source.seekTo(pos)
            tail = Capture(tailStart, Long.MAX_VALUE, decim)
            run(Long.MAX_VALUE, envelope = true)
            flushBlock()
        }
        val total = if (known > 0) known else pos
        if (fullDecode) loudness = meter.result()
        if (tail == null) {
            // length was unknown: decode the ending again now that it is known
            val start = max(0, total - tailLen)
            tail = Capture(start, Long.MAX_VALUE, decim)
            captureHead = false
            source.seekTo(start)
            pos = start
            run(Long.MAX_VALUE, envelope = false)
        }
        val env = rmsDb.toArray()
        val sorted = env.filter { it > -90f }.sorted()
        val songLevel = if (sorted.isEmpty()) -120.0 else sorted[(sorted.size * 0.8).toInt().coerceAtMost(sorted.size - 1)].toDouble()
        val h = EndRegion(head.start, head.out.toArray(), decim, ar)
        val t = tail!!.let { EndRegion(it.start, it.out.toArray(), decim, ar) }
        return DecodedSong(total, sr, ch, peaks.toArray(), env, widths.toArray(), h, t, songLevel)
    }
}

// ============================================================================ musical context

internal data class FittedGrid(
    /** Beat positions (decimated samples, sample-accurate onsets where available). */
    val beats: DoubleArray,
    /** Beat period in decimated samples. */
    val period: Double,
    val bpm: Double,
    val confidence: Double,
    /** Index (into [beats]) of a downbeat; bars are every 4 beats from there. */
    val downbeatPhase: Int,
    val reliable: Boolean,
    /** False when two bar phases are about equally likely (e.g. kick on beats 1 and 3, no chords). */
    val downbeatClear: Boolean = false,
) {
    fun barPosition(beatIndex: Int): Int = ((beatIndex - downbeatPhase) % 4 + 4) % 4

    companion object {
        val NONE = FittedGrid(DoubleArray(0), 0.0, 0.0, 0.0, 0, false)
    }
}

internal data class KeyEstimate(val tonic: Int, val minor: Boolean, val clarity: Double) {
    val name: String get() = NAMES[tonic] + if (minor) " minor" else " major"
    fun sameKey(o: KeyEstimate) = tonic == o.tonic && minor == o.minor

    /** 1 = same key; related keys high; unrelated low. Neutral when either key is unclear. */
    fun compatibility(o: KeyEstimate): Double {
        val clear = min(clarity, o.clarity)
        if (clear < CLEAR) return 0.6
        val relMajor = { k: KeyEstimate -> if (k.minor) (k.tonic + 3) % 12 else k.tonic } // shared key signature
        val raw = when {
            tonic == o.tonic && minor == o.minor -> 1.0
            relMajor(this) == relMajor(o) -> 0.85
            minor == o.minor && (abs(tonic - o.tonic) == 7 || abs(tonic - o.tonic) == 5) -> 0.72
            tonic == o.tonic -> 0.6 // parallel major/minor
            else -> {
                // distance on the circle of fifths between the key signatures
                val a = relMajor(this) * 7 % 12; val b = relMajor(o) * 7 % 12
                val d = min((a - b + 12) % 12, (b - a + 12) % 12)
                max(0.05, 0.55 - 0.1 * d)
            }
        }
        val w = ((clear - CLEAR) / 0.15).coerceIn(0.0, 1.0)
        return 0.6 + (raw - 0.6) * w
    }

    companion object {
        const val CLEAR = 0.08
        val NAMES = arrayOf("C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B")
        private val MAJOR = doubleArrayOf(6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88)
        private val MINOR = doubleArrayOf(6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17)

        fun estimate(chroma: DoubleArray?): KeyEstimate {
            if (chroma == null || chroma.sum() <= 1e-9) return KeyEstimate(0, false, 0.0)
            val scores = ArrayList<Triple<Int, Boolean, Double>>()
            for (t in 0 until 12) for (m in listOf(false, true)) {
                val prof = if (m) MINOR else MAJOR
                val rot = DoubleArray(12) { prof[(it - t + 12) % 12] }
                scores += Triple(t, m, Crossfade.correlation(chroma.map { it.toFloat() }.toFloatArray(), rot.map { it.toFloat() }.toFloatArray()))
            }
            scores.sortByDescending { it.third }
            val best = scores[0]
            // clarity: margin over the best key that is not a close relative
            val second = scores.drop(1).firstOrNull { it.first != best.first || it.second == best.second }?.third ?: 0.0
            val clarity = (best.third - second).coerceAtLeast(0.0) + (best.third - 0.5).coerceAtLeast(0.0) * 0.3
            return KeyEstimate(best.first, best.second, clarity)
        }
    }
}

internal class SongContext(
    val song: DecodedSong,
    val head: EndRegion,
    val tail: EndRegion,
    val config: TransitionAnalysisConfig,
    val sr: Int,
) {
    val rate = head.rate
    val total = song.totalFrames
    val songLevel = song.songLevelDb
    val silenceDb = max(songLevel - 40, -75.0)
    val audibleDb = songLevel - 20

    val boundaries: SongBoundaries
    /** Decimated positions in the respective regions. */
    val introStart: Double
    val contentEnd: Double
    val headGrid: FittedGrid
    val tailGrid: FittedGrid
    val headKey: KeyEstimate
    val tailKey: KeyEstimate
    val tempoMatched: Boolean
    /** tail period / head period after octave correction (1 = same tempo). */
    val tempoRatio: Double
    private val onsetNormHead: Double
    private val onsetNormTail: Double

    init {
        head.computeFeatures()
        tail.computeFeatures()
        introStart = findIntroStart()
        contentEnd = findContentEnd()
        val fadeOut = findFadeOut()
        val fadeIn = findFadeIn()
        boundaries = SongBoundaries(
            introStartFrame = head.frameOf(introStart).coerceAtLeast(0),
            contentEndFrame = tail.frameOf(contentEnd).coerceAtMost(total),
            fadeOutStartFrame = fadeOut?.let { tail.frameOf(it) },
            fadeInEndFrame = fadeIn?.let { head.frameOf(it) },
        )
        // tempo is estimated locally: the first 24 s of the introduction, the last 30 s of the ending
        headGrid = fitGrid(head, localBeats(head, introStart, introStart + rate * 24), fromIdx = introStart - rate * 0.05, toIdx = head.endIdx.toDouble(), fromEnd = false)
        tailGrid = fitGrid(tail, localBeats(tail, contentEnd - rate * 30, contentEnd), fromIdx = 0.0, toIdx = contentEnd, fromEnd = true)
        val win = rate * 20.0
        headKey = KeyEstimate.estimate(head.chroma(introStart, min(head.endIdx.toDouble(), introStart + win)))
        tailKey = KeyEstimate.estimate(tail.chroma(max(0.0, contentEnd - win), contentEnd))
        var ratio = 0.0
        var matched = false
        if (headGrid.reliable && tailGrid.reliable) {
            ratio = tailGrid.period / headGrid.period
            for (oct in listOf(1.0, 2.0, 0.5)) {
                val r = ratio / oct
                if (abs(r - 1) <= 0.04) { matched = true; ratio = r; break }
            }
        }
        tempoMatched = matched
        tempoRatio = if (matched) ratio else 0.0
        onsetNormHead = median(head.features.onset) + 1e-6
        onsetNormTail = median(tail.features.onset) + 1e-6
    }

    private fun median(a: FloatArray): Double = if (a.isEmpty()) 0.0 else a.sorted()[a.size / 2].toDouble()
    private fun medianOf(a: List<Double>): Double = if (a.isEmpty()) 0.0 else a.sorted()[a.size / 2]

    /**
     * Where the introduction's first beat (at or after [i]) lands on the ending's beat grid when the
     * transition starts at [o]: error in ms and whether bar positions agree.
     */
    fun alignment(o: Double, i: Double): Pair<Double, Boolean> {
        val hb = headGrid.beats
        val tb = tailGrid.beats
        val k = hb.indexOfFirst { it >= i - rate * 0.01 }
        if (k < 0 || tb.isEmpty()) return 1000.0 to false
        val landed = o + (hb[k] - i)
        var lo = 0
        var hi = tb.size - 1
        while (lo < hi) {
            val mid = (lo + hi) / 2
            if (tb[mid] < landed) lo = mid + 1 else hi = mid
        }
        var m = lo
        if (m > 0 && abs(tb[m - 1] - landed) < abs(tb[m] - landed)) m--
        val err = abs(tb[m] - landed) / rate * 1000
        return err to (tailGrid.barPosition(m) == headGrid.barPosition(k))
    }

    fun normOnset(region: EndRegion, v: Double) = v / if (region === head) onsetNormHead else onsetNormTail

    private fun amp(db: Double) = 10.0.pow(db / 20.0)

    private fun findIntroStart(): Double {
        val thr = amp(silenceDb + 6)
        val m = head.mono
        val sustain = rate / 50 // 20 ms
        var i = 0
        while (i < m.size) {
            if (abs(m[i]) > thr) {
                // must stay audible for a moment (ignore isolated clicks)
                var e = 0.0
                val end = min(m.size, i + sustain)
                for (k in i until end) e += m[k] * m[k]
                if (e / max(1, end - i) > thr * thr * 0.25) return max(0.0, i - rate * 0.005)
            }
            i++
        }
        return 0.0
    }

    private fun findContentEnd(): Double {
        val thr = amp(silenceDb + 6)
        val m = tail.mono
        for (i in m.size - 1 downTo 0) if (abs(m[i]) > thr) return min(m.size.toDouble(), i + rate * 0.01)
        return m.size.toDouble()
    }

    /**
     * Finds a long, steady level change at a boundary: walks away from the boundary while the
     * smoothed level keeps climbing, and stops once it has stayed on a plateau for 3 s.
     * Returns the plateau point if the change is at least 12 dB over at least 2.5 s.
     */
    private fun findRamp(region: EndRegion, boundary: Double, direction: Int): Double? {
        val step = rate * 0.25
        var p = boundary - direction * rate * 0.5
        var maxSeen = Double.NEGATIVE_INFINITY
        var plateauAt = p
        var first = Double.NaN
        var k = 0
        while (p - rate * 0.5 >= 0 && p + rate * 0.5 <= region.endIdx && k < 240) {
            val l = region.levelDb(p - rate * 0.5, p + rate * 0.5)
            if (first.isNaN()) first = l
            if (l > maxSeen + 0.75) { maxSeen = l; plateauAt = p }
            else if (abs(p - plateauAt) > rate * 3) break
            p -= direction * step
            k++
        }
        if (first.isNaN()) return null
        val change = maxSeen - first
        val dur = abs(plateauAt - boundary) / rate
        return if (change >= 12 && dur >= 2.5) plateauAt else null
    }

    private fun findFadeOut(): Double? = findRamp(tail, contentEnd, +1)

    private fun findFadeIn(): Double? = findRamp(head, introStart, -1)

    /** Beat tracking on part of a region; beats are returned in the region's hop indices. */
    private fun localBeats(r: EndRegion, from: Double, to: Double): BeatGrid {
        val f = r.features
        val a = r.hopOf(from).roundToInt().coerceIn(0, f.frames)
        val b = r.hopOf(to).roundToInt().coerceIn(a, f.frames)
        if (b - a < 64) return BeatTracker.track(f)
        val nb = f.bandCount
        val sub = AudioFeatures(
            f.hopSeconds, b - a, f.rmsDb.copyOfRange(a, b), f.peak.copyOfRange(a, b), f.zcr.copyOfRange(a, b),
            f.bandsDb.copyOfRange(a * nb, b * nb), nb, f.chroma.copyOfRange(a * 12, b * 12), f.onset.copyOfRange(a, b),
        )
        val g = BeatTracker.track(sub)
        return g.copy(beats = IntArray(g.beats.size) { g.beats[it] + a })
    }

    /**
     * Fits a straight beat grid to one end of the song.
     *
     * Version 2.0 snapped each tracked beat to the nearest sample onset and fitted a line through
     * them. On real recordings the nearest onset is often a hi-hat, an off-beat note or reverb, so
     * the residual jitter was 60-170 ms and every real song was declared "no reliable beat"; joins
     * were then placed without beat alignment while still being called seamless. This fit instead
     * searches period and phase directly against the onset envelope (a comb filter), which is
     * robust to individual stray onsets, and only uses sample onsets for a median shift of the
     * whole grid.
     */
    private fun fitGrid(r: EndRegion, g: BeatGrid, fromIdx: Double, toIdx: Double, fromEnd: Boolean): FittedGrid {
        val f = r.features
        val winFrom = if (fromEnd) max(fromIdx, toIdx - rate * 30) else fromIdx
        val winTo = if (fromEnd) toIdx else min(toIdx, fromIdx + rate * 24)
        val ha = r.hopOf(winFrom).roundToInt().coerceIn(0, f.frames)
        val hb = r.hopOf(winTo).roundToInt().coerceIn(ha, f.frames)
        val hopSec = f.hopSeconds
        if ((hb - ha) * hopSec < 6.0) return FittedGrid.NONE
        val comb = CombGrid.fit(f.onset, ha, hb, hopSec, g.periodHops.takeIf { g.beats.size >= 4 && it > 0 })
            ?: return FittedGrid.NONE
        val conf = comb.confidence
        if (!comb.reliable) return FittedGrid.NONE.copy(confidence = conf)
        var period = comb.periodHops * r.hop
        var intercept = r.idxOfHop(comb.phaseHops)
        // whole-grid shift (and slow tempo correction) from sample-accurate onsets at strong beats
        val radius = (r.hop * 0.6).roundToInt()
        val offsets = ArrayList<Pair<Int, Double>>()
        run {
            var k = 0
            while (true) {
                val pos = intercept + period * k
                val h = r.hopOf(pos)
                if (h >= hb) break
                if (h >= ha && comb.strongAt(h)) {
                    val ref = r.refineOnset(pos, radius)
                    if (ref != pos) offsets += k to (ref - pos)
                }
                k++
            }
        }
        if (offsets.size >= 6) {
            val half = offsets.size / 2
            val m1 = medianOf(offsets.subList(0, half).map { it.second })
            val m2 = medianOf(offsets.subList(half, offsets.size).map { it.second })
            val k1 = medianOf(offsets.subList(0, half).map { it.first.toDouble() })
            val k2 = medianOf(offsets.subList(half, offsets.size).map { it.first.toDouble() })
            val slope = if (k2 - k1 >= 4) ((m2 - m1) / (k2 - k1)).coerceIn(-period * 0.004, period * 0.004) else 0.0
            period += slope
            intercept += medianOf(offsets.map { it.second - slope * it.first })
        }
        // beats over the whole region: the head grid runs back to the first sound, the tail grid
        // continues past the last onset through the decay and the silence after the file
        val beats = ArrayList<Double>()
        val kFrom = ceil(((if (fromEnd) 0.0 else fromIdx - period * 0.08) - intercept) / period).toInt()
        var k = kFrom
        while (true) {
            val pos = intercept + period * k
            if (fromEnd) { if (pos > r.endIdx + period * 4) break } else if (pos > r.endIdx) break
            if (pos >= 0 || fromEnd) beats += pos
            k++
        }
        if (beats.size < 8) return FittedGrid.NONE.copy(confidence = conf)
        val med = median(f.onset)
        // downbeat: the phase whose beats carry the most low-frequency energy and onset strength
        val phaseScore = DoubleArray(4)
        for ((k, b) in beats.withIndex()) {
            val h = r.hopOf(b).roundToInt()
            if (h !in 0 until f.frames) continue
            // downbeats are marked by kick and bass (rising low-frequency energy) and by chord
            // changes (pitch-class novelty)
            var rise = 0.0
            if (h >= 2) for (band in 0 until 6) rise += max(0.0, (f.bandsDb[h * f.bandCount + band] - f.bandsDb[(h - 2) * f.bandCount + band]).toDouble())
            var novelty = 0.0
            val span = (period / r.hop * 0.9).roundToInt().coerceAtLeast(2)
            if (h - span >= 0 && h + span < f.frames) {
                val a = DoubleArray(12); val c = DoubleArray(12)
                for (q in h - span until h) for (pc in 0 until 12) a[pc] += f.chroma[q * 12 + pc]
                for (q in h until h + span) for (pc in 0 until 12) c[pc] += f.chroma[q * 12 + pc]
                var ab = 0.0; var aa = 0.0; var cc = 0.0
                for (pc in 0 until 12) { ab += a[pc] * c[pc]; aa += a[pc] * a[pc]; cc += c[pc] * c[pc] }
                if (aa > 1e-9 && cc > 1e-9) novelty = 1 - ab / sqrt(aa * cc)
            }
            phaseScore[k % 4] += rise / 6 + novelty * 20
        }
        // priors: songs tend to start on a downbeat, and a hard stop or a final hit is on one
        val avg = phaseScore.average()
        if (!fromEnd) {
            val k0 = beats.indexOfFirst { it >= fromIdx }
            if (k0 >= 0) phaseScore[k0 % 4] += avg * 0.5
        } else {
            val endBeat = beats.indices.minByOrNull { abs(beats[it] - toIdx) }
            // music that stops dead on a beat almost always stops on a bar line
            if (endBeat != null && abs(beats[endBeat] - toIdx) < rate * 0.08) phaseScore[endBeat % 4] += avg * 1.5
            // the last strong hit followed by at least 1.5 s without one (a final chord)
            val strongHit = beats.indices.lastOrNull { k ->
                val h = r.hopOf(beats[k]).roundToInt()
                h in 0 until f.frames && f.onset[h] > med * 2.5 && beats[k] < toIdx
            }
            if (strongHit != null && toIdx - beats[strongHit] > rate * 1.5) phaseScore[strongHit % 4] += avg * 0.5
        }
        val order = phaseScore.indices.sortedByDescending { phaseScore[it] }
        val phase = order[0]
        val clear = phaseScore[order[0]] > phaseScore[order[1]] * 1.3
        val bpm = 60.0 * rate / period
        return FittedGrid(beats.toDoubleArray(), period, bpm, conf, phase, reliable = true, downbeatClear = clear)
    }

    // ------------------------------------------------------------------ explanations

    fun weakness(c: TransitionCandidate): String {
        val s = c.scores
        val parts = ArrayList<Pair<Double, String>>()
        if (headGrid.reliable && tailGrid.reliable && !tempoMatched) parts += 0.2 to "the ending and the introduction have different tempos (${tailGrid.bpm.roundToInt()} vs ${headGrid.bpm.roundToInt()} BPM)"
        if (s.harmony < 0.55 && headKey.clarity >= KeyEstimate.CLEAR && tailKey.clarity >= KeyEstimate.CLEAR && !headKey.sameKey(tailKey))
            parts += s.harmony to "the song ends in ${tailKey.name} but begins in ${headKey.name}"
        else if (s.harmony < 0.5) parts += s.harmony to "the harmony at the end does not match the beginning"
        if (s.timbre < 0.5) parts += s.timbre to "the ending and the introduction sound very different"
        if (s.loudness < 0.55) parts += s.loudness to "the loudness changes sharply between the end and the beginning"
        if (s.completeness < 0.6) parts += s.completeness to "joining cleanly would skip audible music (for example a spoken or long final section)"
        if (s.transients < 0.55) parts += s.transients to "drum hits from both sides would clash"
        if (s.rendered < 0.55) parts += s.rendered to "the blended audio dips or swells in level"
        if (parts.isEmpty()) return "the best join scores ${(c.quality * 100).roundToInt()}%"
        return parts.sortedBy { it.first }.take(2).joinToString(" and ") { it.second }
    }

    fun structuralReason(): String = when {
        song.totalFrames < sr * 20L -> "the song is very short"
        else -> "no join between the ending and the introduction keeps the music continuous"
    }

    fun explain(c: Built, scores: TransitionScores): String {
        val parts = ArrayList<String>()
        val xfSec = c.length / rate
        if (c.beatMatched) {
            val bars = c.lengthBeats / 4.0
            val barsTxt = when {
                c.lengthBeats < 1 || abs(c.lengthBeats * tailGrid.period - c.length) > rate * 0.05 -> "${"%.1f".format(xfSec)} s"
                c.lengthBeats < 4 -> "${c.lengthBeats}-beat"
                bars == bars.roundToInt().toDouble() -> "${bars.roundToInt()}-bar"
                else -> "${"%.1f".format(xfSec)} s"
            }
            parts += "Beat-matched at ${tailGrid.bpm.roundToInt()} BPM" + if (c.barAligned) ", bar lines aligned" else ""
            parts += "$barsTxt overlap"
        } else {
            parts += "${"%.1f".format(xfSec)} s blend"
            if (headGrid.reliable && tailGrid.reliable && !tempoMatched) parts += "tempos differ (${tailGrid.bpm.roundToInt()} vs ${headGrid.bpm.roundToInt()} BPM), so the overlap is kept short"
        }
        if (scores.harmony >= 0.8 && headKey.clarity >= KeyEstimate.CLEAR && tailKey.clarity >= KeyEstimate.CLEAR) {
            parts += if (headKey.sameKey(tailKey)) "same key (${headKey.name})" else "related keys (${tailKey.name} → ${headKey.name})"
        }
        val fo = boundaries.fadeOutStartFrame
        if (fo != null && tail.frameOf(c.o) >= fo - sr) parts += "the fade-out carries the blend"
        if (c.shape == FadeShape.INTRO_AT_FULL) parts += "the introduction enters at full level under the decaying ending"
        val lead = boundaries.introStartFrame.toDouble() / sr
        if (lead >= 0.3 && head.frameOf(c.i) >= boundaries.introStartFrame - sr / 20) parts += "leading silence (${"%.1f".format(lead)} s) skipped on repeats"
        val trail = (total - boundaries.contentEndFrame).toDouble() / sr
        if (trail >= 0.3) parts += "trailing silence (${"%.1f".format(trail)} s) skipped"
        val skipped = c.skippedEnd + c.skippedIntro
        parts += if (skipped < 0.1) "no audible music is skipped" else "${"%.1f".format(skipped)} s of quiet music is skipped"
        return parts.joinToString("; ").replaceFirstChar { it.uppercase() } + "."
    }
}

// ============================================================================ search

/** A candidate in analysis coordinates: [o] in the tail region, [i] in the head region (decimated samples). */
internal data class Built(
    val o: Double,
    val i: Double,
    val length: Double,
    val beatMatched: Boolean,
    val barAligned: Boolean,
    val lengthBeats: Int,
    val skippedEnd: Double,
    val skippedIntro: Double,
    val cheap: Double,
    val partial: TransitionScores,
    var shape: FadeShape = FadeShape.EQUAL_POWER,
    var rho: Double = 0.0,
)

internal class TransitionSearch(
    private val ctx: SongContext,
    private val config: TransitionAnalysisConfig,
    private val cancel: CancellationSignal,
) {
    private val head = ctx.head
    private val tail = ctx.tail
    private val rate = ctx.rate.toDouble()
    private val total = ctx.total

    /** Earliest point (tail coordinates) where the transition may begin. */
    private val outWindowStart: Double = run {
        val f = max(max(total - (config.endingWindowSeconds * ctx.sr).toLong(), total / 2), tail.startFrame)
        tail.idxOf(f).coerceAtLeast(0.0)
    }
    private val tailEnd = tail.idxOf(total).coerceAtMost(tail.endIdx.toDouble())
    private val introEntryLimit = ctx.introStart + min(config.maxIntroEntrySeconds * rate, max(rate, (total * 0.08 / ctx.sr) * rate))

    fun run(): List<TransitionCandidate> {
        val built = ArrayList<Built>()
        if (ctx.tempoMatched) enumerateBeatMatched(built)
        enumerateFree(built)
        if (built.isEmpty()) return emptyList()
        built.sortByDescending { it.cheap }
        // keep the strongest few per neighbourhood before the (costlier) rendered check
        val short = ArrayList<Built>()
        fun take(from: List<Built>, limit: Int) {
            var n = 0
            for (b in from) {
                if (n >= limit) break
                if (short.none { abs(it.o - b.o) < rate * 0.25 && abs(it.i - b.i) < rate * 0.25 && abs(it.length - b.length) < rate * 0.2 }) { short += b; n++ }
            }
        }
        take(built, 24)
        // every overlap length gets a hearing, not only the class the features favour
        take(built.filter { it.length < rate * 0.8 }, 8)
        take(built.filter { it.length >= rate * 0.8 && it.length < rate * 3.5 }, 8)
        take(built.filter { it.length >= rate * 3.5 }, 8)
        val out = ArrayList<TransitionCandidate>()
        for (b in short) {
            if (cancel.isCancelled()) throw AnalysisCancelledException()
            out += finish(b) ?: continue
        }
        out.sortByDescending { it.quality }
        return out
    }

    private fun enumerateBeatMatched(sink: MutableList<Built>) {
        val tg = ctx.tailGrid
        val hg = ctx.headGrid
        val period = tg.period
        // the introduction's beats that may coincide with the transition point
        val firstIn = hg.beats.indexOfFirst { it >= ctx.introStart - rate * 0.03 }
        if (firstIn < 0) return
        val anchors = ArrayList<Pair<Int, Double>>() // (head beat index, intro entry point i)
        for (k in firstIn until hg.beats.size) {
            val b = hg.beats[k]
            if (b > introEntryLimit) break
            val i = if (k == firstIn) min(ctx.introStart, b) else b
            anchors += k to i
        }
        val beatCounts = intArrayOf(1, 2, 4, 8, 16, 32)
        for ((m, g) in tg.beats.withIndex()) {
            if (g < outWindowStart) continue
            if (g > ctx.contentEnd + period * 4) break
            for ((k, i) in anchors) {
                val bk = hg.beats[k]
                val o = g - (bk - i)
                if (o < outWindowStart) continue
                val barAligned = tg.barPosition(m) == hg.barPosition(k)
                val lengths = ArrayList<Pair<Double, Int>>()
                for (nb in beatCounts) lengths += period * nb to nb
                val toEnd = ctx.contentEnd - o
                if (toEnd > rate * 0.5) lengths += toEnd to (toEnd / period).roundToInt()
                for ((len, nb) in lengths) {
                    consider(o, i, len, beatMatched = true, barAligned = barAligned, lengthBeats = nb, sink = sink)
                }
            }
        }
    }

    private fun enumerateFree(sink: MutableList<Built>) {
        val ins = ArrayList<Double>()
        ins += ctx.introStart
        var q = ctx.introStart + rate * 0.1
        while (q <= introEntryLimit && ins.size < 12) { ins += q; q += rate * 0.25 }
        val hg = ctx.headGrid
        for (b in hg.beats) if (b > ctx.introStart && b <= introEntryLimit && ins.size < 20) ins += b
        val lengths = doubleArrayOf(0.15, 0.3, 0.6, 1.2, 2.5, 5.0, 9.0).map { it * rate }
        var o = outWindowStart
        val step = rate * 0.1
        while (o <= min(ctx.contentEnd + rate * 0.2, tailEnd)) {
            for (i in ins) {
                for (len in lengths) consider(o, i, len, false, false, 0, sink)
                val toEnd = ctx.contentEnd - o
                if (toEnd > rate * 0.5) consider(o, i, toEnd, false, false, 0, sink)
            }
            o += step
        }
    }

    /** Why candidates were discarded (diagnostics and tests). */
    val rejects = HashMap<String, Int>()
    private fun rej(k: String) { rejects[k] = (rejects[k] ?: 0) + 1 }
    private fun consider(o: Double, i: Double, lenIn: Double, beatMatched: Boolean, barAligned: Boolean, lengthBeats: Int, sink: MutableList<Built>) {
        // an overlap reaching past the last sound of the ending is only as long as that sound
        val audibleRest = ctx.contentEnd - o + rate * 0.1
        val len = if (lenIn > audibleRest) max(audibleRest, config.minCrossfadeSeconds * rate) else lenIn
        if (len < config.minCrossfadeSeconds * rate || len > config.maxCrossfadeSeconds * rate) return rej("len")
        if (i < 0 || o < outWindowStart) return rej("window")
        // the transition starts no later than the file ends (a few ms of grid slack are held as silence)
        if (o > min(tailEnd, tail.endIdx.toDouble()) + rate * 0.06) return rej("pastEnd")
        // starting in the trailing silence is a rest in the rhythm only if the introduction then
        // enters at its first sound; otherwise it is a gap plus a skipped start
        if (o > ctx.contentEnd + rate * 0.06 && i > ctx.introStart + rate * 0.03) return rej("gap")
        val tailCtxEnd = o + len
        if (i + len + rate * 2 > head.endIdx - 1) return rej("headEnd")
        // the song's own beginning must come before its ending
        val oFrame = tail.frameOf(o)
        val iFrame = head.frameOf(i)
        if (oFrame <= iFrame + (len * head.decim).toLong() + ctx.sr * 4L) return rej("order")

        val skippedEnd = tail.audibleSeconds(o + len, ctx.contentEnd, ctx.audibleDb)
        val skippedIntro = head.audibleSeconds(ctx.introStart, i, ctx.audibleDb)
        if (skippedEnd + skippedIntro > config.maxSkippedAudibleSeconds) return rej("skipped")

        // no audible hole: in every 100 ms of the overlap one side must sound; and count how long
        // both sides play loudly at once (two full passages on top of each other sound muddy)
        val hole = ctx.songLevel - 35
        val loud = ctx.songLevel - 9
        val w = rate * 0.1
        var p = 0.0
        var muddy = 0.0
        var fadedEnding = 0.0
        val significant = ctx.songLevel - 12
        while (p < len) {
            val lo = tail.levelDb(o + p, o + p + w)
            val li = head.levelDb(i + p, i + p + w)
            if (max(lo, li) < hole) return rej("hole")
            val t = (p + w / 2) / len
            val gOutDb = 20 * log10(cos(t * PI / 2) + 1e-6)
            val gInDb = 20 * log10(sin(t * PI / 2) + 1e-6)
            if (lo + gOutDb > loud && li + gInDb > loud) muddy += w / rate
            // the song's own ending being faded away while it is still playing at full strength
            if (lo > significant && gOutDb < -3) fadedEnding += w / rate
            p += w
        }
        val clarity = exp(-max(0.0, muddy - 1.0) / 2.5)

        val ctxSec = rate * 3
        val bo = tail.bands(max(0.0, o - ctxSec), tailCtxEnd)
        val bi = head.bands(i, min(head.endIdx.toDouble(), i + len + ctxSec))
        val timbre = if (bo == null || bi == null) 0.5 else ((centeredCos(bo, bi) - 0.5) / 0.45).coerceIn(0.0, 1.0)
        val co = tail.chroma(max(0.0, o - rate * 4), tailCtxEnd)
        val ci = head.chroma(i, min(head.endIdx.toDouble(), i + len + rate * 4))
        val chromaSim = if (co == null || ci == null) 0.5 else ((cosine(co, ci) - 0.55) / 0.4).coerceIn(0.0, 1.0)
        val harmony = 0.5 * chromaSim + 0.5 * ctx.tailKey.compatibility(ctx.headKey)

        val pre = tail.levelDb(max(0.0, o - rate * 2), o)
        val post = head.levelDb(i + len, i + len + rate * 2)
        val loudness = exp(-max(0.0, abs(post - pre) - 2.0) / 5.0)

        var aligned = beatMatched
        var bars = barAligned
        val rhythm = when {
            ctx.tempoMatched -> {
                // where do the introduction's beats land on the ending's grid?
                val (errMs, barsOk) = ctx.alignment(o, i)
                if (!beatMatched) { aligned = errMs < 12; bars = barsOk }
                val driftMs = len * abs(1 - ctx.tempoRatio) / rate * 1000
                val barFactor = when {
                    !(ctx.headGrid.downbeatClear && ctx.tailGrid.downbeatClear) -> 0.85 // bar lines unknown
                    bars -> 1.0
                    else -> 0.62
                }
                barFactor * exp(-(errMs + driftMs) / 20.0)
            }
            // a steady pulse on either side is broken by a join that ignores it
            ctx.headGrid.reliable || ctx.tailGrid.reliable -> 0.45 * exp(-max(0.0, len / rate - 0.4) / 1.5)
            else -> 0.62
        }
        val oo = ctx.normOnset(tail, tail.onsetMean(o, o + len))
        val oi = ctx.normOnset(head, head.onsetMean(i, i + len))
        val clash = min(oo, oi)
        val transients = if (aligned) 0.95 else exp(-0.7 * max(0.0, clash - 1.2))
        val completeness = exp(-(skippedEnd + skippedIntro) / 1.5) * exp(-max(0.0, fadedEnding - 1.5) / 3.0)
        val wOut = ctx.song.widthDb(tail.frameOf(max(0.0, o - ctxSec)), tail.frameOf(o + len))
        val wIn = ctx.song.widthDb(head.frameOf(i), head.frameOf(i + len + ctxSec))
        val stereo = if (wOut == null || wIn == null) 1.0 else exp(-abs(wOut - wIn) / 6.0)
        val secs = len / rate
        val lengthPrior = when {
            secs < 0.3 && !beatMatched -> 0.8
            secs > 6 -> 0.92
            else -> 1.0
        }
        // the weakest musical aspect limits how unnoticeable the join can be. Timbre is weighted
        // lightly: an introduction is often sparser than an ending, and that is how the song starts.
        val weakest = minOf(harmony, loudness, rhythm, completeness)
        val cheap = (0.10 * timbre + 0.22 * harmony + 0.18 * loudness + 0.18 * rhythm + 0.10 * transients +
            0.14 * completeness + 0.04 * stereo + 0.04 * lengthPrior) * clarity * (0.75 + 0.25 * weakest)
        val nb = if (lengthBeats > 0) lengthBeats else if (ctx.tempoMatched) (len / ctx.tailGrid.period).roundToInt() else 0
        sink += Built(
            o, i, len, aligned, bars, nb, skippedEnd, skippedIntro, cheap,
            TransitionScores(timbre, harmony, loudness, rhythm, transients, completeness, stereo, clarity, 0.0),
        )
    }

    /** Renders the candidate from the decoded audio with each fade shape and measures it. */
    private fun finish(b: Built): TransitionCandidate? {
        val n = b.length.roundToInt()
        if (n <= 0) return null
        val o = b.o.roundToInt()
        val i = b.i.roundToInt()
        val outM = tail.mono
        val inM = head.mono
        if (i + n > inM.size) return null
        val rho = Crossfade.correlation(outM, inM, o, i, min(n, outM.size - o))
        var best = -1.0
        var bestShape = FadeShape.EQUAL_POWER
        for (shape in FadeShape.entries) {
            val r = renderedScore(o, i, n, shape, rho)
            if (r > best + 0.02 || (shape == FadeShape.EQUAL_POWER && r > best)) { best = r; bestShape = shape }
        }
        b.shape = bestShape
        b.rho = rho
        val scores = b.partial.copy(rendered = best)
        var quality = (b.cheap * best.coerceAtLeast(0.0).pow(0.6)).coerceIn(0.0, 1.0)
        // Never call a join seamless when the music has a steady beat and the join is not on it
        // (2.0 did, which is how off-beat joins on real recordings were presented as seamless).
        if (!b.beatMatched && (ctx.headGrid.reliable || ctx.tailGrid.reliable)) quality = min(quality, UNALIGNED_QUALITY_CAP)
        val rhythmClarity = when {
            b.beatMatched -> 0.55 + 0.45 * (min(ctx.headGrid.confidence, ctx.tailGrid.confidence) / 0.6).coerceIn(0.0, 1.0)
            ctx.headGrid.reliable && ctx.tailGrid.reliable -> 0.7
            else -> 0.45
        }
        val keyClarity = 0.4 + 0.6 * (min(ctx.headKey.clarity, ctx.tailKey.clarity) / 0.25).coerceIn(0.0, 1.0)
        val agreement = 1 - max(0.0, b.cheap - best).coerceAtMost(1.0)
        var confidence = 0.4 * rhythmClarity + 0.25 * keyClarity + 0.35 * agreement
        if (quality < 0.55) confidence *= 0.85
        val sr = ctx.sr
        val outFrame = tail.frameOf(b.o).coerceIn(1, total + sr / 20)
        val inFrame = head.frameOf(b.i).coerceAtLeast(0)
        val xfFrames = (b.length * head.decim).roundToInt()
        if (outFrame <= inFrame + xfFrames) return null
        val transition = SongTransition(outFrame, inFrame, xfFrames, bestShape, rho)
        return TransitionCandidate(
            transition = transition,
            sampleRate = sr,
            quality = quality,
            confidence = confidence.coerceIn(0.0, 1.0),
            scores = scores,
            beatMatched = b.beatMatched,
            skippedEndSeconds = b.skippedEnd,
            skippedIntroSeconds = b.skippedIntro,
            explanation = ctx.explain(b, scores),
        )
    }

    /**
     * Mixes the two sides exactly as playback will (same gain curves) and compares the loudness
     * path through the overlap with a straight line from the level before to the level after.
     */
    private fun renderedScore(o: Int, i: Int, n: Int, shape: FadeShape, rho: Double): Double {
        val gIn = FloatArray(n)
        val gOut = FloatArray(n)
        TransitionGains.fill(shape, n, rho, rate.toInt(), gIn, gOut)
        val outM = tail.mono
        val inM = head.mono
        val win = (rate * 0.1).roundToInt()
        val preEnd = min(o, outM.size)
        val preStart = max(0, preEnd - rate.toInt())
        val pre = rmsDb(outM, preStart, max(1, preEnd - preStart))
        val postLen = min(rate.toInt(), inM.size - (i + n))
        val post = if (postLen > win) rmsDb(inM, i + n, postLen) else pre
        val significant = ctx.songLevel - 12
        val hole = ctx.songLevel - 32
        // per 100 ms: energy of the mix, of each gained side, of the louder raw side
        val nw = max(1, n / win)
        val mixE = DoubleArray(nw); val expE = DoubleArray(nw); val rawE = DoubleArray(nw); val inRaw = DoubleArray(nw)
        for (wi in 0 until nw) {
            val from = wi * win
            val to = if (wi == nw - 1) n else from + win
            var s = 0.0; var so = 0.0; var si = 0.0; var ex = 0.0
            for (k in from until to) {
                val a = if (o + k < outM.size) outM[o + k] else 0f
                val c = inM[i + k]
                val m = a * gOut[k] + c * gIn[k]
                s += m * m; so += a * a; si += c * c
                ex += a * a * gOut[k] * gOut[k] + c * c * gIn[k] * gIn[k]
            }
            val len = (to - from).toDouble()
            mixE[wi] = s / len; expE[wi] = ex / len; rawE[wi] = max(so, si) / len; inRaw[wi] = si / len
        }
        fun db(e: Double) = 10 * log10(e + 1e-12)
        var cancel = 0.0
        var silent = false
        var quietRun = 0
        var weakIntro = 0.0
        for (wi in 0 until nw) {
            // phase cancellation: the mix is quieter than the two sides would be if unrelated
            if (db(expE[wi]) > hole) cancel = max(cancel, db(expE[wi]) - db(mixE[wi]))
            // a gap is when neither side sounds for a quarter of a second (drums alone breathe)
            quietRun = if (db(rawE[wi]) < hole && db(mixE[wi]) < hole) quietRun + 1 else 0
            if (quietRun >= 3) silent = true
            // a strong introduction pushed down by the fade sounds like an artificial fade-in
            val mid = min(n - 1, wi * win + win / 2)
            if (db(inRaw[wi]) > significant && gIn[mid] < 0.7f) weakIntro += win / rate
        }
        // loudness path over ~400 ms (percussion averages out) against a line from before to after
        val span = min(4, nw)
        var dip = 0.0
        var bump = 0.0
        for (wi in 0..nw - span) {
            var m = 0.0; var r = 0.0
            for (q in wi until wi + span) { m += mixE[q]; r += rawE[q] }
            val mixDb = db(m / span)
            val ceiling = db(r / span)
            val t = (wi + span / 2.0) / nw
            val ref = pre + (post - pre) * t
            dip = max(dip, min(ref, ceiling) - mixDb)
            bump = max(bump, mixDb - max(ref, ceiling))
        }
        var score = exp(-max(0.0, cancel - 3.0) / 3.0) * exp(-max(0.0, dip - 4.0) / 3.0) *
            exp(-max(0.0, bump - 2.5) / 2.5) * exp(-max(0.0, weakIntro - 1.0) / 3.0)
        if (silent) score *= 0.15
        return score
    }

    private fun cosine(a: DoubleArray, b: DoubleArray): Double {
        var ab = 0.0; var aa = 0.0; var bb = 0.0
        for (k in a.indices) { ab += a[k] * b[k]; aa += a[k] * a[k]; bb += b[k] * b[k] }
        return if (aa < 1e-12 || bb < 1e-12) 0.0 else ab / sqrt(aa * bb)
    }

    private fun centeredCos(a: DoubleArray, b: DoubleArray): Double {
        val ma = a.average(); val mb = b.average()
        return cosine(DoubleArray(a.size) { a[it] - ma }, DoubleArray(b.size) { b[it] - mb })
    }
}

/** Gain curves shared by analysis and playback, so what is measured is what is heard. */
/** Highest quality a join can get when it ignores a steady beat (below the seamless threshold). */
internal const val UNALIGNED_QUALITY_CAP = 0.66

object TransitionGains {
    fun fill(shape: FadeShape, length: Int, rho: Double, sampleRate: Int, gIn: FloatArray, gOut: FloatArray) {
        when (shape) {
            FadeShape.EQUAL_POWER -> Crossfade.gains(length, rho, gIn, gOut)
            FadeShape.INTRO_AT_FULL -> {
                val ramp = min(length / 4, max(1, sampleRate * 12 / 1000)) // ~12 ms entry, no click
                for (k in 0 until length) {
                    val t = (k + 0.5) / length
                    gOut[k] = cos(t * PI / 2).toFloat()
                    gIn[k] = if (k < ramp) sin((k + 0.5) / ramp * PI / 2).toFloat() else 1f
                }
            }
        }
    }
}
