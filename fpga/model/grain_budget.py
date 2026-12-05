"""Grain and detail budget of the Triversity demodulator (host simulation).

Synthetic NTSC raster (C5VRX research/sim.py, deviation 0.7), independent
noise per C5, own LO phase/offset, 250 us AGC, 3-bit I/Q per C5, the
bit-exact integer combiner (mrc3_model._run) for the combined angle, then
one of several demodulators on that angle:

  pll 1/4    the current Rescue PLL (kp 1/4, ki 1/128) = mrc3_core.v
  pll 3/8, 1/2, 3/4   the same loop with a wider proportional gain
  disc       disc50, the wide two-sample discriminator (old default)

For each we measure, after sim.video_out (goggle chain):
  sinad   luma SINAD against the true picture (detail and grain together)
  grain   dB of noise: video from noisy IQ minus video from noiseless IQ
  detail  dB of distortion: video from noiseless IQ against the truth
  hf      response at 2.5-4 MHz relative to 0.3-1 MHz (noiseless), dB
  clicks  fraction of samples where |noisy - clean| > 40 IRE

    C5VRX_RESEARCH=.../C5VRX/research python grain_budget.py
Synthetic numbers; not goggle acceptance or range.
"""
import multiprocessing as mp
import sys
from pathlib import Path

import numpy as np
from numba import njit
from scipy import signal as sg

sys.path.insert(0, str(Path(__file__).resolve().parent))
import eval_model as E  # noqa: E402
import mrc3_model as M  # noqa: E402
from eval3 import branch_y  # noqa: E402

F80, FS = 80e6, 40e6
S = E.sim


@njit(cache=True)
def pll(phis, out, sp, si, num, den):
    """Rescue PLL with kp = num / den / 2^(sp-2) style integer gains:
    fo = (F >> si) + (e * num) >> sp. sp=2,num=1: kp 1/4 (current)."""
    n = len(phis)
    th = 0; F = 0; fop = 0
    lim = 1 << 16
    for k in range(n):
        e = (((phis[k] >> 4) - th + 2048) & 0xFFF) - 2048
        fo = (F >> si) + ((e * num) >> sp)
        F += e
        if F < -lim: F = -lim
        if F > lim - 1: F = lim - 1
        th = (th + fo) & 0xFFF
        d = (fo + fop) >> 2
        if d < -512: d = -512
        if d > 511: d = 511
        step = d if (d >= M.DISC_WL and d <= M.DISC_WH) else (d * 179) >> 8
        c = (105 * step + 32896) // 1280
        if k + 2 < n:
            out[k + 2] = 0 if c < 0 else (63 if c > 63 else c)
        fop = fo


DEMODS = {
    "pll 1/4": (2, 7, 1),    # sp, si, num : kp = num / 2^sp, ki = 2^-si
    "pll 3/8": (3, 6, 3),
    "pll 1/2": (1, 5, 1),
    "pll 3/4": (2, 4, 3),
    "disc": None,
}


def phis_of(raws):
    raw = np.zeros((3, len(raws[0])), np.int64)
    for b, r in enumerate(raws):
        raw[b] = np.asarray(r, np.int64)
    en = np.array([1, int(len(raws) > 1), int(len(raws) > 2)], np.int64)
    out = np.zeros(raw.shape[1], np.int64)
    phis = np.zeros(raw.shape[1], np.int64)
    M._run(raw, en, np.ones((3, raw.shape[1]), np.int64), M.G, M.ISQ, M.COS, M.SIN, M.ATAN, out, phis)
    return phis


def demod(phis, name):
    out = np.zeros(len(phis), np.int64)
    if DEMODS[name] is None:
        M.disc50(phis, out)
    else:
        sp, si, num = DEMODS[name]
        pll(phis, out, sp, si, num, 0)
    return out.astype(np.uint8)


