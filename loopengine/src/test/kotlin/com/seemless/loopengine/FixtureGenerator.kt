package com.seemless.loopengine

import java.io.File

/**
 * Writes the deterministic test music used by the Android instrumented tests. CI converts these
 * WAV files to FLAC, MP3, Ogg Vorbis, Opus, AAC/M4A and AIFF with ffmpeg so that decoding and loop
 * detection are tested on real encoded audio through Android's own decoders.
 */
fun main(args: Array<String>) {
    val dir = File(args.firstOrNull() ?: "fixtures").apply { mkdirs() }
    val song = SynthMusic.song(bpm = 120.0, phrases = 3, introSec = 6.0, outroSec = 6.0)
    WavWriter.write16(File(dir, "song.wav"), song.samples, song.channels, SynthMusic.SR)
    // too short for any loop
    WavWriter.write16(File(dir, "short.wav"), song.samples.copyOf(5 * SynthMusic.SR * song.channels), song.channels, SynthMusic.SR)
    val noise = SynthMusic.nonRepeating(40.0)
    WavWriter.write16(File(dir, "nonrepeating.wav"), noise, 1, SynthMusic.SR)
    File(dir, "song.lrc").writeText(
        "[ti:Fixture Song]\n[ar:Seemless Tests]\n[00:01.00]أهلاً بالعالم\n[00:06.00]Second line ✓\n[00:12.50]Third line\n",
    )
    println("Fixtures written to ${dir.absolutePath}")
}
