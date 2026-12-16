"""Joint decoding on a 10 ms clock. All statistics belong to this recording."""
import numpy as np
from scipy.signal import find_peaks
from evidence import LABELS, db, fuse, spectrum


def decode(mix, stem, labels, audio):
    scores = fuse(mix, stem, labels)[:, [list(labels).index(k) for k in LABELS]]
    return events(scores, spectrum(audio), stem is not None)


def events(scores, stereo, separated):
    n = min(len(scores), stereo.shape[1])
    if n < 3:
        return []
    scores, stereo = scores[:n], stereo[:, :n]
    power = stereo.mean(0)
    level = db(power)
    ref = np.percentile(level, 98, axis=0)
    # Align the different model channels before measuring a chord. Avoid chaining
    # adjacent hits by bounding the entire group relative to its first member.
    peaks = []
    for k, threshold in enumerate((.24, .25, .32, .23, .32)):
        indices = find_peaks(np.r_[0, scores[:, k], 0], height=threshold, distance=6)[0]-1
        peaks.extend((int(i), k) for i in indices)
    top = stereo[:, :, 7:9].sum(2)
    bright = db(top.mean(0))
    if separated:
        # Collect short, isolated ticks to estimate the hat's stereo position.
        ticks = find_peaks(bright, distance=7, prominence=5,
                           height=max(-65, np.percentile(bright, 97)-17))[0]
        pan = db(top[0])-db(top[-1])
        clean = [i for i in ticks if i+7 < n and bright[i]-bright[i+7] > 7
                 and bright[i] > db(power[i, 2:6].sum())+2
                 and scores[max(0,i-4):i+4, 4].max() < .25]
        if len(clean) >= 4:
            center = np.median(pan[clean])
            spread = max(2., 3*np.median(abs(pan[clean]-center)))
            isolated = set(clean)
            peaks.extend((int(i), 5) for i in ticks if abs(pan[i]-center) <= spread
                         and i+7 < n and bright[i]-bright[i+7] > 5
                         and (i in isolated or abs(center) > 2 and abs(pan[i]) > 2))
            # In chords a centred snare can mask the short tick. Subtract
            # shared treble and test for an independent attack on the hat side.
            if abs(center) > 3:
                side = db(np.maximum(0, np.sign(center)*(top[0]-top[-1])))
                floor = np.median(side[clean])-7
                for i, k in list(peaks):
                    if k not in (0, 1, 2):
                        continue
                    attack = side[max(0,i-3):i+5].max()
                    prior = side[max(0,i-8):max(1,i-3)].mean()
                    if attack >= floor and attack > prior+6 and i+9 < n and side[i+6:i+10].mean() < attack-6:
                        peaks.append((i, 5))
    groups = []
    for i, k in sorted(peaks):
        if not groups or i-groups[-1][0][0] > 5:
            groups.append([])
        groups[-1].append((i,k))
    out = []
    cym = np.array([g[0][0] for g in groups if any(k == 4 for _,k in g)])
    for group in groups:
        evidence = {k: float(scores[i,k]) if k < 5 else .36 for i,k in group}
        f = max(group, key=lambda pair: evidence[pair[1]])[0]
        high = level[max(0,f-3):f+5].max(0)
        if high.max() < -65:
            continue
        rise = high-db(power[max(0,f-10):max(1,f-4)].mean(0))
        def add(piece, k, band):
            velocity = np.clip(108+2.3*(high[band]-ref[band]), 36, 122)
            out.append(dict(t=f/100, piece=piece, velocity=int(velocity),
                            confidence=round(evidence[k], 3)))
        if 0 in evidence:
            add('kick', 0, 0)
        if 1 in evidence:
            add('snare', 1, 4)
        hands = int(1 in evidence)
        # A low tail under a kick or snare is not independent evidence of
        # another hand. Do not force a stick hat onto the pedal to fit it.
        competing = (0 in evidence or 1 in evidence) and (3 in evidence or 5 in evidence)
        if 2 in evidence and (not competing or evidence[2] >= .7):
            # A simultaneous kick alone can explain a low resonance. Require
            # independent midrange attack or strong tom support in that case.
            decay = db(power[f+4:f+11, :3].mean(0)) if f+4 < n else high[:3]
            body = high[:4]-ref[:4]
            if (body.max() > -18 and rise[:4].max() > 5 and
                    (0 not in evidence or evidence[2] > .43 or rise[2] > 9)):
                # Estimate the shell from the decay, after the stick transient.
                band = int(np.argmax(decay))
                add(['tom3','tom2','tom1'][band], 2, band)
                hands += 1
        if 4 in evidence and evidence[4] >= evidence.get(3, 0):
            near = np.searchsorted(cym, f+100)-np.searchsorted(cym, f-100)
            add('ride' if near >= 4 and (hands or high[7] < ref[7]+3) else 'crash', 4, 7)
        elif 3 in evidence or 5 in evidence:
            tail = bright[f+6:f+13]
            ringing = len(tail) and np.median(tail) > bright[max(0,f-2):f+5].max()-6
            piece = 'hihatOpen' if ringing and 3 in evidence else 'hihatClosed'
            if hands == 2:
                continue
            add(piece, 3 if 3 in evidence else 5, 8)
    return out
