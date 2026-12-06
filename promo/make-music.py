"""Background music for the promo video, fully synthesized (no samples), in the same voice as the intro's music
(scripts/make-sounds.swift): warm detuned pad chords underneath, felt-piano notes on top, a soft reverb, in D major.
It follows the promo timeline in scene.js (the P table); keep the two in sync.

Usage: python3 make-music.py   → out/music.wav (needs numpy)
"""
import math
import os
import wave

import numpy as np

SR = 44_100
DURATION = 29.0

# Start of each scene, as in scene.js
P = dict(hookJump=1.15, hook2=2.0, brand=3.6, brandOut=5.0, zoomOut=5.8, drops=7.2, dropGap=0.4, pushIn=9.4,
         swipe=10.6, reboot=11.6, hotkey=14.6, hero=16.3, feat1=16.9, feat2=18.9, feat3=20.9, morph=23.0,
         outro=25.0, fadeOut=28.2, end=29.0)
P['redrop'] = P['reboot'] + 2.1
P['icon'] = P['morph'] + 0.5

rng = np.random.default_rng(20261206)
N = int(DURATION * SR)
T = np.arange(N) / SR


def midi(m):
    return 440 * 2 ** ((m - 69) / 12)


def smoothstep(x):
    x = np.clip(x, 0, 1)
    return x * x * (3 - 2 * x)


def automation(keys, t):
    """Curve through keyframes with smooth transitions (Automation in make-sounds.swift)"""
    out = np.full_like(t, keys[0][1], dtype=float)
    for (t0, v0), (t1, v1) in zip(keys, keys[1:]):
        m = (t >= t0) & (t <= t1)
        out[m] = v0 + (v1 - v0) * smoothstep((t[m] - t0) / max(1e-6, t1 - t0))
    out[t > keys[-1][0]] = keys[-1][1]
    return out


# MARK: Pad

# Filter cutoff over time: muffled in the problem shot, opens up with the brand, darkens on the restart,
# brightest when the icon appears. Applied per harmonic (additive synthesis), like a 2-pole low-pass.
CUTOFF = [
    (0, 450), (P['hook2'], 700), (P['hook2'] + 0.3, 320), (P['brand'], 600), (P['brand'] + 0.5, 2400),
    (P['brandOut'] + 0.6, 1500), (P['zoomOut'], 900), (P['drops'], 1800), (P['pushIn'], 2000), (P['reboot'], 1500),
    (P['reboot'] + 0.7, 280), (P['redrop'], 400), (P['redrop'] + 0.5, 1800), (P['hero'], 2200), (P['feat3'], 2000),
    (P['morph'], 1900), (P['icon'], 3200), (P['icon'] + 1.2, 2400), (P['end'], 700),
]


def pad(chords):
    left = np.zeros(N)
    right = np.zeros(N)
    for notes, start, end, fade_in, fade_out, gain in chords:
        s, e = int(start * SR), min(N, int(end * SR))
        t = T[s:e]
        env = smoothstep((t - start) / fade_in) * smoothstep((end - t) / fade_out)
        cutoff = automation(CUTOFF, t)
        for note in notes:
            f = midi(note)
            weight = (0.55 if note < 45 else 1.0) * gain / math.sqrt(len(notes))
            # Three slightly detuned voices (left, center, right), each a band-limited sawtooth plus a little sine
            voices = []
            for detune in (-0.0042, 0.0, 0.0045):
                phase = rng.random() + f * (1 + detune) * (t - start)
                v = np.zeros_like(t)
                for k in range(1, 21):
                    fk = f * (1 + detune) * k
                    if fk > 9000:
                        break
                    lp = 1 / np.sqrt(1 + (fk / cutoff) ** 4)
                    v += np.sin(2 * np.pi * k * phase) / k * (0.5 if k > 12 else 1) * lp * 0.55
                voices.append((v, phase))
            (vl, _), (vc, pc), (vr, _) = voices
            center = vc * 0.6 + np.sin(2 * np.pi * pc) * 0.4 / np.sqrt(1 + (f / cutoff) ** 4)
            left[s:e] += env * weight * (vl * 0.8 + center * 0.6)
            right[s:e] += env * weight * (vr * 0.8 + center * 0.6)
    return left, right


# MARK: Piano (renderPiano in make-sounds.swift)

