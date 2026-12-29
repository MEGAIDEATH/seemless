"""Two made-up songs (120 and 124 BPM) for the check of AutoMix Lab in the Simulator: two_songs.py <folder>"""
import array, math, random, sys, wave

RATE = 22050


def song(path, bpm, bars, quiet, root):
    beat = 60 / bpm
    out = array.array("h")
    noise = random.Random(1)
    for i in range(int(bars * 4 * beat * RATE)):
        t = i / RATE
        b = t / beat
        full = 0.25 if int(b) // 4 in quiet else 1.0
        inside, eighth = (b % 1) * beat, (b * 2 % 1) * beat / 2
        v = 0.5 * full * math.exp(-inside * 18) * math.sin(2 * math.pi * 55 * inside)
        v += 0.06 * full * math.exp(-eighth * 60) * noise.uniform(-1, 1)
        v += 0.15 * full * math.sin(2 * math.pi * root * (1, 1.19, 0.89, 1.06)[int(b) // 4 % 4] * t)
        pad = 0.03 * math.sin(2 * math.pi * 330 * t) + 0.03 * math.sin(2 * math.pi * 494 * t)
        out.extend((int(32000 * (v + pad)), int(32000 * (v - pad))))
    with wave.open(path, "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(out.tobytes())


song(sys.argv[1] + "/A 120.wav", 120, 32, range(28, 32), 55.0)
song(sys.argv[1] + "/B 124.wav", 124, 28, range(0, 8), 55.0)
