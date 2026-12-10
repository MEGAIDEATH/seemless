package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** In-place iterative radix-2 complex FFT with cached twiddles. */
class Fft(val n: Int) {
    init {
        require(n > 1 && n and (n - 1) == 0) { "FFT size must be a power of two" }
    }

    private val cosT = DoubleArray(n / 2) { cos(-2.0 * PI * it / n) }
    private val sinT = DoubleArray(n / 2) { sin(-2.0 * PI * it / n) }
    private val rev = IntArray(n).also { r ->
        val bits = Integer.numberOfTrailingZeros(n)
        for (i in 0 until n) r[i] = Integer.reverse(i) ushr (32 - bits)
    }

    fun transform(re: DoubleArray, im: DoubleArray) {
        for (i in 0 until n) {
            val j = rev[i]
            if (j > i) {
                var t = re[i]; re[i] = re[j]; re[j] = t
                t = im[i]; im[i] = im[j]; im[j] = t
            }
        }
        var size = 2
        while (size <= n) {
            val half = size / 2
            val step = n / size
            var start = 0
            while (start < n) {
                var k = 0
                for (j in start until start + half) {
                    val wr = cosT[k]; val wi = sinT[k]
                    val l = j + half
                    val tr = re[l] * wr - im[l] * wi
                    val ti = re[l] * wi + im[l] * wr
                    re[l] = re[j] - tr; im[l] = im[j] - ti
                    re[j] += tr; im[j] += ti
                    k += step
                }
                start += size
            }
            size *= 2
        }
    }
}

/** Growable float storage that avoids boxing. */
internal class FloatList(initial: Int = 1024) {
    var data = FloatArray(initial)
        private set
    var size = 0
        private set

    fun add(v: Float) {
        if (size == data.size) data = data.copyOf(data.size * 2)
        data[size++] = v
    }

    fun addAll(v: FloatArray) {
        while (size + v.size > data.size) data = data.copyOf(data.size * 2)
        System.arraycopy(v, 0, data, size, v.size)
        size += v.size
    }

    fun toArray(): FloatArray = data.copyOf(size)
}

/**
 * Frame-level audio descriptors for one track. All arrays are indexed by hop index;
 * multi-dimensional features are stored row-major ([frames] x [bands]).
 */
class AudioFeatures(
    val hopSeconds: Double,
    val frames: Int,
    /** RMS level per hop in dBFS. */
    val rmsDb: FloatArray,
    /** Peak absolute amplitude per hop (0..1), used for waveform display. */
    val peak: FloatArray,
    /** Zero-crossing rate per hop (crossings per sample). */
    val zcr: FloatArray,
    /** Log-band energies in dB, [frames * bandCount]. */
    val bandsDb: FloatArray,
    val bandCount: Int,
    /** L2-normalised 12-bin pitch-class profile, [frames * 12]. */
    val chroma: FloatArray,
    /** Positive spectral flux (onset strength). */
    val onset: FloatArray,
) {
    fun timeOf(frame: Double): Double = frame * hopSeconds
}

/**
 * Streaming feature extractor. Mono samples at [sampleRate] are pushed in arbitrary chunks;
 * a Hann-windowed FFT frame is analysed every [hop] samples. Memory use is proportional to
 * the number of hops (a few hundred bytes each), never to the length of the audio.
 */
