#!/usr/bin/env python3
"""Synthesizes Sweep's sound effects from scratch (sine partials, filtered noise and envelopes; no samples).

The shapes follow measurements of Sweep's own effect targets:
  ScanFinished  2.26 s, 95 % of the energy under 150 Hz: an 90 -> 80 Hz swell peaking at 0.32 s, -20 dB by 1.0 s,
                a faint 210/250/420 Hz body and a 1.49 kHz glint in the tail; peak -9 dBFS.
  CleanFinished 1.75 s: a quiet 330-660 Hz bloom, a 70 Hz swell peaking at 0.64 s that stops by 0.74 s, then a
                130/520 Hz ring; peak -8 dBFS.
  CleanFailed   1.66 s: a 120 -> 100 Hz swell with its octave, peak at 0.2 s, -20 dB by 0.56 s; peak -9 dBFS.
  Click down    0.136 s: a 1-8 kHz tick (centroid 2.7 kHz) over a 60-110 Hz thump, gone in 20 ms; peak -13 dBFS.
  Click up      0.136 s: a brighter tick (3.2 kHz resonance) over a 50-90 Hz thump; peak -23 dBFS.
  Malware alert 2.0 s: two glassy strikes of 1.2-1.95 kHz partials (0 s and 0.3 s) with a 420 Hz root.

Writes 16-bit stereo 48 kHz WAV files to Resources/Sounds. Run from the repo root:
    python3 scripts/make_sounds.py
"""
import os
import wave

import numpy as np

RATE = 48000
OUT = os.path.join(os.path.dirname(__file__), "..", "Resources", "Sounds")
rng = np.random.default_rng(7)


def t_axis(duration):
    return np.arange(int(RATE * duration)) / RATE


def swell(t, peak, tau, rise_shape=2.0):
    """Rises smoothly to 1 at `peak`, then decays exponentially with time constant `tau`."""
    up = np.clip(t / peak, 0, 1) ** rise_shape * (3 - 2 * np.clip(t / peak, 0, 1))
    down = np.exp(-np.clip(t - peak, 0, None) / tau)
    return np.where(t < peak, up, down)


def glide_sine(t, f0, f1, glide):
    """A sine whose pitch moves from f0 to f1 over `glide` seconds (phase-continuous)."""
    f = f1 + (f0 - f1) * np.exp(-t / max(glide, 1e-4))
    return np.sin(2 * np.pi * np.cumsum(f) / RATE)


def band_noise(n, lo, hi):
    """White noise band-limited to lo..hi Hz (FFT mask)."""
    spec = np.fft.rfft(rng.standard_normal(n))
    f = np.fft.rfftfreq(n, 1 / RATE)
    spec[(f < lo) | (f > hi)] = 0
    x = np.fft.irfft(spec, n)
    return x / (np.abs(x).max() or 1)


def finish(x, peak_dbfs, fade=0.03):
    n = len(x)
    k = int(fade * RATE)
    x = x.copy()
    x[-k:] *= np.linspace(1, 0, k)
    x[:64] *= np.linspace(0, 1, 64)
    x = x / (np.abs(x).max() or 1) * 10 ** (peak_dbfs / 20)
    return x


