package com.seemless.app.playback.engine

import android.content.Context
import android.net.Uri
import android.util.Log
import com.seemless.loopengine.Crossfade
import com.seemless.loopengine.rmsDb
import com.seemless.loopengine.toMono
import java.util.concurrent.ConcurrentHashMap

/**
 * Measures, once per file, how many frames a platform decoder's output labels shift after a
 * mid-file seek compared with decoding from the start (Android's AAC decoder is off by one AAC frame,
 * Vorbis by one short block, ...). The loop engine needs both paths to agree to the sample, because
 * the outgoing side of a seam is reached by playing and the incoming side by seeking.
 *
 * Method: decode linearly to a point T, take a reference window, seek to just before T and find the
 * lag that best aligns the seeked audio with the reference (normalised cross-correlation).
 */
object SeekCalibration {
    private const val TAG = "SeemlessPerf"
    private val cache = ConcurrentHashMap<String, Long>()

    fun isKnown(uri: Uri): Boolean = cache.containsKey(uri.toString())

    fun offsetFor(context: Context, uri: Uri): Long =
        cache[uri.toString()] ?: measure(context.applicationContext, uri).also { cache[uri.toString()] = it }

    private fun measure(context: Context, uri: Uri): Long = runCatching {
        MediaCodecPcmSource(context, uri, correctionOverride = 0L).use { src ->
            if (!src.needsCalibration) return@use 0L
            val sr = src.sampleRate
            val ch = src.channels
            val w = 4096
            val m = 4096
            val buf = FloatArray(4096 * ch)
            for (seconds in intArrayOf(8, 15, 4)) {
                val t0 = seconds.toLong() * sr
                if (src.totalFrames in 1 until t0 + w + m) continue
                src.seekTo(0)
                var pos = 0L
                while (pos < t0) {
                    val n = src.read(buf, minOf(4096L, t0 - pos).toInt())
                    if (n <= 0) break
                    pos += n
                }
                if (pos < t0) continue
                val ref = FloatArray(w * ch).also { src.read(it, w) }.toMono(ch)
                if (rmsDb(ref) < -50) continue
                src.seekTo(t0 - m)
                val wide = FloatArray((w + 2 * m) * ch).also { src.read(it, w + 2 * m) }.toMono(ch)
                var bestLag = 0
                var best = -2.0
                for (lag in -m..m) {
                    val r = Crossfade.correlation(ref, wide, 0, m + lag, w)
                    if (r > best) { best = r; bestLag = lag }
                }
                if (best > 0.9) {
                    Log.i(TAG, "seek calibration ${src.mime}: offset ${-bestLag} frames (rho %.4f)".format(best))
                    return@use -bestLag.toLong()
                }
            }
            Log.i(TAG, "seek calibration ${src.mime}: no reliable measurement, using 0")
            0L
        }
    }.getOrDefault(0L)
}