class FeatureExtractor(
    val sampleRate: Int,
    val frameSize: Int,
    val hop: Int,
    val bandCount: Int = 32,
    /** Octave-weighted chroma (AutoMix); the loop detector uses plain chroma, as in 1.0. */
    val weightChroma: Boolean = true,
) {
    private val fft = Fft(frameSize)
    private val window = DoubleArray(frameSize) { 0.5 - 0.5 * cos(2.0 * PI * it / frameSize) }
    private val ring = FloatArray(frameSize)
    private var filled = 0
    private var sinceLast = 0
    private val re = DoubleArray(frameSize)
    private val im = DoubleArray(frameSize)
    private val bins = frameSize / 2
    private val prevLogMag = DoubleArray(bins + 1)
    private var hasPrev = false

    private val bandEdges: IntArray
    private val chromaBin: IntArray
    /** Octave weighting of the chroma: a Gaussian over log-frequency centred near C5 (two octaves wide), so bass rumble and hiss count little. */
    private val chromaWeight: DoubleArray

    private val rms = FloatList()
    private val peaks = FloatList()
    private val zcrs = FloatList()
    private val bands = FloatList(1024 * bandCount)
    private val chromaL = FloatList(1024 * 12)
    private val onsets = FloatList()

    init {
        val nyq = sampleRate / 2.0
        val fLo = 40.0
        val fHi = min(12000.0, nyq * 0.95)
        bandEdges = IntArray(bandCount + 1) { b ->
            val f = fLo * (fHi / fLo).pow(b.toDouble() / bandCount)
            (f / nyq * bins).roundToInt().coerceIn(1, bins)
        }
        for (b in 1..bandCount) if (bandEdges[b] <= bandEdges[b - 1]) bandEdges[b] = min(bins, bandEdges[b - 1] + 1)
        chromaWeight = DoubleArray(bins + 1) { k ->
            val f = k * nyq / bins
            if (f <= 0) 0.0 else exp(-0.5 * (ln(f / 523.25) / ln(2.0) / 2.0).pow(2))
        }
        chromaBin = IntArray(bins + 1) { k ->
            val f = k * nyq / bins
            if (f < 55.0 || f > 5000.0) -1
            else {
                val midi = 69.0 + 12.0 * ln(f / 440.0) / ln(2.0)
                ((midi.roundToInt() % 12) + 12) % 12
            }
        }
    }

    val frames: Int get() = rms.size

    /** Pushes [count] mono samples; analyses a frame every [hop] samples once the window is full. */
    fun pushBlock(samples: FloatArray, count: Int) {
        var i = 0
        while (i < count) {
            if (filled < frameSize) {
                val take = min(frameSize - filled, count - i)
                System.arraycopy(samples, i, ring, filled, take)
                filled += take
                sinceLast += take
                i += take
                if (filled == frameSize && sinceLast >= hop) { sinceLast = 0; analyseFrame() }
                continue
            }
            val need = hop - sinceLast
            val take = minOf(need, count - i, frameSize)
            System.arraycopy(ring, take, ring, 0, frameSize - take)
            System.arraycopy(samples, i, ring, frameSize - take, take)
            sinceLast += take
            i += take
            if (sinceLast >= hop) { sinceLast = 0; analyseFrame() }
        }
    }

    private fun analyseFrame() {
        var sumSq = 0.0
        var pk = 0f
        var zc = 0
        for (i in 0 until frameSize) {
            val s = ring[i]
            sumSq += s * s
            val a = abs(s)
            if (a > pk) pk = a
            if (i > 0 && (s >= 0f) != (ring[i - 1] >= 0f)) zc++
            re[i] = s * window[i]
            im[i] = 0.0
        }
        rms.add((10.0 * log10(sumSq / frameSize + 1e-12)).toFloat())
        peaks.add(pk)
        zcrs.add(zc.toFloat() / frameSize)

        fft.transform(re, im)
        val chroma = DoubleArray(12)
        var flux = 0.0
        val norm = 4.0 / (frameSize * frameSize) // Hann-window power normalisation (approx.)
        for (b in 0 until bandCount) {
            var e = 0.0
            for (k in bandEdges[b] until max(bandEdges[b + 1], bandEdges[b] + 1)) {
                e += (re[k] * re[k] + im[k] * im[k])
            }
            bands.add((10.0 * log10(e * norm + 1e-12)).toFloat())
        }
        for (k in 1..bins.coerceAtMost(frameSize / 2 - 1)) {
            val p = re[k] * re[k] + im[k] * im[k]
            val mag = sqrt(p)
            val logMag = ln(1.0 + 100.0 * mag * 2.0 / frameSize)
            if (hasPrev) {
                val d = logMag - prevLogMag[k]
                if (d > 0) flux += d
            }
            prevLogMag[k] = logMag
            val c = chromaBin[k]
            if (c >= 0) chroma[c] += if (weightChroma) mag * chromaWeight[k] else mag
        }
        onsets.add(if (hasPrev) flux.toFloat() else 0f)
        hasPrev = true
        var cn = 0.0
        for (c in 0 until 12) cn += chroma[c] * chroma[c]
        cn = sqrt(cn)
        for (c in 0 until 12) chromaL.add(if (cn > 1e-9) (chroma[c] / cn).toFloat() else 0f)
    }

    fun finish(): AudioFeatures = AudioFeatures(
        hopSeconds = hop.toDouble() / sampleRate,
        frames = rms.size,
        rmsDb = rms.toArray(),
        peak = peaks.toArray(),
        zcr = zcrs.toArray(),
        bandsDb = bands.toArray(),
        bandCount = bandCount,
        chroma = chromaL.toArray(),
        onset = onsets.toArray(),
    )
}

/**
 * Integer-factor decimator with a windowed-sinc anti-alias filter, used to bring
 * high sample-rate sources down to ~22-24 kHz before spectral analysis.
 */
class Decimator(val factor: Int, taps: Int = TAPS) {
    companion object { const val TAPS = 31 }

    private val h: FloatArray
    private val hist: FloatArray
    private var histLen = 0
    private var phase = 0

    init {
        require(factor >= 1)
        val m = if (factor == 1) 1 else taps
        h = FloatArray(m)
        if (factor == 1) h[0] = 1f else {
            val fc = 0.45 / factor
            var sum = 0.0
            val mid = (m - 1) / 2.0
            val tmp = DoubleArray(m) { i ->
                val x = i - mid
                val sinc = if (x == 0.0) 2 * fc else sin(2 * PI * fc * x) / (PI * x)
                val w = 0.42 - 0.5 * cos(2 * PI * i / (m - 1)) + 0.08 * cos(4 * PI * i / (m - 1))
                sinc * w
            }
            for (v in tmp) sum += v
            for (i in 0 until m) h[i] = (tmp[i] / sum).toFloat()
        }
        hist = FloatArray(h.size)
    }

    /** Decimates [count] samples of [input] into [out]; returns the number of output samples. */
    fun process(input: FloatArray, count: Int, out: FloatArray): Int {
        if (factor == 1) {
            System.arraycopy(input, 0, out, 0, count); return count
        }
        var o = 0
        val m = h.size
        for (i in 0 until count) {
            // circular history, newest at index histLen % m
            hist[histLen % m] = input[i]
            histLen++
            phase++
            if (phase == factor) {
                phase = 0
                var acc = 0f
                var idx = histLen - 1
                for (t in 0 until m) {
                    val v = if (idx >= 0) hist[idx % m] else 0f
                    acc += h[t] * v
                    idx--
                }
                out[o++] = acc
            }
        }
        return o
    }
}
