#!/usr/bin/env python3
"""Compares Seemless's Smart Loop results with PyMusicLooper's on the same recordings and writes a Markdown
report. Agreement means Seemless's first loop has the same length (±0.1 s) as one of PyMusicLooper's five best
and starts within 2 s of it (the same loop shifted by whole bars repeats the same music)."""
import json, sys
folder = sys.argv[1]
ours = {e["file"]: e for e in json.load(open(f"{folder}/seemless-loops.json"))}
ref = {e["file"]: e for e in json.load(open(f"{folder}/pymusiclooper-loops.json"))}
rows = ["| Recording | Length | PyMusicLooper best (score) | Seemless best (coverage, score) | Agreement |", "|---|---|---|---|---|"]
agree = both_none = disagree = 0
for name in sorted(set(ours) | set(ref)):
    o = ours.get(name, {}); r = ref.get(name, {})
    ol = o.get("loops", []); rl = r.get("loops", [])
    fmt = lambda l: f"{l['start']:.2f}–{l['end']:.2f} s"
    rtxt = f"{fmt(rl[0])} ({rl[0]['score']:.2f})" if rl else "none"
    otxt = f"{fmt(ol[0])} ({ol[0]['coverage']*100:.0f} %, {ol[0]['score']:.2f})" if ol else "No suitable loop found"
    if not ol and not rl: verdict = "both: none"; both_none += 1
    elif ol and any(abs((ol[0]['end']-ol[0]['start']) - (x['end']-x['start'])) <= 0.1 and abs(ol[0]['start'] - x['start']) <= 2.0 for x in rl):
        verdict = "same loop"; agree += 1
    else: verdict = "different"; disagree += 1
    rows.append(f"| {name} | {o.get('seconds', r.get('seconds', 0)):.1f} s | {rtxt} | {otxt} | {verdict} |")
summary = f"\n{agree} same loop, {both_none} both found none, {disagree} different (of {agree + both_none + disagree}).\n"
open(f"{folder}/comparison.md", "w").write("# Smart Loop vs PyMusicLooper (longest good loop; PyMusicLooper defaults)\n\n" + "\n".join(rows) + "\n" + summary)
print("\n".join(rows) + summary)
