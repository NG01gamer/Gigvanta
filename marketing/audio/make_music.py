#!/usr/bin/env python3
"""Composes Gigvanta's own advertisement music and sound effects, so no
licence is needed: everything here is synthesised from scratch by this file
and belongs to the project (released under CC0 like the rest of marketing/).

    python3 audio/make_music.py [out_dir]   # default: public/audio

Writes three tracks on the same 120 BPM grid, one per template length, each
with a one-bar intro under the hook, a groove in C major, a lift, and a clean
ending hit on a bar line so the logo lands on it:

  music-30.wav  30 s, Am-F-C-G, lift at bar 7, the hit at 28 s (ad30)
  music-20.wav  20 s, F-G-Am-C, lift at bar 5, the hit at 18 s (hire20)
  music-15.wav  15 s, C-G-Am-F, lift at bar 3, the hit at 12 s (feature15)

and whoosh.wav and tap.wav. 48 kHz, 16-bit stereo. Loudness is set later by
FFmpeg (render.mjs), not here.
"""
import os
import sys
import wave

import numpy as np

SR = 48000
BPM = 120
BEAT = 60 / BPM          # 0.5 s
BAR = 4 * BEAT           # 2 s
rng = np.random.default_rng(7)   # fixed seed: the same file every time


def t_of(n):
    return np.arange(n) / SR


def note(midi):
    return 440.0 * 2 ** ((midi - 69) / 12)


def adsr(n, a=0.005, d=0.1, s=0.6, r=0.1, hold=None):
    """Envelope of n samples: attack, decay to sustain, release at the end."""
    env = np.full(n, s, dtype=np.float64)
    na, nd, nr = int(a * SR), int(d * SR), int(r * SR)
    na = max(1, min(na, n)); env[:na] = np.linspace(0, 1, na)
    end = min(n, na + nd)
    if end > na: env[na:end] = np.linspace(1, s, end - na)
    if nr and nr < n: env[-nr:] *= np.linspace(1, 0, nr)
    return env


def lowpass(x, cutoff):
    """One-pole low-pass, cutoff in Hz (scalar or per-sample array)."""
    c = np.broadcast_to(np.asarray(cutoff, dtype=np.float64), x.shape)
    a = 1 - np.exp(-2 * np.pi * c / SR)
    y = np.empty_like(x); acc = 0.0
    for i in range(len(x)):
        acc += a[i] * (x[i] - acc); y[i] = acc
    return y


def saw(f, n, detune=0.0):
    t = t_of(n)
    out = np.zeros(n)
    for d in (-detune, 0, detune) if detune else (0,):
        ph = (t * f * (1 + d)) % 1.0
        out += 2 * ph - 1
    return out / (3 if detune else 1)


def kick(n=int(0.45 * SR)):
    t = t_of(n)
    f = 45 + 110 * np.exp(-t * 28)
    ph = 2 * np.pi * np.cumsum(f) / SR
    body = np.sin(ph) * np.exp(-t * 7)
    click = rng.standard_normal(n) * np.exp(-t * 400) * 0.25
    return np.tanh((body + click) * 1.6) * 0.95


def clap(n=int(0.3 * SR)):
    t = t_of(n)
    noise = rng.standard_normal(n)
    env = np.zeros(n)
    for k, off in enumerate((0, 0.011, 0.022)):
        s = int(off * SR)
        env[s:] += np.exp(-(t[: n - s]) * (60 if k < 2 else 18))
    x = noise * env
    x = x - lowpass(x, 900)          # high-pass
    return lowpass(x, 7000) * 0.5


def hat(n=int(0.08 * SR), open_=False):
    t = t_of(n)
    x = rng.standard_normal(n)
    x = x - lowpass(x, 6500)
    return x * np.exp(-t * (18 if open_ else 70)) * 0.22


def place(track, sample, at, gain=1.0):
    i = int(at * SR)
    if i >= len(track): return
    j = min(len(track), i + len(sample))
    track[i:j] += sample[: j - i] * gain


# The chords (MIDI notes) and bass roots of each track; the last bar ends on C.
AM_F_C_G = ([(57, 60, 64), (53, 57, 60), (48, 55, 60, 64), (55, 59, 62)], [45, 41, 36, 43], 2)
F_G_AM_C = ([(53, 57, 60), (55, 59, 62), (57, 60, 64), (48, 55, 60, 64)], [41, 43, 45, 36], 3)
C_G_AM_F = ([(48, 55, 60, 64), (55, 59, 62), (57, 60, 64), (53, 57, 60)], [36, 43, 45, 41], 0)


