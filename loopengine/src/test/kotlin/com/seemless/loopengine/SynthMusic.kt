package com.seemless.loopengine

import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin
import kotlin.random.Random

/**
 * Deterministic test-music generator. Produces real multi-instrument audio (pad chords, bass,
 * kick, snare, randomised hi-hats, melody) with a known phrase structure so loop detection can be
 * verified against ground truth.
 */
object SynthMusic {

    const val SR = 44100

    private fun midiHz(m: Double) = 440.0 * 2.0.pow((m - 69) / 12)

    // 8-bar progression: C, Am, F, G, C, Am, Dm, G (root MIDI notes, minor flags)
    private val roots = intArrayOf(60, 57, 53, 55, 60, 57, 50, 55)
    private val minor = booleanArrayOf(false, true, false, false, false, true, true, false)
    private val melody = intArrayOf(72, 74, 76, 79, 76, 74, 72, 69, 71, 72, 74, 72, 69, 67, 69, 71)

    data class Song(val samples: FloatArray, val channels: Int, val introSec: Double, val phraseSec: Double, val phrases: Int, val outroSec: Double)

    /**
     * Intro (pad on a foreign chord) + [phrases] identical 8-bar phrases at [bpm] + fading outro.
     */
    fun song(bpm: Double = 120.0, phrases: Int = 4, introSec: Double = 8.0, outroSec: Double = 8.0, seed: Int = 7): Song {
        val beat = 60.0 / bpm
        val bar = beat * 4
        val phraseSec = bar * 8
        val total = introSec + phrases * phraseSec + outroSec
        val n = (total * SR).toInt()
        val l = FloatArray(n)
        val r = FloatArray(n)
        val rnd = Random(seed)

        fun add(i: Int, v: Double, pan: Double = 0.0) {
            if (i in 0 until n) { l[i] += (v * (1 - pan)).toFloat(); r[i] += (v * (1 + pan)).toFloat() }
        }

        // Intro: sustained E minor pad, slowly swelling
        val introN = (introSec * SR).toInt()
        val introNotes = doubleArrayOf(52.0, 55.0, 59.0, 64.0)
        for (i in 0 until introN) {
            val t = i.toDouble() / SR
            val env = (t / introSec).coerceIn(0.0, 1.0) * 0.6 + 0.1
            var v = 0.0
            for (m in introNotes) v += sin(2 * PI * midiHz(m) * t) * 0.06
            add(i, v * env)
        }

        val bodyStart = introSec
        val bodyEnd = introSec + phrases * phraseSec
        // body + outro (outro continues the groove while fading)
        var t0 = bodyStart
        var barIndex = 0
        while (t0 < total - 1e-9) {
            val chord = barIndex % 8
            val root = roots[chord].toDouble()
            val third = root + if (minor[chord]) 3 else 4
            val fifth = root + 7
            val barStart = (t0 * SR).toInt()
            val barLen = (bar * SR).toInt()
            // pad
            for (k in 0 until barLen) {
                val i = barStart + k
                if (i >= n) break
                val t = i.toDouble() / SR
                val ramp = minOf(1.0, k / (0.01 * SR), (barLen - k) / (0.01 * SR))
                val v = (sin(2 * PI * midiHz(root) * t) + sin(2 * PI * midiHz(third) * t) * 0.8 +
                    sin(2 * PI * midiHz(fifth) * t) * 0.7) * 0.05 * ramp
                add(i, v, -0.2)
            }
            for (b in 0 until 4) {
                val bs = barStart + (b * beat * SR).toInt()
                // bass pluck
                val bassHz = midiHz(root - 24)
                for (k in 0 until (beat * SR).toInt()) {
                    val tt = k.toDouble() / SR
                    add(bs + k, sin(2 * PI * bassHz * tt) * 0.25 * exp(-tt * 6) * minOf(1.0, k / 44.0), 0.1)
                }
                if (b == 0 || b == 2) { // kick
                    var ph = 0.0
                    for (k in 0 until (0.2 * SR).toInt()) {
                        val tt = k.toDouble() / SR
                        ph += 2 * PI * (50 + 70 * exp(-tt * 30)) / SR
                        add(bs + k, sin(ph) * 0.5 * exp(-tt * 18))
                    }
                } else { // snare: fixed noise pattern so repeats are identical
                    val sn = Random(1000 + b)
                    for (k in 0 until (0.15 * SR).toInt()) {
                        val tt = k.toDouble() / SR
                        add(bs + k, (sn.nextDouble() * 2 - 1) * 0.25 * exp(-tt * 25) + sin(2 * PI * 190 * tt) * 0.1 * exp(-tt * 30))
                    }
                }
                // hi-hats on 8ths with fresh random noise every time (realistic variation)
                for (h in 0 until 2) {
                    val hs = bs + (h * beat / 2 * SR).toInt()
                    var prev = 0.0
                    for (k in 0 until (0.04 * SR).toInt()) {
                        val x = rnd.nextDouble() * 2 - 1
                        val hp = x - prev; prev = x
                        add(hs + k, hp * 0.04 * exp(-k / (0.008 * SR)), 0.3)
                    }
                }
                // melody: two notes per beat
                for (h in 0 until 2) {
                    val note = melody[((chord * 2 + b / 2) * 2 + h) % melody.size].toDouble()
                    val ms = bs + (h * beat / 2 * SR).toInt()
                    val len = (beat / 2 * SR).toInt()
                    for (k in 0 until len) {
                        val tt = k.toDouble() / SR
                        val env = minOf(1.0, k / 200.0) * exp(-tt * 3) * minOf(1.0, (len - k) / 200.0)
                        add(ms + k, (sin(2 * PI * midiHz(note) * tt) + 0.3 * sin(4 * PI * midiHz(note) * tt)) * 0.07 * env, -0.3)
                    }
                }
            }
            t0 += bar
            barIndex++
        }
        // outro fade
        val fadeStart = (bodyEnd * SR).toInt()
        for (i in fadeStart until n) {
            val g = 1.0 - (i - fadeStart).toDouble() / (n - fadeStart)
            l[i] = (l[i] * g).toFloat(); r[i] = (r[i] * g).toFloat()
        }
        val out = FloatArray(n * 2)
        for (i in 0 until n) { out[2 * i] = l[i]; out[2 * i + 1] = r[i] }
        return Song(out, 2, introSec, phraseSec, phrases, outroSec)
    }

