package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin
import kotlin.random.Random

/**
 * Deterministic generator of complete test songs with real structure: an introduction, verses
 * and choruses with different chords and melodies, a bridge, and one of several kinds of ending,
 * optionally surrounded by silence. Used to check that Seemless joins the END of a song to its
 * BEGINNING — songs deliberately contain repeated choruses, which a transition must not use.
 */
object SongBuilder {
    const val SR = 44100

    enum class Intro { PAD, DRUMS, FADE_IN, GROOVE }
    enum class Ending { FADE_OUT, FINAL_CHORD, HARD_STOP, DRUM_OUTRO, MELODIC, SPOKEN }

    data class Spec(
        val name: String,
        val bpm: Double = 120.0,
        /** Tempo of the introduction (differs from [bpm] for tempo-clash songs). */
        val introBpm: Double = bpm,
        /** MIDI note of the tonic (57 = A). */
        val key: Int = 57,
        val minor: Boolean = true,
        /** Key change (semitones) applied to the last chorus and the ending. */
        val endKeyShift: Int = 0,
        val intro: Intro = Intro.GROOVE,
        val introBars: Int = 4,
        val ending: Ending = Ending.FADE_OUT,
        val endingBars: Int = 4,
        val leadSilence: Double = 0.0,
        val trailSilence: Double = 0.0,
        val seed: Int = 1,
        /** Shorter arrangement (4-bar sections, no bridge) for on-device tests. */
        val compact: Boolean = false,
    )

    class Song(
        val spec: Spec,
        /** Interleaved stereo. */
        val samples: FloatArray,
        val introStartSec: Double,
        /** Where the ending section (fade, final chord, outro…) begins. */
        val endingStartSec: Double,
        /** Last audible moment before trailing silence. */
        val contentEndSec: Double,
        /** Chorus start times (the repeated internal material). */
        val chorusStarts: List<Double>,
    ) {
        val frames: Int get() = samples.size / 2
        val seconds: Double get() = frames.toDouble() / SR
    }

    private fun hz(m: Double) = 440.0 * 2.0.pow((m - 69) / 12)

    private class Mix(n: Int) {
        val l = FloatArray(n)
        val r = FloatArray(n)
        fun add(i: Int, v: Double, pan: Double) {
            if (i in l.indices) { l[i] += (v * (1 - pan)).toFloat(); r[i] += (v * (1 + pan)).toFloat() }
        }
    }

