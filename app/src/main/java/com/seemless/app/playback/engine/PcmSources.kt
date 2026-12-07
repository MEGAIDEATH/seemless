package com.seemless.app.playback.engine

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import com.seemless.loopengine.FileChannelInput
import com.seemless.loopengine.PcmSource
import com.seemless.loopengine.PcmSourceFactory
import com.seemless.loopengine.RawPcmSource
import com.seemless.loopengine.SeekableInput
import java.io.Closeable
import java.io.FileInputStream
import java.io.FileNotFoundException

/** Opens a content/file URI as random-access input. */
object ContentInput {
    fun open(context: Context, uri: Uri): SeekableInput {
        val pfd: ParcelFileDescriptor = context.contentResolver.openFileDescriptor(uri, "r")
            ?: throw FileNotFoundException("Cannot open $uri")
        val fis = FileInputStream(pfd.fileDescriptor)
        return FileChannelInput(fis.channel, Closeable { runCatching { fis.close() }; runCatching { pfd.close() } })
    }
}

/**
 * Chooses the decoding path for a file by sniffing its header:
 *  - WAV / RF64 / AIFF / AIFF-C (uncompressed) → [RawPcmSource]: exact, instant seeking and support
 *    for 24/32-bit and float PCM and AIFF, which Android's MediaExtractor does not handle;
 *  - everything else → [MediaCodecPcmSource] (platform decoders).
 */
object PcmSources {
    enum class Path { RAW_PCM, MEDIA_CODEC }

    fun pathFor(context: Context, uri: Uri): Path {
        val head = runCatching { ContentInput.open(context, uri).use { it.readFully(0, 12) } }.getOrNull() ?: return Path.MEDIA_CODEC
        if (head.size < 12) return Path.MEDIA_CODEC
        val id = String(head, 0, 4, Charsets.US_ASCII)
        val form = String(head, 8, 4, Charsets.US_ASCII)
        val raw = ((id == "RIFF" || id == "RF64") && form == "WAVE") || (id == "FORM" && (form == "AIFF" || form == "AIFC"))
        if (!raw) return Path.MEDIA_CODEC
        // only uncompressed variants; compressed WAV/AIFC falls back to the platform decoders
        return runCatching { RawPcmSource.open(ContentInput.open(context, uri)).close(); Path.RAW_PCM }.getOrDefault(Path.MEDIA_CODEC)
    }

    fun factory(context: Context, uri: Uri): PcmSourceFactory {
        val app = context.applicationContext
        return when (pathFor(app, uri)) {
            Path.RAW_PCM -> PcmSourceFactory { RawPcmSource.open(ContentInput.open(app, uri)) }
            Path.MEDIA_CODEC -> PcmSourceFactory { MediaCodecPcmSource(app, uri) }
        }
    }

    /** Opens one source, used to probe decodability during library scans and for info screens. */
    fun open(context: Context, uri: Uri): PcmSource = factory(context, uri).open()
}
