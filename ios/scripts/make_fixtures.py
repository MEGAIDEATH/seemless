#!/usr/bin/env python3
"""Writes the deterministic test audio used by the iOS port's tests (SeemlessCoreTests/Fixtures).

The same WAV files are analysed by the Kotlin loop detector (scripts/kotlin_goldens) to produce
goldens.json, so the Swift port is checked against the original implementation, not against itself.

  groove.wav   22.05 kHz stereo, 32 s: 120 BPM drums + bass + chords; 1-bar intro, a 4-bar phrase
               played three times, a fading outro. Clearly defined loop boundaries.
  ambient.wav  44.1 kHz mono, 26 s: a slow three-chord pad cycle with no beat (decimation path,
               texture matching).
  noise.wav    16 kHz mono, 12 s: noise with random level jumps; nothing repeats (no loop expected).
  silence_gap.wav 22.05 kHz mono, 20 s: a phrase separated by silence (silence handling).
Run with numpy; output is identical on every run (fixed seeds, 16-bit PCM).
"""
import struct, sys, os
import numpy as np

OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "Packages", "SeemlessCore", "Tests", "SeemlessCoreTests", "Fixtures")


def write_wav(path, data, rate):
    data = np.clip(data, -1, 1)
    if data.ndim == 1:
        data = data[:, None]
    pcm = np.round(data * 32767).astype("<i2")
    ch = pcm.shape[1]
    raw = pcm.tobytes()
    with open(path, "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", 36 + len(raw)) + b"WAVE")
        f.write(b"fmt " + struct.pack("<IHHIIHH", 16, 1, ch, rate, rate * ch * 2, ch * 2, 16))
        f.write(b"data" + struct.pack("<I", len(raw)) + raw)


def tone(freq, t, decay=0.0):
    env = np.exp(-decay * t) if decay else 1.0
    return np.sin(2 * np.pi * freq * t) * env


def groove():
    sr = 22050
    bpm, beat = 120, 0.5
    total = 32.0
    n = int(total * sr)
    t = np.arange(n) / sr
    out = np.zeros(n)
    rng = np.random.default_rng(1)
    hat = rng.standard_normal(int(0.03 * sr))
    chords = [[261.63, 329.63, 392.0], [220.0, 261.63, 329.63], [174.61, 220.0, 261.63], [196.0, 246.94, 293.66]]
    bass = [65.41, 55.0, 43.65, 49.0]
    phrase_start, bars_per_phrase, phrases = 2.0, 4, 3
    # intro: one bar of pad only
    seg = (t < phrase_start)
    out[seg] += 0.15 * sum(tone(f, t[seg]) for f in chords[0])
    for p in range(phrases):
        for bar in range(bars_per_phrase):
            b0 = phrase_start + (p * bars_per_phrase + bar) * 4 * beat
            for k in range(4):
                s = int((b0 + k * beat) * sr)
                if k in (0, 2):  # kick
                    L = int(0.25 * sr); tt = np.arange(L) / sr
                    out[s:s + L] += 0.6 * np.sin(2 * np.pi * (50 + 80 * np.exp(-tt * 30)) * tt) * np.exp(-tt * 9)
                else:  # snare-ish
                    L = int(0.15 * sr); tt = np.arange(L) / sr
                    out[s:s + L] += 0.25 * rng.standard_normal(L) * np.exp(-tt * 25)
                for h in (0, 0.25):
                    hs = int((b0 + k * beat + h) * sr)
                    out[hs:hs + len(hat)] += 0.05 * hat * np.exp(-np.arange(len(hat)) / sr * 80)
            s, e = int(b0 * sr), int((b0 + 4 * beat) * sr)
            tt = t[s:e] - b0
            out[s:e] += 0.12 * sum(tone(f, tt) for f in chords[bar]) * (0.6 + 0.4 * np.exp(-tt * 1.5))
            out[s:e] += 0.25 * tone(bass[bar], tt) * np.exp(-(tt % beat) * 4)
    end = phrase_start + phrases * bars_per_phrase * 4 * beat  # 26 s
    seg = t >= end
    tt = t[seg] - end
    out[seg] += 0.15 * sum(tone(f, tt) for f in chords[0]) * np.clip(1 - tt / 6, 0, 1)
    left = out
    right = np.roll(out, 7) * 0.95
    return np.stack([left, right], axis=1) * 0.8, sr


def ambient():
    sr = 44100
    n = int(26.0 * sr)
    t = np.arange(n) / sr
    chords = [[220.0, 277.18, 329.63], [196.0, 246.94, 293.66], [174.61, 220.0, 261.63]]
    out = np.zeros(n)
    rng = np.random.default_rng(2)
    noise = np.convolve(rng.standard_normal(n), np.ones(64) / 64, mode="same")
    for i in range(int(26.0 / 4) + 1):
        s, e = int(i * 4 * sr), min(n, int((i + 1) * 4 * sr))
        if s >= n:
            break
        tt = t[s:e] - i * 4
        env = np.minimum(1, tt / 0.8) * np.minimum(1, (4 - tt) / 0.8)
        out[s:e] += 0.18 * env * sum(tone(f, tt) + 0.3 * tone(2 * f, tt) for f in chords[i % 3])
    out += 0.03 * noise
    return out * 0.8, sr


def noise():
    sr = 16000
    n = int(12.0 * sr)
    rng = np.random.default_rng(3)
    x = rng.standard_normal(n) * 0.2
    levels = rng.uniform(0.1, 1.0, size=24)
    env = np.repeat(levels, n // 24 + 1)[:n]
    return x * env, sr


def silence_gap():
    sr = 22050
    n = int(20.0 * sr)
    t = np.arange(n) / sr
    out = np.zeros(n)
    for start in (1.0, 11.0):
        s, e = int(start * sr), int((start + 7.0) * sr)
        tt = t[s:e] - start
        out[s:e] = 0.3 * (tone(330, tt) + tone(440 + 20 * np.floor(tt), tt))
    return out, sr


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    for name, fn in [("groove", groove), ("ambient", ambient), ("noise", noise), ("silence_gap", silence_gap)]:
        data, sr = fn()
        write_wav(os.path.join(OUT, name + ".wav"), data, sr)
        print(name, sr, data.shape)