    fun build(spec: Spec): Song {
        val rnd = Random(spec.seed)
        val scale = if (spec.minor) intArrayOf(0, 2, 3, 5, 7, 8, 10) else intArrayOf(0, 2, 4, 5, 7, 9, 11)
        // chord progressions as scale degrees
        val verseProg = if (spec.minor) intArrayOf(0, 5, 2, 6) else intArrayOf(0, 4, 5, 3)
        val chorusProg = if (spec.minor) intArrayOf(5, 6, 0, 4) else intArrayOf(3, 4, 0, 5)
        val bridgeProg = intArrayOf(3, 4, 3, 4)
        val introBar = 4 * 60.0 / spec.introBpm
        val bar = 4 * 60.0 / spec.bpm

        // timeline of sections: (name, bars, progression, tempo bar length, key shift)
        data class Sec(val kind: String, val bars: Int, val prog: IntArray, val barLen: Double, val shift: Int)
        val secs = ArrayList<Sec>()
        val len = if (spec.compact) 4 else 8
        secs += Sec("intro", spec.introBars, verseProg, introBar, 0)
        secs += Sec("verse", len, verseProg, bar, 0)
        secs += Sec("chorus", len, chorusProg, bar, 0)
        secs += Sec("verse", len, verseProg, bar, 0)
        secs += Sec("chorus", len, chorusProg, bar, 0)
        if (!spec.compact) secs += Sec("bridge", 4, bridgeProg, bar, 0)
        secs += Sec("chorus", len, chorusProg, bar, spec.endKeyShift)
        val endingLen = when (spec.ending) {
            Ending.FINAL_CHORD -> bar + 4.5
            Ending.SPOKEN -> 7.0
            else -> spec.endingBars * bar
        }
        val musicLen = secs.sumOf { it.bars * it.barLen } + endingLen
        val total = spec.leadSilence + musicLen + spec.trailSilence
        val n = (total * SR).toInt()
        val mix = Mix(n)
        val melodies = HashMap<String, IntArray>()
        fun melodyFor(kind: String) = melodies.getOrPut(kind) { IntArray(16) { scale[rnd.nextInt(scale.size)] + 12 * rnd.nextInt(2) } }

        fun chordNotes(root: Int, degree: Int): List<Double> {
            val d = degree % 7
            val notes = listOf(d, d + 2, d + 4).map { deg -> root + scale[deg % 7] + 12 * (deg / 7) }
            return notes.map { it.toDouble() }
        }

        fun pad(start: Double, dur: Double, notes: List<Double>, level: Double, decay: Double = 0.0) {
            val s = (start * SR).toInt(); val len = (dur * SR).toInt()
            for (k in 0 until len) {
                val t = k.toDouble() / SR
                val env = minOf(1.0, k / (0.03 * SR), (len - k) / (0.03 * SR)) * (if (decay > 0) exp(-t / decay) else 1.0)
                var v = 0.0
                for ((q, m) in notes.withIndex()) v += sin(2 * PI * hz(m) * t + q) * (1.0 - 0.15 * q)
                v += 0.25 * sin(2 * PI * hz(notes[0] + 12) * t)
                mix.add(s + k, v * level * env, -0.25)
            }
        }
        fun bass(start: Double, dur: Double, note: Double, level: Double) {
            val s = (start * SR).toInt(); val len = (dur * SR).toInt()
            val f = hz(note)
            for (k in 0 until len) {
                val t = k.toDouble() / SR
                val env = minOf(1.0, k / 60.0) * exp(-t * 4) * minOf(1.0, (len - k) / 200.0)
                mix.add(s + k, (sin(2 * PI * f * t) + 0.3 * sin(4 * PI * f * t)) * level * env, 0.05)
            }
        }
        fun kick(start: Double, level: Double) {
            val s = (start * SR).toInt()
            var ph = 0.0
            for (k in 0 until (0.25 * SR).toInt()) {
                val t = k.toDouble() / SR
                ph += 2 * PI * (48 + 90 * exp(-t * 35)) / SR
                mix.add(s + k, sin(ph) * level * exp(-t * 14), 0.0)
            }
        }
        fun snare(start: Double, level: Double, seed: Int) {
            val s = (start * SR).toInt()
            val r = Random(seed)
            for (k in 0 until (0.18 * SR).toInt()) {
                val t = k.toDouble() / SR
                mix.add(s + k, ((r.nextDouble() * 2 - 1) * exp(-t * 22) + sin(2 * PI * 185 * t) * 0.4 * exp(-t * 30)) * level, 0.1)
            }
        }
        fun hat(start: Double, level: Double, open: Boolean) {
            val s = (start * SR).toInt()
            var prev = 0.0
            val dec = if (open) 0.06 else 0.012
            for (k in 0 until ((if (open) 0.2 else 0.05) * SR).toInt()) {
                val x = rnd.nextDouble() * 2 - 1
                val hp = x - prev; prev = x
                mix.add(s + k, hp * level * exp(-k / (dec * SR)), 0.35)
            }
        }
        fun lead(start: Double, dur: Double, note: Double, level: Double) {
            val s = (start * SR).toInt(); val len = (dur * SR).toInt()
            val f = hz(note)
            for (k in 0 until len) {
                val t = k.toDouble() / SR
                val vib = 1 + 0.004 * sin(2 * PI * 5.5 * t)
                val env = minOf(1.0, k / (0.01 * SR)) * exp(-t * 1.2) * minOf(1.0, (len - k) / (0.02 * SR))
                mix.add(s + k, (sin(2 * PI * f * vib * t) + 0.35 * sin(4 * PI * f * t) + 0.15 * sin(6 * PI * f * t)) * level * env, -0.35)
            }
        }
        fun crash(start: Double, level: Double) {
            val s = (start * SR).toInt()
            var prev = 0.0
            for (k in 0 until (2.5 * SR).toInt()) {
                val x = rnd.nextDouble() * 2 - 1
                val hp = x - prev; prev = x
                mix.add(s + k, hp * level * exp(-k / (0.7 * SR)), 0.2)
            }
        }

        fun drums(barStart: Double, barLen: Double, level: Double, busy: Boolean, barIndex: Int) {
            val beat = barLen / 4
            for (b in 0 until 4) {
                val t = barStart + b * beat
                if (b == 0 || b == 2 || (busy && b == 3 && barIndex % 2 == 1)) kick(t, 0.55 * level)
                if (b == 1 || b == 3) snare(t, 0.22 * level, 500 + b)
                for (h in 0 until 2) hat(t + h * beat / 2, 0.05 * level, open = busy && h == 1 && b == 3)
            }
        }

        var t = spec.leadSilence
        val chorusStarts = ArrayList<Double>()
        var barCounter = 0
        for (sec in secs) {
            if (sec.kind == "chorus") chorusStarts += t
            val root = spec.key + sec.shift
            val mel = melodyFor(sec.kind)
            for (b in 0 until sec.bars) {
                val bs = t + b * sec.barLen
                val degree = sec.prog[b % sec.prog.size]
                val notes = chordNotes(root, degree)
                val intro = sec.kind == "intro"
                val fadeIn = if (intro && spec.intro == Intro.FADE_IN) (b + 0.5) / sec.bars else 1.0
                val padLevel = when {
                    intro && spec.intro == Intro.DRUMS -> 0.0
                    sec.kind == "chorus" -> 0.05
                    else -> 0.04
                }
                if (padLevel > 0) pad(bs, sec.barLen, notes, padLevel * fadeIn)
                val withDrums = !intro || spec.intro == Intro.DRUMS || spec.intro == Intro.GROOVE || spec.intro == Intro.FADE_IN
                if (withDrums) drums(bs, sec.barLen, fadeIn * if (sec.kind == "chorus") 1.1 else 0.9, sec.kind == "chorus", barCounter)
                if (!intro || spec.intro != Intro.DRUMS) {
                    for (q in 0 until 4) bass(bs + q * sec.barLen / 4, sec.barLen / 4, notes[0] - 24, 0.22 * fadeIn * if (intro && spec.intro == Intro.PAD) 0.4 else 1.0)
                }
                if (!intro && sec.kind != "bridge") {
                    for (q in 0 until 4) {
                        val note = root + 12 + mel[(b * 4 + q) % mel.size]
                        lead(bs + q * sec.barLen / 4, sec.barLen / 4, note.toDouble(), if (sec.kind == "chorus") 0.07 else 0.055)
                    }
                }
                barCounter++
            }
            t += sec.bars * sec.barLen
        }
        val endingStart = t
        val endRoot = spec.key + spec.endKeyShift
        when (spec.ending) {
            Ending.FADE_OUT, Ending.HARD_STOP -> {
                val mel = melodyFor("chorus")
                for (b in 0 until spec.endingBars) {
                    val bs = t + b * bar
                    val notes = chordNotes(endRoot, chorusProg[b % 4])
                    pad(bs, bar, notes, 0.05)
                    drums(bs, bar, 1.1, true, barCounter++)
                    for (q in 0 until 4) {
                        bass(bs + q * bar / 4, bar / 4, notes[0] - 24, 0.22)
                        lead(bs + q * bar / 4, bar / 4, (endRoot + 12 + mel[(b * 4 + q) % mel.size]).toDouble(), 0.07)
                    }
                }
            }
            Ending.DRUM_OUTRO -> for (b in 0 until spec.endingBars) drums(t + b * bar, bar, 1.1, true, barCounter++)
            Ending.MELODIC -> {
                val mel = melodyFor("verse")
                for (b in 0 until spec.endingBars) {
                    val bs = t + b * bar
                    val notes = chordNotes(endRoot, verseProg[b % 4])
                    pad(bs, bar, notes, 0.03)
                    for (q in 0 until 2) lead(bs + q * bar / 2, bar / 2, (endRoot + 12 + mel[(b * 2 + q) % mel.size]).toDouble(), 0.07)
                }
            }
            Ending.FINAL_CHORD -> {
                // one last bar of groove, then the tonic chord rings out
                val notes = chordNotes(endRoot, chorusProg[3])
                pad(t, bar, notes, 0.05)
                drums(t, bar, 1.0, false, barCounter++)
                val hit = t + bar
                kick(hit, 0.6); crash(hit, 0.12)
                pad(hit, 4.5, chordNotes(endRoot, 0), 0.09, decay = 1.1)
                bass(hit, 4.5, endRoot - 24.0, 0.3)
            }
            Ending.SPOKEN -> {
                // speech-like bursts: formant-filtered noise, irregular syllables
                var p = t + 0.3
                val r = Random(spec.seed + 99)
                while (p < t + 6.6) {
                    val syl = 0.12 + r.nextDouble() * 0.18
                    val f1 = 400.0 + r.nextDouble() * 500
                    val s = (p * SR).toInt()
                    var y1 = 0.0; var y2 = 0.0
                    val w = 2 * PI * f1 / SR
                    val rr = 0.97
                    for (k in 0 until (syl * SR).toInt()) {
                        val tt = k.toDouble() / SR
                        val src = (r.nextDouble() * 2 - 1) * 0.2 + 0.8 * sin(2 * PI * 120 * tt).let { if (it > 0.9) 1.0 else 0.0 }
                        val y = src + 2 * rr * kotlin.math.cos(w) * y1 - rr * rr * y2
                        y2 = y1; y1 = y
                        val env = sin(PI * tt / syl)
                        mix.add(s + k, y * 0.012 * env, 0.0)
                    }
                    p += syl + 0.05 + r.nextDouble() * 0.25
                }
            }
        }
        // fade-out and hard stop shaping
        val es = (endingStart * SR).toInt()
        val ee = ((endingStart + endingLen) * SR).toInt().coerceAtMost(n)
        if (spec.ending == Ending.FADE_OUT) {
            for (i in es until n) {
                val g = (1.0 - (i - es).toDouble() / (ee - es)).coerceIn(0.0, 1.0)
                val gg = g * g
                mix.l[i] = (mix.l[i] * gg).toFloat(); mix.r[i] = (mix.r[i] * gg).toFloat()
            }
        }
        // nothing may ring past the end of the music (silence must be real silence)
        val stop = ee
        val ramp = (0.005 * SR).toInt()
        for (i in maxOf(0, stop - ramp) until n) {
            val g = if (i >= stop) 0.0 else (stop - i).toDouble() / ramp
            mix.l[i] = (mix.l[i] * g).toFloat(); mix.r[i] = (mix.r[i] * g).toFloat()
        }
        val lead = (spec.leadSilence * SR).toInt()
        for (i in 0 until minOf(lead, n)) { mix.l[i] = 0f; mix.r[i] = 0f }
        // normalise to a realistic level
        var peak = 0f
        for (i in 0 until n) peak = maxOf(peak, kotlin.math.abs(mix.l[i]), kotlin.math.abs(mix.r[i]))
        val g = if (peak > 0) 0.8f / peak else 1f
        val out = FloatArray(n * 2)
        for (i in 0 until n) { out[2 * i] = mix.l[i] * g; out[2 * i + 1] = mix.r[i] * g }
        val contentEnd = when (spec.ending) {
            Ending.FADE_OUT -> endingStart + endingLen * 0.9 // the very end is inaudible
            else -> endingStart + endingLen
        }
        return Song(spec, out, spec.leadSilence, endingStart, contentEnd, chorusStarts)
    }

