package com.seemless.loopengine

import java.io.IOException

/**
 * Minimal ISO base media file (MP4 / M4A) reader: enough to find the audio track, identify the codec
 * actually inside the container (an .m4a may hold AAC or ALAC) and locate every sample.
 */
class Mp4AudioTrack(
    /** Sample entry type: "alac", "mp4a", "fLaC", "Opus", "ac-3", ... */
    val codec: String,
    val sampleRate: Int,
    val channels: Int,
    /** Bits per sample from the sample entry (ALAC: the real bit depth). */
    val sampleSize: Int,
    /** mdhd timescale and duration (in timescale units). */
    val timescale: Long,
    val duration: Long,
    /** Codec-specific configuration: the ALAC magic cookie or the esds payload. */
    val config: ByteArray?,
    /** AAC object type from the esds decoder config (2 = AAC-LC, 5 = HE-AAC...), or 0. */
    val objectType: Int,
    val sampleOffsets: LongArray,
    val sampleSizes: IntArray,
    /** Duration of each sample in timescale units. */
    val sampleDurations: IntArray,
) {
    val sampleCount: Int get() = sampleSizes.size

    /** Human-readable name of the codec in the container. */
    val codecName: String get() = when (codec) {
        "alac" -> "Apple Lossless (ALAC)"
        "mp4a" -> when (objectType) { 2 -> "AAC-LC"; 5 -> "HE-AAC"; 29 -> "HE-AAC v2"; 0x6B, 0x69 -> "MP3 in MP4"; else -> "AAC" }
        "fLaC" -> "FLAC in MP4"
        "Opus" -> "Opus in MP4"
        "ac-3" -> "Dolby Digital (AC-3)"
        "ec-3" -> "Dolby Digital Plus (E-AC-3)"
        else -> codec
    }
}

object Mp4Reader {
    private class Box(val type: String, val start: Long, val headerSize: Int, val size: Long) {
        val bodyStart get() = start + headerSize
        val end get() = start + size
    }

    /** True if the file starts like an ISO BMFF file (an `ftyp` box). */
    fun looksLikeMp4(head: ByteArray): Boolean =
        head.size >= 8 && String(head, 4, 4, Charsets.ISO_8859_1).let { it == "ftyp" || it == "moov" || it == "wide" || it == "mdat" }

    fun readAudioTrack(input: SeekableInput): Mp4AudioTrack {
        val moov = children(input, 0, input.size).firstOrNull { it.type == "moov" } ?: throw IOException("Not an MP4 file (no moov box)")
        for (trak in children(input, moov.bodyStart, moov.end).filter { it.type == "trak" }) {
            val mdia = children(input, trak.bodyStart, trak.end).firstOrNull { it.type == "mdia" } ?: continue
            val mdiaKids = children(input, mdia.bodyStart, mdia.end)
            val hdlr = mdiaKids.firstOrNull { it.type == "hdlr" } ?: continue
            val handler = String(input.readFully(hdlr.bodyStart + 8, 4), Charsets.ISO_8859_1)
            if (handler != "soun") continue
            val mdhd = mdiaKids.firstOrNull { it.type == "mdhd" } ?: continue
            val mdhdData = input.readFully(mdhd.bodyStart, 32)
            val v = mdhdData[0].toInt()
            val timescale: Long
            val duration: Long
            if (v == 1) { timescale = u32(mdhdData, 20); duration = u64(mdhdData, 24) } else { timescale = u32(mdhdData, 12); duration = u32(mdhdData, 16) }
            val minf = mdiaKids.firstOrNull { it.type == "minf" } ?: continue
            val stbl = children(input, minf.bodyStart, minf.end).firstOrNull { it.type == "stbl" } ?: continue
            return parseStbl(input, stbl, timescale, duration)
        }
        throw IOException("The MP4 file has no audio track")
    }

