"""Adaptive Rescue PLL gain (host simulation): kp 1/4 or 1/2 chosen per
2048-sample block from the loop's own mean |phase error|.
  wide (kp 1/2) -> narrow at once when a block's mean |e| > T_HI
  narrow -> wide after HOLD blocks in a row with mean |e| < T_LO
Compared with fixed kp 1/4 (today) and fixed kp 1/2, static and Rayleigh
fading, 1-3 receivers. Synthetic numbers; not goggle acceptance or range."""
import multiprocessing as mp
import sys

import numpy as np
from numba import njit
from scipy import signal as sg

import grain_budget as g

BLOCK_SH = 11
T_LO, T_HI, HOLD = 208, 140, 16


@njit(cache=True)
def pll_adaptive(phis, out, mode, t_lo, t_hi, hold, wide_frac, sched):
    """mode 0 fixed 1/4, 1 fixed 1/2, 2 adaptive (records sched), 3 replay sched.
    The integrator stays in one unit (fo = F >> 7 + kp e; F += e, or 4e when
    wide: ki 1/128 or 1/32), so a switch does not step the frequency."""
    n = len(phis)
    th = 0; F = 0; fop = 0
    wide = mode == 1
    acc = 0; good = 0; nwide = 0
    blk = 1 << BLOCK_SH
    for k in range(n):
        e = (((phis[k] >> 4) - th + 2048) & 0xFFF) - 2048
        if wide:
            fo = (F >> 7) + (e >> 1)
            F += e << 2
        else:
            fo = (F >> 7) + (e >> 2)
            F += e
        if F < -65536: F = -65536
        if F > 65535: F = 65535
        th = (th + fo) & 0xFFF
        d = (fo + fop) >> 2
        if d < -512: d = -512
        if d > 511: d = 511
        step = d if (d >= g.M.DISC_WL and d <= g.M.DISC_WH) else (d * 179) >> 8
        c = (105 * step + 32896) // 1280
        if k + 2 < n:
            out[k + 2] = 0 if c < 0 else (63 if c > 63 else c)
        fop = fo
        nwide += 1 if wide else 0
        acc += abs(e)
        if (k & (blk - 1)) == blk - 1:
            if mode == 3:
                wide = sched[k >> BLOCK_SH] == 1
            elif mode == 2:
                if wide:
                    if acc > (t_hi << BLOCK_SH):
                        wide = False; good = 0
                else:
                    if acc < (t_lo << BLOCK_SH):
                        good += 1
                        if good >= hold:
                            wide = True
                    else:
                        good = 0
                sched[k >> BLOCK_SH] = 1 if wide else 0
            acc = 0
    wide_frac[0] = nwide / n


def one(job):
    seed, cn, nrx, fd = job
    rng = np.random.default_rng(seed)
    S, F80 = g.S, g.F80
    ire, region = S.raster("NTSC", seed + 7, 2)
    src = sg.lfilter(sg.firwin(81, 6e6, fs=F80), 1, np.repeat(ire, 2))
    z80 = sg.sosfilt(S.CHAN, np.exp(2j * np.pi * np.cumsum(S.PORCH_HZ + 0.7 * src / 140 * S.DEV_PP) / F80))
    z80 /= np.sqrt(np.mean(abs(z80) ** 2))
    ys = [g.branch_y(z80, cn, rng, fd) for _ in range(nrx)]
    noisy = g.phis_of([g.M.to_raw3(y[0]) for y in ys])
    clean = g.phis_of([g.M.to_raw3(y[1]) for y in ys])
    truth = sg.sosfilt(S.GOGGLE, ire)
    t, r = truth[3000:-3000], region[3000:-3000] == 1
    res = {}
    for mode, name in ((0, "kp 1/4"), (1, "kp 1/2"), (2, "adaptive")):
        a = np.zeros(len(noisy), np.int64); b = np.zeros(len(noisy), np.int64)
        wf = np.zeros(1)
        sched = np.zeros(len(noisy) // 2048 + 2, np.int64)
        pll_adaptive(noisy, a, mode, T_LO, T_HI, HOLD, wf, sched)
        wf_noisy = wf[0]
        # noiseless reference with the same kp schedule (calibration only)
        pll_adaptive(clean, b, 3 if mode == 2 else mode, T_LO, T_HI, HOLD, wf, sched)
        ya, yb = S.video_out(a.astype(np.uint8)), S.video_out(b.astype(np.uint8))
        cal = S.calibrate(yb, truth, region)
        ya = S.apply_cal(ya, cal)[3000:-3000]
        sinad = 10 * np.log10(np.var(t[r]) / np.mean((ya[r] - t[r]) ** 2))
        clicks = np.mean(abs(ya[r] - t[r]) > 40)
        pic = min(S.goggle(S.apply_cal(S.video_out(a.astype(np.uint8)), cal), truth, "NTSC", "ideal"),
                  S.goggle(S.apply_cal(S.video_out(a.astype(np.uint8)), cal), truth, "NTSC", "peak"))
        res[name] = (sinad, clicks, wf_noisy, pic)
        res[name + " lag"] = cal[0]
    return job, res


if __name__ == "__main__":
    CNS = (2, 4, 6, 8, 10, 12, 15, 18, 27)
    jobs = [(s * 1000 + cn * 10 + n + fd, cn, n, fd) for fd in (0, 300) for n in (1, 3) for cn in CNS for s in (81, 82)]
    with mp.Pool(2) as p:
        out = p.map(one, jobs)
    for fd in (0, 300):
        for n in (1, 3):
            print(f"\n{n} rx, fading {fd} Hz   SINAD dB / clicks % / lock   (adaptive: share wide)")
            print(" C/N        kp 1/4             kp 1/2             adaptive")
            for cn in CNS:
                rs = [r for j, r in out if j[1] == cn and j[2] == n and j[3] == fd]
                row = f"{cn:4d}"
                for k in ("kp 1/4", "kp 1/2", "adaptive"):
                    v = np.mean([r[k] for r in rs], axis=0)
                    row += f"   {v[0]:5.1f} {100*v[1]:5.2f} {v[3]:4.2f}"
                    if k == "adaptive":
                        row += f"  ({100*v[2]:3.0f}% wide)"
                print(row)