    /** The test catalogue: different structures, tempos, keys and endings. */
    val catalogue: List<Spec> = listOf(
        Spec("pop_fade_out", bpm = 120.0, intro = Intro.GROOVE, ending = Ending.FADE_OUT, endingBars = 6, seed = 1),
        Spec("ballad_final_chord", bpm = 84.0, key = 60, minor = false, intro = Intro.PAD, ending = Ending.FINAL_CHORD, leadSilence = 1.0, trailSilence = 2.5, seed = 2),
        Spec("drum_bookends", bpm = 128.0, key = 50, intro = Intro.DRUMS, ending = Ending.DRUM_OUTRO, endingBars = 4, seed = 3),
        Spec("melodic_ending", bpm = 100.0, key = 55, minor = false, intro = Intro.PAD, ending = Ending.MELODIC, endingBars = 4, seed = 4),
        Spec("silent_edges_hard_stop", bpm = 112.0, key = 52, intro = Intro.GROOVE, ending = Ending.HARD_STOP, endingBars = 2, leadSilence = 2.0, trailSilence = 4.0, seed = 5),
        Spec("fade_in_fade_out", bpm = 96.0, key = 62, intro = Intro.FADE_IN, introBars = 4, ending = Ending.FADE_OUT, endingBars = 4, seed = 6),
        Spec("tempo_key_clash", bpm = 140.0, introBpm = 88.0, key = 60, minor = false, endKeyShift = 6, intro = Intro.PAD, ending = Ending.HARD_STOP, endingBars = 2, seed = 7),
        Spec("spoken_ending", bpm = 118.0, key = 53, intro = Intro.GROOVE, ending = Ending.SPOKEN, seed = 8),
    )
}