    private fun parseStbl(input: SeekableInput, stbl: Box, timescale: Long, duration: Long): Mp4AudioTrack {
        val kids = children(input, stbl.bodyStart, stbl.end).associateBy { it.type }
        val stsd = kids["stsd"] ?: throw IOException("No sample description")
        val entry = children(input, stsd.bodyStart + 8, stsd.end).firstOrNull() ?: throw IOException("Empty sample description")
        val e = input.readFully(entry.bodyStart, 28)
        val version = u16(e, 8)
        var channels = u16(e, 16)
        var sampleSize = u16(e, 18)
        var sampleRate = (u32(e, 24) ushr 16).toInt()
        val entryChildrenStart = entry.bodyStart + 28 + when (version) { 1 -> 16; 2 -> 36; else -> 0 }
        var config: ByteArray? = null
        var objectType = 0
        if (entry.end > entryChildrenStart + 8) {
            for (c in children(input, entryChildrenStart, entry.end)) {
                when (c.type) {
                    "alac" -> {
                        // full box: version/flags then the 24-byte ALACSpecificConfig
                        val body = input.readFully(c.bodyStart, (c.size - c.headerSize).toInt())
                        config = if (body.size >= 28) body.copyOfRange(4, 28) else body
                        config?.let { cfg ->
                            if (cfg.size >= 24) {
                                sampleSize = cfg[5].toInt() and 0xff
                                channels = cfg[9].toInt() and 0xff
                                sampleRate = u32(cfg, 20).toInt()
                            }
                        }
                    }
                    "esds" -> {
                        val body = input.readFully(c.bodyStart, (c.size - c.headerSize).toInt().coerceAtMost(256))
                        config = body
                        objectType = esdsObjectType(body)
                    }
                }
            }
        }
        // sample sizes
        val stsz = kids["stsz"] ?: kids["stz2"] ?: throw IOException("No sample size table")
        val szHead = input.readFully(stsz.bodyStart, 12)
        val fixed = u32(szHead, 4).toInt()
        val count = u32(szHead, 8).toInt()
        val sizes = IntArray(count)
        if (fixed != 0) sizes.fill(fixed) else {
            val tab = input.readFully(stsz.bodyStart + 12, count * 4)
            for (i in 0 until count) sizes[i] = u32(tab, i * 4).toInt()
        }
        // chunk offsets
        val chunkOffsets: LongArray = when {
            kids["stco"] != null -> {
                val b = kids["stco"]!!; val n = u32(input.readFully(b.bodyStart + 4, 4), 0).toInt()
                val tab = input.readFully(b.bodyStart + 8, n * 4); LongArray(n) { u32(tab, it * 4) }
            }
            kids["co64"] != null -> {
                val b = kids["co64"]!!; val n = u32(input.readFully(b.bodyStart + 4, 4), 0).toInt()
                val tab = input.readFully(b.bodyStart + 8, n * 8); LongArray(n) { u64(tab, it * 8) }
            }
            else -> throw IOException("No chunk offset table")
        }
        // sample to chunk
        val stsc = kids["stsc"] ?: throw IOException("No sample-to-chunk table")
        val scN = u32(input.readFully(stsc.bodyStart + 4, 4), 0).toInt()
        val sc = input.readFully(stsc.bodyStart + 8, scN * 12)
        val offsets = LongArray(count)
        var sample = 0
        for (r in 0 until scN) {
            val firstChunk = u32(sc, r * 12).toInt() - 1
            val perChunk = u32(sc, r * 12 + 4).toInt()
            val lastChunk = if (r + 1 < scN) u32(sc, (r + 1) * 12).toInt() - 2 else chunkOffsets.size - 1
            for (chunk in firstChunk..lastChunk) {
                if (chunk !in chunkOffsets.indices) break
                var off = chunkOffsets[chunk]
                for (k in 0 until perChunk) {
                    if (sample >= count) break
                    offsets[sample] = off
                    off += sizes[sample]
                    sample++
                }
            }
        }
        // sample durations
        val durations = IntArray(count)
        kids["stts"]?.let { b ->
            val n = u32(input.readFully(b.bodyStart + 4, 4), 0).toInt()
            val tab = input.readFully(b.bodyStart + 8, n * 8)
            var s = 0
            for (r in 0 until n) {
                val c = u32(tab, r * 8).toInt(); val d = u32(tab, r * 8 + 4).toInt()
                for (k in 0 until c) { if (s < count) durations[s++] = d }
            }
        }
        val codec = String(input.readFully(entry.start + 4, 4), Charsets.ISO_8859_1)
        return Mp4AudioTrack(codec, sampleRate, channels, sampleSize, timescale, duration, config, objectType, offsets, sizes, durations)
    }

    private fun esdsObjectType(b: ByteArray): Int {
        // full box header (4), then descriptors: 0x03 ES_Descriptor > 0x04 DecoderConfigDescriptor
        var p = 4
        fun readLen(): Int { var len = 0; repeat(4) { val x = b[p++].toInt() and 0xff; len = (len shl 7) or (x and 0x7f); if (x and 0x80 == 0) return len }; return len }
        while (p < b.size - 2) {
            val tag = b[p++].toInt() and 0xff
            val len = readLen()
            when (tag) {
                0x03 -> { p += 2; val flags = b[p++].toInt() and 0xff; if (flags and 0x80 != 0) p += 2; if (flags and 0x40 != 0) p += 1 + (b[p].toInt() and 0xff); if (flags and 0x20 != 0) p += 2 }
                0x04 -> {
                    val oti = b[p].toInt() and 0xff
                    // the AudioSpecificConfig (tag 0x05) inside carries the real object type
                    var q = p + 13
                    if (q < b.size && (b[q].toInt() and 0xff) == 0x05) {
                        q++; var l = 0; repeat(4) { val x = b[q++].toInt() and 0xff; l = (l shl 7) or (x and 0x7f); if (x and 0x80 == 0) return@repeat }
                        if (q < b.size) { val aot = (b[q].toInt() and 0xff) ushr 3; if (aot != 0) return aot }
                    }
                    return if (oti == 0x40) 2 else oti
                }
                else -> p += len
            }
        }
        return 0
    }

    private fun children(input: SeekableInput, from: Long, to: Long): List<Box> {
        val out = ArrayList<Box>()
        var p = from
        while (p + 8 <= to) {
            val h = input.readFully(p, 16)
            if (h.size < 8) break
            var size = u32(h, 0)
            val type = String(h, 4, 4, Charsets.ISO_8859_1)
            var header = 8
            if (size == 1L && h.size >= 16) { size = u64(h, 8); header = 16 } else if (size == 0L) size = to - p
            if (size < header) break
            out += Box(type, p, header, size)
            p += size
        }
        return out
    }

    internal fun u16(b: ByteArray, o: Int) = ((b[o].toInt() and 0xff) shl 8) or (b[o + 1].toInt() and 0xff)
    internal fun u32(b: ByteArray, o: Int): Long = ((b[o].toLong() and 0xff) shl 24) or ((b[o + 1].toLong() and 0xff) shl 16) or ((b[o + 2].toLong() and 0xff) shl 8) or (b[o + 3].toLong() and 0xff)
    internal fun u64(b: ByteArray, o: Int): Long = (u32(b, o) shl 32) or u32(b, o + 4)
}
