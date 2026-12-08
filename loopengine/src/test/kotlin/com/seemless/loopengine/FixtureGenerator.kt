package com.seemless.loopengine

import java.io.File

/**
 * Writes the deterministic test music used by the Android instrumented tests. CI converts these
 * WAV files to FLAC, MP3, Ogg Vorbis, Opus, AAC/M4A and AIFF with ffmpeg so that decoding and
 * full-song transitions are tested on real encoded audio through Android's own decoders.
 */
fun main(args: Array<String>) {
    val dir = File(args.firstOrNull() ?: "fixtures").apply { mkdirs() }
    // general decoding / metadata / UI fixture
    val song = SynthMusic.song(bpm = 120.0, phrases = 3, introSec = 6.0, outroSec = 6.0)
    WavWriter.write16(File(dir, "song.wav"), song.samples, song.channels, SynthMusic.SR)
    // songs with different structures for the full-song transition tests (compact arrangements)
    for (spec in SongBuilder.catalogue) {
        val s = SongBuilder.build(spec.copy(compact = true))
        WavWriter.write16(File(dir, "t_${spec.name}.wav"), s.samples, 2, SongBuilder.SR)
        File(dir, "t_${spec.name}.txt").writeText(
            "introStart=${s.introStartSec}\nendingStart=${s.endingStartSec}\ncontentEnd=${s.contentEndSec}\nchorusStarts=${s.chorusStarts.joinToString(",")}\nseconds=${s.seconds}\n",
        )
    }
    // too short for any transition
    val short = SongBuilder.build(SongBuilder.catalogue.first().copy(compact = true))
    WavWriter.write16(File(dir, "short.wav"), short.samples.copyOf(5 * SongBuilder.SR * 2), 2, SongBuilder.SR)
    val noise = SynthMusic.nonRepeating(40.0)
    WavWriter.write16(File(dir, "nonrepeating.wav"), noise, 1, SynthMusic.SR)
    File(dir, "song.lrc").writeText(
        "[ti:Fixture Song]\n[ar:Seemless Tests]\n[00:01.00]أهلاً بالعالم\n[00:06.00]Second line ✓\n[00:12.50]Third line\n",
    )
    println("Fixtures written to ${dir.absolutePath}")
}
