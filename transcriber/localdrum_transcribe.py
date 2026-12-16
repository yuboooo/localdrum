#!/usr/bin/env python3
"""localdrum chart maker: song audio → drum hits.

    python localdrum_transcribe.py <audio> <out.json> [--offset S] [--keep A B] [--device mps|cpu] [--no-separate]
    python localdrum_transcribe.py --serve [--device mps|cpu]

1. Drum separation with Demucs (htdemucs, MIT): preserve the original mix for independent inference. The model is loaded once (in --serve mode it stays loaded between pieces of a song).
2. Hits per drum: with ADTOF installed (the default; non-commercial licence,
   installed separately) on both mix and stem, split further on the stem (hi-hat open/closed, crash/ride, tom pitch).
   Without it: semi-adaptive NMF on the stem (--method nmf). The app cleans the result up further (grid, limb limits, toms sorted by pitch over the whole song) — Sources/LocaldrumKit/AudioChart.swift.

The app sends pieces of a song as it plays (≈30 s each). `--offset` is the song time of the piece's first sample;
`--keep A B` keeps only hits between song times A and B (pieces overlap a little so no hit is lost at the seams).

--serve: one JSON job per line on stdin, {"audio", "out", "offset", "keep": [a, b], "stems": dir?, "stems_only": bool?}
(with "stems", the separated tracks are also written there as drums.wav and music.wav); prints "PROGRESS <0..1>
<stage>" while working and "DONE <out>" or "ERROR <message>" when finished. Output: JSON, schema
localdrum.transcription/1 (docs/take-format.md). The caller deletes the audio; nothing here keeps it.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

SR = 44100


def say(line: str) -> None:
    print(line, flush=True)


def progress(x: float, stage: str) -> None:
    say(f"PROGRESS {x:.3f} {stage}")


# ---------------------------------------------------------------- separation

class Separator:
    def __init__(self, device: str):
        import torch
        from demucs.pretrained import get_model
        self.torch = torch
        self.device = device if (device != "mps" or torch.backends.mps.is_available()) else "cpu"
        self.model = get_model("htdemucs")
        self.model.to(self.device)
        self.model.eval()

    def drums(self, y: np.ndarray) -> np.ndarray:
        """Stereo or mono float audio at 44.1 kHz → mono drum stem."""
        return self.split(y)[0].mean(0)

    def split(self, y: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        """Stereo or mono float audio at 44.1 kHz → (drums, everything else), both stereo (2, n)."""
        from demucs.apply import apply_model
        t = self.torch
        if y.ndim == 1:
            y = np.stack([y, y])
        elif y.shape[0] == 1:                      # mono file: the model wants two channels
            y = np.concatenate([y, y])
        wav = t.from_numpy(np.ascontiguousarray(y, dtype=np.float32))
        ref = wav.mean(0)
        mean, std = ref.mean(), ref.std() + 1e-8
        with t.no_grad():
            try:
                src = apply_model(self.model, ((wav - mean) / std)[None], device=self.device, split=True, shifts=0, overlap=0.25,
                                  progress=False)[0]
            except Exception:
                if self.device == "cpu":
                    raise
                self.device = "cpu"
                self.model.to("cpu")
                src = apply_model(self.model, ((wav - mean) / std)[None], device="cpu", split=True, shifts=0, overlap=0.25,
                                  progress=False)[0]
        src = (src * std + mean).cpu().numpy()
        d = src[self.model.sources.index("drums")]
        rest = y - d
        return d, rest


# ---------------------------------------------------------------- hits

def band(S, freqs, lo, hi):
    return S[(freqs >= lo) & (freqs < hi)].sum(axis=0)


def flux(e):
    le = np.log1p(1000 * e / (e.max() + 1e-12))
    return np.maximum(np.diff(le, prepend=le[:1]), 0)


def pick(x, hop_s, min_gap_s, k):
    """Peaks above an adaptive threshold (median + k·MAD over ~1 s)."""
    import scipy.ndimage as ndi
    w = max(3, int(1.0 / hop_s) | 1)
    med = ndi.median_filter(x, size=w, mode="nearest")
    mad = ndi.median_filter(np.abs(x - med), size=w, mode="nearest") + 1e-6
    thr = med + k * mad + 0.05 * (np.percentile(x, 99.5) + 1e-9)
    gap = max(1, int(min_gap_s / hop_s))
    out, i = [], 1
    while i < len(x) - 1:
        if x[i] > thr[i] and x[i] >= x[i - 1] and x[i] >= x[i + 1]:
            out.append(i)
            i += gap
        else:
            i += 1
    return np.array(out, dtype=int)


def hits(drums: np.ndarray, sr: int = SR) -> list[dict]:
    import librosa
    hop = 256
    hop_s = hop / sr
    S = np.abs(librosa.stft(drums, n_fft=2048, hop_length=hop)) ** 2
    freqs = librosa.fft_frequencies(sr=sr, n_fft=2048)
    e_k, e_l, e_n, e_h = band(S, freqs, 30, 110), band(S, freqs, 110, 400), band(S, freqs, 1500, 6000), band(S, freqs, 7000, 16000)
    f_k, f_l, f_n, f_h = flux(e_k), flux(e_l), flux(e_n), flux(e_h)

    def scale(x):
        return x / (np.percentile(x, 99.5) + 1e-9)

    nk, nl, nn, nh = scale(f_k), scale(f_l), scale(f_n), scale(f_h)
    out: list[dict] = []

    def vel(v):
            return int(np.clip(35 + 92 * min(1.0, float(v)), 1, 127))

    def around(x, i, r=2):
        return float(x[max(0, i - r):i + r + 1].max())

    def decay(e, i, after_s):
        j = min(len(e) - 1, i + int(after_s / hop_s))
        return float(e[j] / (e[i:min(len(e), i + 4)].max() + 1e-12))

    kick_frames = []
    for i in pick(nk, hop_s, 0.08, 2.5):
        if nk[i] > 0.15 and e_k[i:i + 3].max() > 0.5 * e_l[i:i + 3].max():
            out.append({"t": float(i * hop_s), "piece": "kick", "velocity": vel(nk[i]), "confidence": round(float(min(1.0, nk[i])), 3)})
            kick_frames.append(i)

    snare_frames = []
    for i in pick(nn, hop_s, 0.08, 2.5):
        body = around(nl, i)
        if nn[i] > 0.18 and body > 0.12 and e_n[i:i + 3].max() > 0.3 * e_h[i:i + 3].max():
            out.append({"t": float(i * hop_s), "piece": "snare", "velocity": vel(nn[i]), "confidence": round(float(min(1.0, nn[i])), 3)})
            snare_frames.append(i)

    toms = []
    for i in pick(nl, hop_s, 0.09, 3.0):
        if nl[i] < 0.3 or any(abs(i - s) <= 3 for s in snare_frames) or any(abs(i - k) <= 2 for k in kick_frames):
            continue
        if around(nn, i) > 0.45 * nl[i]:
            continue
        toms.append(i)
    if toms:
        sel = (freqs >= 60) & (freqs < 500)
        cents = [float((freqs[sel] * S[sel, i:i + 6].sum(1)).sum() / (S[sel, i:i + 6].sum() + 1e-12)) for i in toms]
        order = np.argsort(cents)
        groups = np.array_split(order, min(3, len(order)))
        names = ["tom3", "tom2", "tom1"][-len(groups):]
        for name, g in zip(names, groups):
            for j in g:
                i = toms[j]
                out.append({"t": float(i * hop_s), "piece": name, "velocity": vel(nl[i]), "confidence": 0.5})

    for i in pick(nh, hop_s, 0.06, 2.0):
        if nh[i] < 0.12:
            continue
        if any(abs(i - s) <= 2 for s in snare_frames) and nh[i] < 1.2 * around(nn, i):
            continue                                        # the snare's own sizzle
        d150, d500 = decay(e_h, i, 0.15), decay(e_h, i, 0.5)
        piece = "crash" if (d500 > 0.3 and nh[i] > 0.5) else ("hihatOpen" if d150 > 0.4 else "hihatClosed")
        out.append({"t": float(i * hop_s), "piece": piece, "velocity": vel(nh[i]), "confidence": round(float(min(1.0, nh[i])), 3)})
    out.sort(key=lambda n: n["t"])
    return out



# ---------------------------------------------------------------- hits by semi-adaptive NMF

# drum classes and their prototype spectra (on a log-frequency axis); the templates adapt to the song while
# staying close to these (semi-adaptive NMF, after Dittmar & Gärtner 2014 / Wu & Lerch 2015)
PROTOS = ["kick", "snare", "hihat", "tom_hi", "tom_mid", "tom_lo", "cymbal"]
N_FREE = 4                      # free components that soak up what isn't drums (stem leakage)


def prototypes(f: np.ndarray) -> np.ndarray:
    lf = np.log2(np.maximum(f, 20))

    def g(center, width_oct, w=1.0):
        return w * np.exp(-0.5 * ((lf - np.log2(center)) / width_oct) ** 2)

    def shelf(lo, hi, w=1.0, soft=0.25):
        a = 1 / (1 + np.exp(-(lf - np.log2(lo)) / soft))
        b = 1 / (1 + np.exp((lf - np.log2(hi)) / soft))
        return w * a * b

    W = np.stack([
        g(60, 0.45) + g(3500, 0.6, 0.08),                       # kick: low thump + beater click
        g(200, 0.35, 0.7) + shelf(1200, 9000, 0.6),             # snare: body + wires
        shelf(6500, 18000, 1.0, 0.2),                           # hi-hat
        g(230, 0.25) + g(460, 0.25, 0.3) + shelf(2000, 6000, 0.05),
        g(150, 0.25) + g(300, 0.25, 0.3) + shelf(2000, 6000, 0.05),
        g(95, 0.25) + g(190, 0.25, 0.3) + shelf(2000, 6000, 0.05),
        shelf(2800, 18000, 1.0, 0.45),                          # crash / ride: broad and bright
    ], axis=1) + 1e-3
    return W / W.sum(axis=0, keepdims=True)


# onset thresholds per template (fraction of its loud hits), tuned on rendered test songs (transcriber/tune.py);
# "ratio": a rival template this much stronger suppresses a simultaneous onset; "open": hi-hat level after 150 ms
# (relative to its peak) that means open
THRESHOLDS = {"kick": 0.5, "snare": 0.3, "hihat": 0.2, "tom_hi": 0.35, "tom_mid": 0.35, "tom_lo": 0.7, "cymbal": 0.5,
              "ratio": 0.3, "open": 0.45}
SUPPRESS = {"kick": ["snare", "tom_lo", "tom_mid"], "snare": ["kick", "tom_hi", "tom_mid"],
            "tom_hi": ["snare", "kick", "tom_mid"], "tom_mid": ["snare", "kick", "tom_hi", "tom_lo"],
            "tom_lo": ["kick", "snare", "tom_mid"], "cymbal": ["hihat"], "hihat": ["cymbal"]}


def nmf_hits(drums: np.ndarray, sr: int = SR, thresholds: dict | None = None) -> list[dict]:
    import librosa
    hop = 256
    hop_s = hop / sr
    M = librosa.feature.melspectrogram(y=drums, sr=sr, n_fft=2048, hop_length=hop, n_mels=128, fmin=30, fmax=16000,
                                       power=1.0)
    f = librosa.mel_frequencies(n_mels=128, fmin=30, fmax=16000)
    V = M + 1e-9
    W0 = prototypes(f)
    rng = np.random.default_rng(0)
    Wf = rng.random((len(f), N_FREE)) + 0.1
    W = np.concatenate([W0, Wf / Wf.sum(0)], axis=1)
    K = W.shape[1]
    H = rng.random((K, V.shape[1])) * V.mean() + 1e-6
    iters = 60
    for it in range(iters):
        WH = W @ H + 1e-12
        H *= (W.T @ (V / WH)) / (W.sum(0)[:, None] + 1e-12)          # KL multiplicative updates
        WH = W @ H + 1e-12
        Wn = W * ((V / WH) @ H.T) / (H.sum(1)[None, :] + 1e-12)
        Wn /= Wn.sum(0, keepdims=True) + 1e-12
        a = max(0.5, 1 - it / iters)                                   # drum templates stay near their prototypes
        W[:, :len(PROTOS)] = a * W0 + (1 - a) * Wn[:, :len(PROTOS)]
        W[:, len(PROTOS):] = Wn[:, len(PROTOS):]
        W /= W.sum(0, keepdims=True)

    out: list[dict] = []

    def vel(v):
        return int(np.clip(35 + 92 * min(1.0, float(v)), 1, 127))

    def onset_env(h):
        d = np.maximum(np.diff(h, prepend=h[:1]), 0)
        return d / (np.percentile(d, 99.7) + 1e-12)

    envs = {name: onset_env(H[i]) for i, name in enumerate(PROTOS)}
    lv = {name: H[i] / (np.percentile(H[i], 99.7) + 1e-12) for i, name in enumerate(PROTOS)}
    th = {**THRESHOLDS, **(thresholds or {})}
    cands: dict[str, list[tuple[int, float]]] = {}
    for name in PROTOS:
        e = envs[name]
        gap = 0.15 if name == "cymbal" else (0.06 if name == "hihat" else 0.08)
        cands[name] = [(i, float(e[i])) for i in pick(e, hop_s, gap, 2.0) if e[i] > 0.05]

    def strength(name, i, r=2):
        return max([v for j, v in cands.get(name, []) if abs(j - i) <= r], default=0.0)

    for name in PROTOS:
        for i, v in cands[name]:
            if v < th[name]:
                continue
            # simultaneous onsets: a weak response in one template next to a much stronger one in a neighbouring
            # template is that drum bleeding over (snare body in the kick, kick or snare body in the toms, …)
            if any(strength(r, i) * th["ratio"] > v for r in SUPPRESS.get(name, [])):
                continue
            if name == "hihat":
                j = min(len(lv[name]) - 1, i + int(0.15 / hop_s))
                piece = "hihatOpen" if lv[name][j] > th["open"] * lv[name][i:i + 4].max() else "hihatClosed"
            elif name.startswith("tom"):
                piece = {"tom_hi": "tom1", "tom_mid": "tom2", "tom_lo": "tom3"}[name]
            elif name == "cymbal":
                piece = "crash"
            else:
                piece = name
            out.append({"t": float(i * hop_s), "piece": piece, "velocity": vel(v), "confidence": round(min(1.0, v), 3)})
    out.sort(key=lambda n: n["t"])
    return out


# ---------------------------------------------------------------- hits by ADTOF (best open model on real music)

def adtof_available() -> bool:
    try:
        import adtof_pytorch  # noqa: F401
        return True
    except Exception:
        return False


class ADTOF:
    """ADTOF (Zehren et al. 2023; PyTorch port by X. Riley) on mix and stem: kick, snare, toms, hi-hat, cymbals.
    Use the drum stem for sustain, attack and resonance measurements.
    Licence: ADTOF's model is CC BY-NC-SA 4.0 (non-commercial). It is installed separately from its own repository;
    localdrum doesn't ship it."""

    def __init__(self):
        import torch
        from adtof_pytorch import create_frame_rnn_model, calculate_n_bins, load_pytorch_weights, get_default_weights_path
        self.torch = torch
        m = create_frame_rnn_model(calculate_n_bins()).eval()
        import contextlib, io
        with contextlib.redirect_stdout(io.StringIO()):
            self.model = load_pytorch_weights(m, get_default_weights_path())

    def predict(self, path):
        import contextlib, io
        from adtof_pytorch import load_audio_for_model
        with contextlib.redirect_stdout(io.StringIO()):
            x = load_audio_for_model(str(path))
        with self.torch.no_grad():
            return self.model(x).cpu().numpy()[0]

    def hits(self, mix_path: Path, drums: np.ndarray, stem_path=None, evidence=None) -> list[dict]:
        from adtof_pytorch import LABELS_5
        from evidence import LABELS
        from decoder import decode
        mix = self.predict(mix_path)
        stem = self.predict(stem_path) if stem_path else None
        col = {p: i for i, p in enumerate(LABELS_5)}
        if evidence is not None:
            for key, values in (("mixModel", mix), ("stemModel", stem)):
                if values is not None:
                    evidence[key] = values[:, [col[p] for p in LABELS]]
        return decode(mix, stem, LABELS_5, drums)