def piano(notes):
    left = np.zeros(N)
    right = np.zeros(N)
    length = int(4.5 * SR)
    for note, time, velocity, pan in notes:
        f = midi(note)
        s = int(time * SR)
        n = min(length, N - s)
        if n <= 0:
            continue
        t = np.arange(n) / SR
        base_decay = 2.2 * (440 / f) ** 0.35
        v = np.zeros(n)
        attack = np.minimum(1, t / 0.006)
        for k in range(1, 7):
            fk = f * k * math.sqrt(1 + 0.0003 * k * k)
            if fk >= 9000:
                break
            g = (1 / k) ** (1.9 - 0.4 * velocity)
            decay = base_decay / (1 + 0.7 * (k - 1))
            v += g * attack * np.exp(-t / decay) * np.sin(2 * np.pi * fk * t)
        hammer = int(0.015 * SR)
        noise = np.convolve(rng.uniform(-1, 1, hammer), np.ones(6) / 6, mode='same')
        v[:hammer] += noise * 0.05 * (1 - t[:hammer] / 0.015)
        v *= velocity * 0.22
        angle = (pan + 1) * math.pi / 4
        left[s:s + n] += v * math.cos(angle)
        right[s:s + n] += v * math.sin(angle)
    return left, right


def air(sweeps):
    """Very faint swept noise for the camera moves"""
    left = np.zeros(N)
    right = np.zeros(N)
    for start, length, f0, f1 in sweeps:
        s, n = int(start * SR), int(length * SR)
        n = min(n, N - s)
        x = np.arange(n) / n
        env = np.sin(np.pi * x) ** 2 * 0.05
        for ch in (left, right):
            noise = rng.uniform(-1, 1, n)
            # Rough band-pass: difference of two moving averages whose width follows the sweep
            spec = np.fft.rfft(noise)
            freqs = np.fft.rfftfreq(n, 1 / SR)
            center = math.sqrt(f0 * f1)
            spec *= np.exp(-((np.log(freqs + 1) - math.log(center)) ** 2) / 0.8)
            ch[s:s + n] += np.fft.irfft(spec, n) * env * 6
    return left, right


def reverb(left, right, seconds=2.6, seed=7):
    """Convolution with decaying, low-passed noise: a soft room like the intro's feedback-delay reverb"""
    r = np.random.default_rng(seed)
    n = int(seconds * SR)
    t = np.arange(n) / SR
    out = []
    for _ in range(2):
        ir = r.uniform(-1, 1, n) * np.exp(-t / 0.55)
        ir = np.convolve(ir, np.ones(8) / 8, mode='same')
        ir[: int(0.02 * SR)] = 0
        out.append(ir / np.sqrt(np.sum(ir ** 2)))
    size = 1 << int(math.ceil(math.log2(N + n)))
    res = []
    for sig, ir in zip((left, right), out):
        res.append(np.fft.irfft(np.fft.rfft(sig, size) * np.fft.rfft(ir, size), size)[:N])
    return res


def highpass(sig, cutoff):
    """Zero-phase 2-pole-shaped high-pass over the whole signal: keeps rumble out of laptop speakers"""
    spec = np.fft.rfft(sig)
    f = np.fft.rfftfreq(len(sig), 1 / SR)
    spec *= 1 / np.sqrt(1 + (cutoff / np.maximum(f, 1e-3)) ** 4)
    return np.fft.irfft(spec, len(sig))


