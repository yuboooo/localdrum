#!/usr/bin/env python3
"""Grid-search the NMF thresholds on rendered test songs (dev tool).
    python tune.py <song.wav> <truth.json> [<song.wav> <truth.json> …]"""
import itertools, json, sys
from pathlib import Path
import numpy as np
sys.path.insert(0, str(Path(__file__).parent))
import localdrum_transcribe as T
import evaluate as E

pairs = [(Path(sys.argv[i]), json.load(open(sys.argv[i + 1]))["notes"]) for i in range(1, len(sys.argv), 2)]
sep = T.Separator("mps")
stems = [sep.drums(T.load(p)) for p, _ in pairs]

def f1(notes, truth, cls):
    t = sorted(n["t"] for n in truth if E.CLASS[n["piece"]] == cls)
    e = sorted(n["t"] for n in notes if E.CLASS.get(n["piece"]) == cls)
    used, tp = set(), 0
    for x in t:
        j = min((j for j in range(len(e)) if j not in used and abs(e[j] - x) <= E.TOL), key=lambda j: abs(e[j] - x), default=None)
        if j is not None: used.add(j); tp += 1
    p = tp / len(e) if e else 0; r = tp / len(t) if t else 0
    return 2 * p * r / (p + r) if p + r else 0

def score(th):
    tot = 0
    for st, (_, truth) in zip(stems, pairs):
        notes = T.nmf_hits(st, thresholds=th)
        tot += sum(f1(notes, truth, c) * w for c, w in [("kick", 1), ("snare", 1), ("hihat", 1), ("toms", 0.7), ("cymbal", 0.3)])
    return tot / len(stems)

best = dict(T.THRESHOLDS); best_s = score(best)
print("start", round(best_s, 3))
for rnd in range(2):
    for key, vals in [("ratio", [0.3, 0.5, 0.7, 1.0, 1.5]), ("kick", [0.2, 0.3, 0.4, 0.5, 0.6]), ("snare", [0.2, 0.3, 0.4, 0.5, 0.6]),
                      ("hihat", [0.1, 0.15, 0.2, 0.3, 0.4]), ("tom_hi", [0.2, 0.35, 0.5, 0.7]), ("tom_mid", [0.2, 0.35, 0.5, 0.7]),
                      ("tom_lo", [0.2, 0.35, 0.5, 0.7]), ("cymbal", [0.3, 0.5, 0.7, 0.9]), ("open", [0.3, 0.45, 0.6, 0.75])]:
        for v in vals:
            th = {**best, key: v}; s = score(th)
            if s > best_s + 1e-4: best, best_s = th, s
    print("round", rnd, round(best_s, 3), best)