def compose(length, chords_roots_end, lift, fills):
    """A track of `length` seconds: intro bar, groove, the lift from bar `lift`
    (0-based), short fills in the bars listed, the ending hit on the last bar."""
    prog, roots, end_chord = chords_roots_end
    N = int(length * SR) + int(1.5 * SR)       # room for the last tail; trimmed below
    drums = np.zeros(N); bass = np.zeros(N); chords = np.zeros(N); lead = np.zeros(N); fx = np.zeros(N)

    bars = int(length / BAR)                   # the last bar is the ending hit
    for b in range(bars):
        t0 = b * BAR
        last = b == bars - 1
        intro = b == 0
        ci = end_chord if last else b % 4
        # Drums: four on the floor from bar 1, claps on 2 and 4, eighth hats.
        if not intro and not last:
            for k in range(4):
                place(drums, kick(), t0 + k * BEAT)
                if k in (1, 3): place(drums, clap(), t0 + k * BEAT, 0.8)
                place(drums, hat(), t0 + k * BEAT + BEAT / 2, 0.9)
                if b >= lift: place(drums, hat(), t0 + k * BEAT, 0.45)
            if b in fills:                       # a short fill into the next section
                for k in range(4): place(drums, clap(), t0 + 3 * BEAT + k * BEAT / 4, 0.35 + 0.1 * k)
        if intro:                                # the hook: a hit, then a rising swell
            place(drums, kick(), t0)
            sw = int(BAR * SR); tt = t_of(sw)
            noise = rng.standard_normal(sw) * (tt / BAR) ** 2 * 0.25
            fx[int(t0 * SR): int(t0 * SR) + sw] += lowpass(noise, 300 + 6000 * (tt / BAR) ** 2)
        if last:
            place(drums, kick(), t0, 1.1)
            place(drums, clap(), t0, 0.6)
        # Bass: eighth notes on the root, ducked after each kick (the pumping feel).
        if not intro:
            steps = 1 if last else 8
            for k in range(steps):
                n = int((BAR if last else BEAT / 2) * SR)
                f = note(roots[ci] + (12 if (k % 4 == 3 and not last) else 0))
                x = saw(f, n) * adsr(n, a=0.004, d=0.08, s=0.55, r=0.03 if not last else 1.2)
                x = lowpass(x, 600 if not last else 400)
                place(bass, x, t0 + k * BEAT / 2, 0.42)
        # Chords: a soft pad under everything, stabs on the off-beats from bar 3.
        n = int(BAR * SR) if not last else int(2.8 * SR)
        pad = sum(saw(note(m), n, detune=0.004) for m in prog[ci]) / len(prog[ci])
        pad = lowpass(pad, 1400 if b < lift else 2200) * adsr(n, a=0.06 if not last else 0.005, d=0.4, s=0.7, r=0.3 if not last else 2.4)
        place(chords, pad, t0, 0.22 if not intro else 0.16)
        if 2 <= b < bars - 1:
            for k in (0.5, 1.5, 2.5, 3.5):
                sn = int(0.14 * SR)
                st = sum(saw(note(m + 12), sn, detune=0.006) for m in prog[ci]) / len(prog[ci])
                place(chords, lowpass(st, 3200) * adsr(sn, a=0.002, d=0.08, s=0.2, r=0.04), t0 + k * BEAT, 0.16)
        # Lead: a plucked arpeggio in sixteenths from the lift to the end.
        if lift <= b < bars - 1:
            pattern = [0, 1, 2, 1, 2, 0, 1, 2] * 2
            chord = list(prog[ci]) if len(prog[ci]) == 3 else list(prog[ci][1:])
            for k, idx in enumerate(pattern):
                sn = int(BEAT / 4 * SR)
                m = chord[idx % len(chord)] + 24
                tt = t_of(sn)
                x = (np.sin(2 * np.pi * note(m) * tt) + 0.35 * np.sin(4 * np.pi * note(m) * tt)) * np.exp(-tt * 22)
                place(lead, x, t0 + k * BEAT / 4, 0.12 if k % 4 else 0.16)

    # Sidechain: duck bass and pad after each kick (bars 1..13).
    duck = np.ones(N)
    for b in range(1, bars - 1):
        for k in range(4):
            i = int((b * BAR + k * BEAT) * SR); n = int(0.22 * SR)
            duck[i:i + n] = np.minimum(duck[i:i + n], 0.35 + 0.65 * (np.arange(n) / n) ** 1.5)
    bass *= duck; chords *= 0.6 + 0.4 * duck

    # A tiny stereo spread: chords and lead slightly delayed on one side.
    d = int(0.012 * SR)
    L = drums + bass + chords + lead * 1.0 + fx
    R = drums + bass + np.concatenate([np.zeros(d), chords[:-d]]) + np.concatenate([np.zeros(d * 2), lead[:-d * 2]]) * 0.9 + fx
    mix = np.stack([L, R], axis=1)
    mix = mix[: int(length * SR)]
    fade = int(0.25 * SR); mix[-fade:] *= np.linspace(1, 0, fade)[:, None]
    mix = np.tanh(mix * 1.1) / np.tanh(1.1)          # gentle limiter
    mix /= np.max(np.abs(mix)) * 1.02
    return mix


def main(out_dir):
    os.makedirs(out_dir, exist_ok=True)
    # The order matters: the random generator is shared, so music-30 stays the same file.
    write(os.path.join(out_dir, 'music-30.wav'), compose(30.0, AM_F_C_G, lift=6, fills=(5, 12)))

    # Sound effects: a soft whoosh for scene changes, a tap for touches.
    n = int(0.45 * SR); tt = t_of(n)
    w = rng.standard_normal(n) * np.sin(np.pi * tt / tt[-1]) ** 2
    w = lowpass(w, 400 + 5000 * np.sin(np.pi * tt / tt[-1]))
    w /= np.max(np.abs(w)); write(os.path.join(out_dir, 'whoosh.wav'), np.stack([w * 0.5, w * 0.5], 1))
    n = int(0.09 * SR); tt = t_of(n)
    tp = np.sin(2 * np.pi * (1400 - 4000 * tt) * tt) * np.exp(-tt * 70)
    tp /= np.max(np.abs(tp)); write(os.path.join(out_dir, 'tap.wav'), np.stack([tp * 0.5, tp * 0.5], 1))
    write(os.path.join(out_dir, 'music-20.wav'), compose(20.0, F_G_AM_C, lift=4, fills=(3, 8)))
    write(os.path.join(out_dir, 'music-15.wav'), compose(15.0, C_G_AM_F, lift=2, fills=(5,)))
    print('music and effects in', out_dir)


def write(path, x):
    pcm = (np.clip(x, -1, 1) * 32767).astype('<i2')
    with wave.open(path, 'wb') as f:
        f.setnchannels(2); f.setsampwidth(2); f.setframerate(SR); f.writeframes(pcm.tobytes())


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'public', 'audio'))
