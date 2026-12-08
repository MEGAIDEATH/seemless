#!/usr/bin/env python3
"""Runs PyMusicLooper (reference implementation, MIT) on every WAV in a folder with the same 70 % minimum
loop length Seemless uses, and writes pymusiclooper-loops.json. Used only by CI for comparison; Seemless does
not depend on Python or PyMusicLooper."""
import json, os, sys, time
from pymusiclooper.core import MusicLooper
from pymusiclooper.exceptions import LoopNotFoundError

folder = sys.argv[1]
out = []
for name in sorted(os.listdir(folder)):
    if not name.endswith('.wav'):
        continue
    path = os.path.join(folder, name)
    t0 = time.time()
    ml = MusicLooper(path)
    rate = ml.mlaudio.rate
    total = ml.mlaudio.total_duration
    entry = {"file": name, "seconds": total, "loops": []}
    try:
        pairs = ml.find_loop_pairs(min_duration_multiplier=0.7)
        for p in pairs[:5]:
            entry["loops"].append({"start": p.loop_start / rate, "end": p.loop_end / rate, "score": float(p.score),
                                   "coverage_of_file": (p.loop_end - p.loop_start) / rate / total})
    except LoopNotFoundError as e:
        entry["error"] = str(e)
    entry["ms"] = int((time.time() - t0) * 1000)
    out.append(entry)
    print(name, entry["loops"][:1] or entry.get("error"), flush=True)
json.dump(out, open(os.path.join(folder, 'pymusiclooper-loops.json'), 'w'), indent=1)