def luma121(v):
    """PR #52's clean-video luma filter: 1:2:1, taps 100 ns (4 samples) apart."""
    h = np.zeros(9); h[0], h[4], h[8] = .25, .5, .25
    return np.convolve(v, h, mode="same")


def one(job):
    seed, cn, nrx = job
    rng = np.random.default_rng(seed)
    ire, region = S.raster("NTSC", seed + 7, 1)
    src = sg.lfilter(sg.firwin(81, 6e6, fs=F80), 1, np.repeat(ire, 2))
    z80 = sg.sosfilt(S.CHAN, np.exp(2j * np.pi * np.cumsum(S.PORCH_HZ + 0.7 * src / 140 * S.DEV_PP) / F80))
    z80 /= np.sqrt(np.mean(abs(z80) ** 2))
    ys = [branch_y(z80, cn, rng, 0) for _ in range(nrx)]
    noisy = phis_of([M.to_raw3(y[0]) for y in ys])
    clean = phis_of([M.to_raw3(y[1]) for y in ys])
    truth = sg.sosfilt(S.GOGGLE, ire)
    t, r = truth[3000:-3000], region[3000:-3000] == 1
    res = {}
    for name in DEMODS:
        for post in ("", "+121"):
            a, b = demod(noisy, name), demod(clean, name)
            ya, yb = S.video_out(a), S.video_out(b)
            if post:
                ya, yb = luma121(ya), luma121(yb)
            cal = S.calibrate(yb, truth, region)
            ya, yb = S.apply_cal(ya, cal), S.apply_cal(yb, cal)
            na, nb = ya[3000:-3000], yb[3000:-3000]
            var = np.var(t[r])
            sinad = 10 * np.log10(var / np.mean((na[r] - t[r]) ** 2))
            grain = 10 * np.log10(var / max(np.mean((na[r] - nb[r]) ** 2), 1e-12))
            detail = 10 * np.log10(var / max(np.mean((nb[r] - t[r]) ** 2), 1e-12))
            f, pxy = sg.csd(t, nb, fs=FS, nperseg=1024)
            _, pxx = sg.welch(t, fs=FS, nperseg=1024)
            h = abs(pxy / pxx)
            hf = 20 * np.log10(h[(f > 2.5e6) & (f < 4e6)].mean() / h[(f > .3e6) & (f < 1e6)].mean())
            clicks = np.mean(abs(na - nb) > 40)
            res[name + post] = (sinad, grain, detail, hf, clicks)
    return job, res


if __name__ == "__main__":
    CNS = (4, 8, 12, 18, 27)
    jobs = [(s * 1000 + cn * 10 + n, cn, n) for n in (1, 2, 3) for cn in CNS for s in (71, 72)]
    with mp.Pool(2) as p:
        out = p.map(one, jobs)
    names = list(out[0][1].keys())
    for n in (1, 2, 3):
        print(f"\n=== {n} C5{'s fused' if n > 1 else ''} (3-bit IQ) ===   cells: SINAD / grain / detail dB, HF dB, clicks %")
        print("C/N  " + "".join(f"{k:>30}" for k in names[:5]))
        for cn in CNS:
            rs = [r for j, r in out if j[1] == cn and j[2] == n]
            row = f"{cn:3d}  "
            for k in names[:5]:
                v = np.mean([r[k] for r in rs], axis=0)
                row += f"{v[0]:5.1f}/{v[1]:5.1f}/{v[2]:5.1f} {v[3]:5.1f} {100*v[4]:4.1f}".rjust(30)
            print(row)
        print("  with PR #52's 1:2:1 luma filter:")
        for cn in CNS:
            rs = [r for j, r in out if j[1] == cn and j[2] == n]
            row = f"{cn:3d}  "
            for k in names[5:]:
                v = np.mean([r[k] for r in rs], axis=0)
                row += f"{v[0]:5.1f}/{v[1]:5.1f}/{v[2]:5.1f} {v[3]:5.1f} {100*v[4]:4.1f}".rjust(30)
            print(row)
