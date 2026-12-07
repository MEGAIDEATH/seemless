package com.seemless.loopengine

import java.io.Closeable

/**
 * A seekable stream of decoded PCM audio, delivered as interleaved float frames in [-1, 1].
 *
 * Implementations: an Android MediaCodec decoder (app module), a raw WAV/AIFF reader
 * ([RawPcmSource]) and an in-memory array ([ArrayPcmSource], tests).
 *
 * Positions are always expressed in frames (one frame = one sample per channel).
 */
interface PcmSource : Closeable {
    val sampleRate: Int
    val channels: Int

    /** Total number of frames, or -1 when unknown. */
    val totalFrames: Long

    /** Frame index of the next frame [read] will return. */
    val position: Long

    /** Sample-accurate seek. Implementations must discard decoder pre-roll themselves. */
    fun seekTo(frame: Long)

    /**
     * Reads up to [maxFrames] interleaved frames into [dst] starting at index 0.
     * Returns the number of frames read, or 0 at end of stream.
     */
    fun read(dst: FloatArray, maxFrames: Int): Int

    /** Human-readable description of how the audio is decoded (shown in track info). */
    val decodedFormat: String get() = ""
}

/** Opens independent instances of the same audio (the loop renderer needs two at once). */
fun interface PcmSourceFactory {
    fun open(): PcmSource
}

/** Cooperative cancellation used by long-running analysis. */
fun interface CancellationSignal {
    fun isCancelled(): Boolean

    companion object {
        val NONE = CancellationSignal { false }
    }
}

class AnalysisCancelledException : RuntimeException("Loop analysis cancelled")

/** In-memory source. Used by tests and by short previews. */
class ArrayPcmSource(
    private val data: FloatArray,
    override val channels: Int,
    override val sampleRate: Int,
) : PcmSource {
    override val totalFrames: Long = (data.size / channels).toLong()
    override var position: Long = 0
        private set

    override fun seekTo(frame: Long) {
        position = frame.coerceIn(0, totalFrames)
    }

    override fun read(dst: FloatArray, maxFrames: Int): Int {
        val n = minOf(maxFrames.toLong(), totalFrames - position).toInt()
        if (n <= 0) return 0
        System.arraycopy(data, (position * channels).toInt(), dst, 0, n * channels)
        position += n
        return n
    }

    override fun close() {}
}

/** Reads exactly [frames] frames from [frameStart] into a new interleaved array (shorter at EOF). */
fun PcmSource.readRegion(frameStart: Long, frames: Int): FloatArray {
    seekTo(frameStart.coerceAtLeast(0))
    val out = FloatArray(frames * channels)
    val chunk = FloatArray(4096 * channels)
    var got = 0
    while (got < frames) {
        val n = read(chunk, minOf(4096, frames - got))
        if (n <= 0) break
        System.arraycopy(chunk, 0, out, got * channels, n * channels)
        got += n
    }
    return if (got == frames) out else out.copyOf(got * channels)
}

/** Down-mixes interleaved frames to mono. */
fun FloatArray.toMono(channels: Int): FloatArray {
    if (channels == 1) return this
    val frames = size / channels
    val out = FloatArray(frames)
    val inv = 1f / channels
    for (f in 0 until frames) {
        var s = 0f
        val base = f * channels
        for (c in 0 until channels) s += this[base + c]
        out[f] = s * inv
    }
    return out
}
