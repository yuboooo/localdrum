#!/usr/bin/env python3
"""Score a transcription against the truth (per drum class, ±50 ms, one-to-one matching like mir_eval).

    python evaluate.py <truth.json> <transcription.json>
"""
import json
import sys
from collections import defaultdict

CLASS = {"kick": "kick", "snare": "snare", "snareRim": "snare", "hihatClosed": "hihat", "hihatOpen": "hihat",
         "hihatPedal": "hihat", "tom1": "toms", "tom2": "toms", "tom3": "toms", "tom4": "toms",
         "crash": "cymbal", "crash2": "cymbal", "ride": "cymbal", "rideBell": "cymbal", "splash": "cymbal"}
TOL = 0.05


def main() -> None:
    truth = json.load(open(sys.argv[1]))["notes"]
    est = json.load(open(sys.argv[2]))["notes"]
    by_t, by_e = defaultdict(list), defaultdict(list)
    for n in truth:
        by_t[CLASS[n["piece"]]].append(n["t"])
    for n in est:
        by_e[CLASS.get(n["piece"], "other")].append(n["t"])
    total = [0, 0, 0]
    print(f"{'class':8} {'true':>5} {'found':>6} {'hit':>5}  precision  recall  F")
    for c in ["kick", "snare", "hihat", "toms", "cymbal"]:
        t, e = sorted(by_t[c]), sorted(by_e[c])
        used, tp = set(), 0
        for x in t:
            best = min((j for j in range(len(e)) if j not in used and abs(e[j] - x) <= TOL), key=lambda j: abs(e[j] - x), default=None)
            if best is not None:
                used.add(best)
                tp += 1
        p = tp / len(e) if e else 0.0
        r = tp / len(t) if t else 0.0
        f = 2 * p * r / (p + r) if p + r else 0.0
        total[0] += len(t); total[1] += len(e); total[2] += tp
        print(f"{c:8} {len(t):5} {len(e):6} {tp:5}  {p:9.2f}  {r:6.2f}  {f:.2f}")
    p, r = total[2] / max(1, total[1]), total[2] / max(1, total[0])
    print(f"{'all':8} {total[0]:5} {total[1]:6} {total[2]:5}  {p:9.2f}  {r:6.2f}  {2 * p * r / max(1e-9, p + r):.2f}")


if __name__ == "__main__":
    main()