# ---------------------------------------------------------------- jobs

def load(path: Path) -> np.ndarray:
    import librosa
    import soundfile as sf
    y, sr = sf.read(str(path), always_2d=True)
    y = y.T.astype(np.float32)                     # (channels, samples)
    if sr != SR:
        y = librosa.resample(y, orig_sr=sr, target_sr=SR)
    return y


def run(job: dict, sep: Separator | None, adtof: "ADTOF | None" = None) -> None:
    progress(0.05, "Reading")
    y = load(Path(job["audio"]))
    stem_path = job.get("stem")
    if stem_path:
        d2 = load(Path(stem_path))
        if abs(d2.shape[1] - y.shape[1]) > 441:
            raise ValueError("Check stem alignment before analysis")
        drums = d2.mean(0)
    elif sep is not None:
        progress(0.15, "Separating the drums")
        d2, rest = sep.split(y)
        drums = d2.mean(0)
        if job.get("stems"):                       # keep the two tracks: the song's drums, and the song without them
            import soundfile as sf
            out = Path(job["stems"])
            out.mkdir(parents=True, exist_ok=True)
            sf.write(str(out / "drums.wav"), d2.T, SR, subtype="FLOAT")
            sf.write(str(out / "music.wav"), rest.T, SR, subtype="FLOAT")
        if job.get("stems_only"):
            Path(job["out"]).write_text(json.dumps({"schema": "localdrum.transcription/1", "notes": [], "stems_only": True}))
            progress(1.0, "Done")
            return
    else:
        drums = y.mean(0)
    progress(0.8, "Finding the hits")
    off = float(job.get("offset", 0))
    keep = job.get("keep") or [off, off + drums.shape[-1] / SR]
    method = job.get("method") or ("adtof" if adtof else "nmf")
    if method == "adtof" and adtof:
        import tempfile
        import soundfile as sf
        with tempfile.TemporaryDirectory() as tmp:
            if sep is not None and not stem_path:
                stem_path = (Path(job["stems"]) if job.get("stems") else Path(tmp)) / "drums.wav"
                if not job.get("stems"):
                    sf.write(str(stem_path), d2.T, SR, subtype="FLOAT")
            found = adtof.hits(Path(job["audio"]), d2 if stem_path else y, stem_path, job.get("scores"))
    elif method == "flux":
        found = hits(drums)
    else:
        found = nmf_hits(drums)
    notes = [{**n, "t": round(n["t"] + off, 4)} for n in found]
    notes = [n for n in notes if keep[0] <= n["t"] < keep[1]]
    Path(job["out"]).write_text(json.dumps({
        "schema": "localdrum.transcription/1", "from": round(keep[0], 3), "to": round(keep[1], 3),
        "notes": notes, "method": ("htdemucs + " if sep else "") + {"adtof": "joint stereo + ADTOF" if stem_path else "ADTOF mix", "flux": "band flux"}.get(method if (method != "adtof" or adtof) else "nmf", "semi-adaptive NMF")}, indent=1))
    progress(1.0, "Done")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("audio", nargs="?", type=Path)
    ap.add_argument("out", nargs="?", type=Path)
    ap.add_argument("--offset", type=float, default=0.0)
    ap.add_argument("--keep", type=float, nargs=2)
    ap.add_argument("--device", default="mps")
    ap.add_argument("--no-separate", action="store_true")
    ap.add_argument("--serve", action="store_true")
    ap.add_argument("--method", default="auto", choices=["auto", "adtof", "nmf", "flux"])
    ap.add_argument("--review", type=Path, help="JSON containing beat times and optional stem WAV path")
    a = ap.parse_args()

    want_adtof = a.method in ("auto", "adtof") and adtof_available()
    if a.serve:
        sep = Separator(a.device)
        adtof = ADTOF() if want_adtof else None
        say(f"READY {'adtof' if adtof else 'nmf'}")
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                job = json.loads(line)
                run(job, sep, adtof)
                say(f"DONE {job['out']}")
            except Exception as e:                        # keep serving
                say(f"ERROR {type(e).__name__}: {e}".replace("\n", " "))
        return

    if not a.audio or not a.out:
        ap.error("audio and out are required (or --serve)")
    request = json.loads(a.review.read_text()) if a.review else {}
    if a.review and a.no_separate and not request.get("stem"):
        ap.error("review requires a stem or separation")
    sep = None if a.no_separate or request.get("stem") else Separator(a.device)
    adtof = ADTOF() if want_adtof else None
    method = None if a.method == "auto" else a.method
    if a.review:
        import tempfile
        from evidence import review
        scores = {}
        with tempfile.TemporaryDirectory() as tmp:
            run(dict(audio=a.audio, out=a.out, stem=request.get("stem"), stems=tmp, scores=scores, method=method), sep, adtof)
            result = json.loads(a.out.read_text())
            stem = request.get("stem") or Path(tmp) / "drums.wav"
            report = review(load(a.audio), load(Path(stem)), request["beats"], scores, result["notes"])
            report.update(method=result["method"], bars=request["bars"])
            a.out.write_text(json.dumps(report))
        return
    run({"audio": str(a.audio), "out": str(a.out), "offset": a.offset, "keep": a.keep, "method": method}, sep, adtof)


if __name__ == "__main__":
    main()