def write(name, mono, width=0.0):
    """Stereo with a slight decorrelation of `width` so it does not sit as a hard mono point."""
    os.makedirs(OUT, exist_ok=True)
    if width:
        d = int(0.0007 * RATE)
        right = np.concatenate([np.zeros(d), mono[:-d]])
        left, right = mono, (1 - width) * mono + width * right
    else:
        left = right = mono
    data = (np.stack([left, right], axis=1) * 32767).clip(-32768, 32767).astype("<i2")
    with wave.open(os.path.join(OUT, name), "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data.tobytes())


def scan_done():
    t = t_axis(2.264)
    body = glide_sine(t, 90, 80, 0.2) + 0.27 * glide_sine(t, 180, 160, 0.2)
    x = body * swell(t, 0.32, 0.30)
    # A faint warm body that outlasts the swell, and a small glint at the end.
    x += (0.05 * np.sin(2 * np.pi * 210 * t) + 0.035 * np.sin(2 * np.pi * 250 * t) + 0.03 * np.sin(2 * np.pi * 420 * t)) * swell(t, 0.75, 0.35)
    x += 0.004 * np.sin(2 * np.pi * 1490 * t) * swell(t, 1.4, 0.4)
    return finish(x, -9.3, fade=0.2)


def clean_done():
    t = t_axis(1.747)
    bloom = sum(a * np.sin(2 * np.pi * f * t) for f, a in [(330, 1.0), (390, 0.95), (520, 0.9), (660, 0.45)])
    x = 0.08 * bloom * swell(t, 0.2, 0.25)
    sub = glide_sine(t, 75, 68, 0.3) * swell(t, 0.64, 0.035, rise_shape=2.5)
    x += sub + 0.32 * bloom * swell(t, 0.62, 0.04, rise_shape=2.5)
    x += 0.07 * (1.3 * np.sin(2 * np.pi * 130 * t) + 0.5 * np.sin(2 * np.pi * 520 * t)) * swell(t, 0.72, 0.18)
    return finish(x, -8.3, fade=0.15)


def clean_failed():
    t = t_axis(1.658)
    body = glide_sine(t, 120, 100, 0.25) + 0.55 * glide_sine(t, 230, 195, 0.25)
    env = np.where(t < 0.45, swell(t, 0.2, 10.0), swell(t, 0.2, 10.0)[int(0.45 * RATE)] * np.exp(-(t - 0.45) / 0.05))
    x = body * env
    x += 0.025 * (np.sin(2 * np.pi * 110 * t) + 0.6 * np.sin(2 * np.pi * 190 * t)) * swell(t, 0.5, 0.35)
    return finish(x, -9.2, fade=0.15)


def click(tick_lo, tick_hi, tick_decay, thump_hz, thump_decay, tick_gain, peak_dbfs):
    t = t_axis(0.136)
    tick = band_noise(len(t), tick_lo, tick_hi) * np.exp(-t / tick_decay)
    thump = glide_sine(t, thump_hz * 1.5, thump_hz, 0.01) * np.exp(-t / thump_decay)
    return finish(tick_gain * tick + thump * (1 - tick_gain), peak_dbfs, fade=0.01)


def press_down():
    return click(900, 4000, 0.004, 85, 0.01, 0.9, -13.0)


def press_up():
    # Brighter, with a resonance near 3.2 kHz.
    t = t_axis(0.136)
    ring = np.sin(2 * np.pi * 3175 * t) * np.exp(-t / 0.006)
    base = click(1500, 5500, 0.004, 70, 0.01, 0.88, -6.0)
    return finish(base + 0.35 * ring * 10 ** (-6 / 20), -22.7, fade=0.01)


def malware_alert():
    t = t_axis(2.0)
    partials = [(1250, 0.9), (1420, 1.0), (1580, 0.85), (1650, 0.8), (1940, 0.7)]
    def strike(at, gain):
        tt = np.clip(t - at, 0, None)
        on = (t >= at).astype(float)
        tone = sum(a * np.sin(2 * np.pi * f * tt) for f, a in partials)
        return gain * on * tone * (0.75 * np.exp(-tt / 0.06) + 0.25 * np.exp(-tt / 0.45))
    x = strike(0.0, 1.0) + strike(0.30, 0.9)
    x += 0.6 * np.sin(2 * np.pi * 420 * t) * np.exp(-t / 0.08)
    return finish(x, -12.0, fade=0.2)


if __name__ == "__main__":
    write("scan-done.wav", scan_done(), 0.3)
    write("clean-done.wav", clean_done(), 0.3)
    write("clean-failed.wav", clean_failed(), 0.3)
    write("press-down.wav", press_down())
    write("press-up.wav", press_up())
    write("malware-alert.wav", malware_alert(), 0.2)
    print("wrote", sorted(os.listdir(OUT)))
