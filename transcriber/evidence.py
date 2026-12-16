"""Local evidence shared by the automatic draft and the agent's full-song review."""
import numpy as np

RATE = 44100
HOP = 441
BANDS = [0, 85, 145, 230, 400, 900, 2500, 6000, 10000, 16000]
LABELS = [35, 38, 47, 42, 49]


def spectrum(y):
    """10 ms steps, centred windows. Keep stereo energy even when channels cancel."""
    y = np.pad(np.atleast_2d(y), ((0, 0), (1024, 1024)))
    bins = np.searchsorted(np.fft.rfftfreq(2048, 1 / RATE), BANDS)
    win = np.hanning(2048).astype(np.float32)
    frames = np.lib.stride_tricks.sliding_window_view(y, 2048, axis=-1)[:, ::HOP]
    out = []
    for i in range(0, frames.shape[1], 512):
        power = abs(np.fft.rfft(frames[:, i:i+512] * win)) ** 2
        out.append(np.add.reduceat(power, bins, axis=-1).astype(np.float32))
    return np.concatenate(out, axis=1)


def fuse(mix, stem, labels):
    """Allow small timing differences. A strong single view can survive disagreement."""
    from scipy.ndimage import maximum_filter1d
    if set(labels) != set(LABELS):
        raise ValueError("Unexpected model channels")
    if stem is None:
        return mix.copy()
    if abs(len(mix) - len(stem)) > 2:
        raise ValueError("Stem and recording have different lengths")
    a, b = mix[:len(stem)], stem[:len(mix)]
    def supported(x, y):
        return .65 * x + .35 * np.minimum(x, maximum_filter1d(y, 5, axis=0))
    return np.maximum(supported(a, b), supported(b, a))


def db(x):
    return 10 * np.log10(np.maximum(x, 1e-10))


def review(mix, drums, beats, activations, candidates):
    """Report independent acoustic peaks, including events both classifiers missed."""
    from scipy.signal import find_peaks
    a, b = spectrum(mix), spectrum(drums)
    n = min(a.shape[1], b.shape[1])
    a, b = a[:, :n], b[:, :n]
    events = set(round(h["t"] * 100) for h in candidates)
    for src in (a, b):
        power = src.mean(0)
        for group in (slice(0, 2), slice(2, 6), slice(6, 9)):
            amp = np.sqrt(power[:, group].sum(1))
            attack = np.maximum(0, amp - np.roll(amp, 3))
            attack[:3] = amp[:3]
            level = np.percentile(attack, 99)
            peaks, _ = find_peaks(attack, distance=6, prominence=max(1e-6, level * .12))
            events.update(peaks.tolist())
    rows = []
    for f in sorted(events):
        if f >= n:
            continue
        window = slice(max(0, f-3), min(n, f+4))
        pos = np.interp(f / 100, beats, np.arange(len(beats)))
        row = {"t": f / 100, "pos": round(float(pos), 4)}
        for key, src in (("mix", a), ("stem", b)):
            e = src[:, window].mean(0).max(0)
            before = src[:, max(0, f-9):max(1, f-4)].mean((0, 1))
            row[key] = np.rint(db(e)).astype(int).tolist()
            row[key+"Rise"] = np.rint(db(e)-db(before)).astype(int).tolist()
        row["pan"] = np.rint(db(b[0, window].sum(0))-db(b[-1, window].sum(0))).astype(int).tolist()
        for key, values in activations.items():
            if len(values) > window.start:
                row[key] = np.round(values[window].max(0).astype(float), 3).tolist()
        rows.append(row)
    return dict(bandsHz=BANDS, midi=LABELS, beats=beats, candidates=candidates, events=rows)


def isolated_treble(power, notes):
    """Short, bright attacks with little body can be missed by both views.
    Require several examples and a fast decay. Never copy hits to other slots.
    """
    from scipy.signal import find_peaks
    if len(power) < 20:
        return []
    top = db(power[:, 7:9].sum(1))
    body = db(power[:, 2:6].sum(1))
    floor = max(-65, np.percentile(top, 98) - 19)
    peaks, _ = find_peaks(top, height=floor, prominence=9, distance=7)
    frames = [int(f) for f in peaks if 6 <= f < len(top)-10
              and top[f] - top[f-6:f-3].mean() >= 9
              and top[f] - top[f+7:f+11].mean() >= 7
              and body[f-2:f+3].max() < top[f] + 1]
    if len(frames) < 3:
        return []
    occupied = {round(h["t"]*100) + k for h in notes
                if h["piece"] in ("ride", "crash", "hihatClosed", "hihatOpen") for k in range(-5, 6)}
    return [dict(t=f/100, piece="hihatClosed", confidence=.32,
                 velocity=int(np.clip(55 + (top[f]-floor)*2, 48, 95)))
            for f in frames if f not in occupied]