def compose():
    pp = P
    chords = [
        # The problem: a hushed, slightly uneasy Bm(add9)
        ([47, 54, 61, 62], 0, pp['hook2'] + 0.4, 1.2, 0.5, 0.8),
        # Restart: drops to a low F#
        ([42, 49], pp['hook2'], pp['brand'] + 0.3, 0.3, 0.4, 0.7),
        # Brand: bright Dmaj9
        ([50, 57, 64, 66, 69], pp['brand'] - 0.1, pp['zoomOut'] + 0.4, 0.35, 0.7, 1.0),
        # Mission Control, workspaces drop in: open Dmaj9
        ([50, 57, 64, 66], pp['zoomOut'] - 0.2, pp['pushIn'] + 0.5, 0.9, 0.9, 1.0),
        # Push in, switch: Bm7
        ([47, 54, 57, 62], pp['pushIn'] - 0.3, pp['reboot'] + 0.4, 0.9, 0.6, 1.0),
        # Restart: a very low D
        ([38, 45], pp['reboot'], pp['redrop'] + 0.3, 0.4, 0.6, 0.7),
        # Workspaces come back, ⌥ Space: Gmaj9
        ([43, 50, 54, 57, 59], pp['redrop'] - 0.2, pp['hero'] + 0.4, 0.7, 0.6, 1.0),
        # Up close: Dmaj9/F#, then Em9, then Gmaj7, one per feature
        ([42, 50, 57, 61, 64], pp['hero'] - 0.2, pp['feat2'] + 0.4, 0.6, 0.6, 1.0),
        ([40, 47, 54, 59, 62], pp['feat2'] - 0.2, pp['feat3'] + 0.4, 0.6, 0.6, 1.0),
        ([43, 50, 54, 59, 62], pp['feat3'] - 0.2, pp['morph'] + 0.4, 0.6, 0.6, 1.0),
        # Crescendo into the icon: Asus4
        ([45, 50, 52, 57, 62], pp['morph'] - 0.2, pp['icon'] + 0.25, 0.5, 0.35, 1.0),
        # Icon: resolve to Dmaj9, held under the outro and faded out
        ([38, 45, 54, 61, 64], pp['icon'] - 0.1, DURATION, 0.3, 3.2, 1.05),
    ]
    pad_l, pad_r = pad(chords)

    notes = []
    # Finder windows jump away: three falling notes
    for i, n in enumerate([78, 76, 71]):
        notes.append((n, pp['hookJump'] + i * 0.13 + 0.15, 0.5, 0.3 + i * 0.2))
    # Reopened by hand, one by one
    for i, n in enumerate([66, 69, 71]):
        notes.append((n, pp['hook2'] + 0.55 + i * 0.3, 0.45, -0.3 + i * 0.3))
    # Icon pops in: rising arpeggio
    for i, n in enumerate([62, 66, 69, 73, 78]):
        notes.append((n, pp['brand'] + 0.25 + i * 0.07, 0.7 - i * 0.05, -0.4 + i * 0.2))
    # Lands in the menu bar
    notes.append((86, pp['brandOut'] + 0.62, 0.45, 0.6))
    # Workspaces drop in, left to right
    for i, n in enumerate([69, 74, 78]):
        notes.append((n, pp['drops'] + 0.05 + i * pp['dropGap'], 0.75, -0.45 + i * 0.45))
    notes.append((71, pp['swipe'] + 0.05, 0.55, 0.2))
    notes.append((74, pp['redrop'], 0.7, -0.15))
    notes.append((81, pp['redrop'] + 0.12, 0.55, 0.15))
    notes.append((83, pp['hotkey'] + 0.4, 0.35, -0.2))
    notes.append((86, pp['hotkey'] + 0.95, 0.4, 0.2))
    # Window grows
    notes.append((73, pp['hero'] + 0.05, 0.5, 0))
    notes.append((78, pp['hero'] + 0.18, 0.4, 0.2))
    # Split view, Quick Look
    notes.append((76, pp['feat1'] + 0.15, 0.45, 0.3))
    notes.append((81, pp['feat1'] + 1.0, 0.45, 0))
    # Copies fly over, done, undo
    for i in range(3):
        notes.append((79 + i * 2, pp['feat2'] + 0.2 + i * 0.08, 0.35, -0.2 + i * 0.25))
    notes.append((86, pp['feat2'] + 1.38, 0.4, 0.4))
    notes.append((74, pp['feat2'] + 1.6, 0.45, -0.2))
    # Dropdown opens, hover moves down the workspaces
    notes.append((79, pp['feat3'] + 0.1, 0.45, 0.5))
    for i, n in enumerate([83, 81, 79]):
        notes.append((n, pp['feat3'] + 0.75 + i * 0.4, 0.25, 0.4))
    # Icon appears: rising arpeggio resolving to the tonic
    for i, n in enumerate([74, 78, 81, 85, 88]):
        notes.append((n, pp['icon'] + i * 0.09, 0.65 - i * 0.05, -0.4 + i * 0.2))
    # Download line
    notes.append((90, pp['outro'] + 0.1, 0.3, 0.3))
    notes.append((86, pp['outro'] + 0.25, 0.3, -0.3))
    pi_l, pi_r = piano(notes)

    air_l, air_r = air([(pp['hookJump'], 1.0, 2600, 900), (pp['zoomOut'] - 0.1, 1.4, 2600, 700),
                        (pp['hero'] - 0.1, 1.0, 900, 2600), (pp['morph'] + 1.8, 1.2, 700, 3000)])

    master = automation([
        (0, 0), (1.0, 0.8), (pp['hook2'], 0.85), (pp['hook2'] + 0.3, 0.5), (pp['brand'], 0.7), (pp['brand'] + 0.4, 1.0),
        (pp['reboot'], 1), (pp['reboot'] + 0.6, 0.45), (pp['redrop'] - 0.1, 0.45), (pp['redrop'] + 0.3, 1),
        (pp['icon'], 1.05), (pp['fadeOut'] - 0.6, 0.9), (DURATION - 0.1, 0), (DURATION, 0),
    ], T)

    wet_l, wet_r = reverb(pad_l * 0.25 + pi_l * 0.9, pad_r * 0.25 + pi_r * 0.9)
    left = (pad_l * 0.55 + pi_l + air_l + wet_l * 0.32) * master
    right = (pad_r * 0.55 + pi_r + air_r + wet_r * 0.32) * master
    left, right = highpass(left, 35), highpass(right, 35)
    peak = max(np.abs(left).max(), np.abs(right).max())
    return left / peak * 0.7, right / peak * 0.7


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, 'out')
    os.makedirs(out, exist_ok=True)
    left, right = compose()
    data = (np.stack([left, right], axis=1) * 32_000).astype('<i2')
    path = os.path.join(out, 'music.wav')
    with wave.open(path, 'wb') as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(data.tobytes())
    print(f'Wrote {path} ({DURATION:.1f} s)')


if __name__ == '__main__':
    main()