    /** A continuously evolving, never-repeating signal: gliding tones over changing filtered noise. */
    fun nonRepeating(seconds: Double = 60.0, seed: Int = 3): FloatArray {
        val n = (seconds * SR).toInt()
        val out = FloatArray(n)
        val rnd = Random(seed)
        var ph1 = 0.0; var ph2 = 0.0; var lp = 0.0
        for (i in 0 until n) {
            val t = i.toDouble() / SR
            val f1 = 80.0 * 2.0.pow(6.5 * t / seconds)          // monotonic glide across 6.5 octaves
            val f2 = 3000.0 * 2.0.pow(-3.0 * t / seconds) + 40 * sin(t * 0.7)
            ph1 += 2 * PI * f1 / SR; ph2 += 2 * PI * f2 / SR
            val cutoff = 0.02 + 0.9 * (t / seconds)               // noise gets steadily brighter
            lp += cutoff * ((rnd.nextDouble() * 2 - 1) - lp)
            val amp = 0.15 + 0.6 * (t / seconds)                 // and louder
            out[i] = ((sin(ph1) * 0.3 + sin(ph2) * 0.15 + lp * 0.3) * amp).toFloat()
        }
        return out
    }

    /** Stationary pink-ish noise texture (rain-like ambience). */
    fun ambience(seconds: Double = 60.0, seed: Int = 11): FloatArray {
        val n = (seconds * SR).toInt()
        val out = FloatArray(n)
        val rnd = Random(seed)
        var b0 = 0.0; var b1 = 0.0; var b2 = 0.0
        for (i in 0 until n) {
            val w = rnd.nextDouble() * 2 - 1
            b0 = 0.99765 * b0 + w * 0.0990460
            b1 = 0.96300 * b1 + w * 0.2965164
            b2 = 0.57000 * b2 + w * 1.0526913
            out[i] = ((b0 + b1 + b2 + w * 0.1848) * 0.08).toFloat()
        }
        return out
    }

    fun sine(seconds: Double, hz: Double, channels: Int = 1, amp: Double = 0.5): FloatArray {
        val n = (seconds * SR).toInt()
        val out = FloatArray(n * channels)
        for (i in 0 until n) {
            val v = (sin(2 * PI * hz * i / SR) * amp).toFloat()
            for (c in 0 until channels) out[i * channels + c] = v
        }
        return out
    }
}
