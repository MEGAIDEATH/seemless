package com.seemless.app.library

import android.content.Context
import android.media.MediaCodecList
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import com.seemless.app.playback.engine.ContentInput
import com.seemless.core.metadata.TagData
import com.seemless.core.metadata.TagReader
import com.seemless.loopengine.AlacPcmSource
import com.seemless.loopengine.RawPcmParser

/** Everything Seemless learns about a file during a library scan (no audio decoding involved). */
data class ExtractedMetadata(
    val tags: TagData,
    val durationMs: Long,
    val codec: String?,
    val sampleRate: Int?,
    val bitDepth: Int?,
    val channels: Int?,
    val bitrate: Int?,
    val playable: Boolean,
    val unsupportedReason: String?,
)

/**
 * Reads tags with Seemless's own parsers (not just MediaStore, whose fields differ by format) and
 * verifies playability without decoding: uncompressed WAV/AIFF must parse as PCM, everything else
 * needs an audio track the platform extractor understands *and* an installed decoder for it.
 */
class MetadataExtractor(private val context: Context) {

    fun extract(uri: Uri, fallbackDurationMs: Long?): ExtractedMetadata {
        val tags = runCatching { ContentInput.open(context, uri).use { TagReader.read(it) } }.getOrDefault(TagData())
        val tech = tags.tech
        // Raw PCM path (WAV/AIFF): exact properties from the header.
        val raw = runCatching { ContentInput.open(context, uri).use { RawPcmParser.parse(it) } }.getOrNull()
        if (raw != null) {
            val duration = raw.totalFrames * 1000 / raw.sampleRate
            return ExtractedMetadata(
                tags, duration, if (raw.sampleFormat.name.startsWith("FLOAT")) "PCM (float)" else "PCM (${raw.container})",
                raw.sampleRate, raw.bitsPerSample, raw.channels, raw.sampleRate * raw.channels * raw.bitsPerSample,
                playable = true, unsupportedReason = null,
            )
        }
        // Apple Lossless in MP4/M4A: decoded by Seemless itself, so it plays on every device
        val alac = runCatching { AlacPcmSource.openIfAlac(ContentInput.open(context, uri)) }.getOrNull()
        if (alac != null) {
            alac.use { a ->
                val bits = a.decodedFormat.substringAfter("Apple Lossless ").substringBefore("-bit").toIntOrNull()
                return ExtractedMetadata(
                    tags, a.totalFrames * 1000 / a.sampleRate, "ALAC", a.sampleRate, bits ?: tech?.bitsPerSample, a.channels,
                    null, playable = true, unsupportedReason = null,
                )
            }
        }
        val ex = MediaExtractor()
        try {
            ex.setDataSource(context, uri, null)
            var fmt: MediaFormat? = null
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) { fmt = f; break }
            }
            if (fmt == null) return unplayable(tags, fallbackDurationMs, "No audio stream found")
            val mime = fmt.getString(MediaFormat.KEY_MIME)!!
            val decoder = runCatching { MediaCodecList(MediaCodecList.REGULAR_CODECS).findDecoderForFormat(fmt) }.getOrNull()
            val duration = if (fmt.containsKey(MediaFormat.KEY_DURATION)) fmt.getLong(MediaFormat.KEY_DURATION) / 1000 else fallbackDurationMs ?: 0
            val rate = if (fmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE) else null
            val ch = if (fmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT) else null
            val br = if (fmt.containsKey(MediaFormat.KEY_BIT_RATE)) fmt.getInteger(MediaFormat.KEY_BIT_RATE) else null
            val codecName = tech?.codec ?: codecLabel(mime)
            return ExtractedMetadata(
                tags, duration, codecName, tech?.sampleRate ?: rate, tech?.bitsPerSample, tech?.channels ?: ch, br,
                playable = decoder != null,
                unsupportedReason = if (decoder == null) "No decoder for ${codecLabel(mime)} on this device" else null,
            )
        } catch (e: Exception) {
            return unplayable(tags, fallbackDurationMs, "The file could not be opened (${e.javaClass.simpleName})")
        } finally {
            ex.release()
        }
    }

    private fun unplayable(tags: TagData, dur: Long?, reason: String) =
        ExtractedMetadata(tags, dur ?: 0, tags.tech?.codec, tags.tech?.sampleRate, tags.tech?.bitsPerSample, tags.tech?.channels, null, false, reason)

    companion object {
        fun codecLabel(mime: String): String = when (mime) {
            "audio/mpeg" -> "MP3"
            "audio/mp4a-latm" -> "AAC"
            "audio/flac" -> "FLAC"
            "audio/vorbis" -> "Vorbis"
            "audio/opus" -> "Opus"
            "audio/raw" -> "PCM"
            "audio/alac" -> "ALAC"
            "audio/ac3" -> "AC-3"
            "audio/eac3" -> "E-AC-3"
            "audio/3gpp" -> "AMR-NB"
            "audio/amr-wb" -> "AMR-WB"
            "audio/x-ms-wma" -> "WMA"
            else -> mime.removePrefix("audio/").uppercase()
        }

        val AUDIO_EXTENSIONS = setOf("mp3", "flac", "ogg", "oga", "opus", "m4a", "m4b", "mp4", "aac", "wav", "aif", "aiff", "aifc", "wma", "mka", "webm", "3gp", "amr", "alac")
    }
}
