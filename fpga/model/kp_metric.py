"""Mean |PLL phase error| per video line against C/N and receiver count, for the
adaptive-kp thresholds (host simulation). Runs the loop at kp 1/4 and kp 1/2."""
import multiprocessing as mp
import numpy as np
from numba import njit
import grain_budget as g

LINE = 2542


@njit(cache=True)
def err_per_line(phis, sp, si, num):
    n = len(phis)
    th = 0; F = 0
    acc = np.zeros(n // LINE)
    for k in range(n):
        e = (((phis[k] >> 4) - th + 2048) & 0xFFF) - 2048
        fo = (F >> si) + ((e * num) >> sp)
        F += e
        if F < -65536: F = -65536
        if F > 65535: F = 65535
        th = (th + fo) & 0xFFF
        if k // LINE < len(acc):
            acc[k // LINE] += abs(e)
    return acc / LINE


def one(job):
    seed, cn, nrx = job
    rng = np.random.default_rng(seed)
    S, F80 = g.S, g.F80
    from scipy import signal as sg
    ire, region = S.raster("NTSC", seed + 7, 1)
    src = sg.lfilter(sg.firwin(81, 6e6, fs=F80), 1, np.repeat(ire, 2))
    z80 = sg.sosfilt(S.CHAN, np.exp(2j * np.pi * np.cumsum(S.PORCH_HZ + 0.7 * src / 140 * S.DEV_PP) / F80))
    z80 /= np.sqrt(np.mean(abs(z80) ** 2))
    ys = [g.branch_y(z80, cn, rng, 0) for _ in range(nrx)]
    ph = g.phis_of([g.M.to_raw3(y[0]) for y in ys])
    return job, [np.median(err_per_line(ph, *p)[2:]) for p in ((2, 7, 1), (1, 5, 1))]


if __name__ == "__main__":
    jobs = [(71 * 1000 + cn * 10 + n, cn, n) for n in (1, 2, 3) for cn in (4, 6, 8, 10, 12, 15, 18, 27)]
    with mp.Pool(2) as p:
        out = p.map(one, jobs)
    print("rx  C/N   mean|e| per line at kp 1/4, kp 1/2  (units 2^-12 turn)")
    for j, v in out:
        print(f"{j[2]:2d} {j[1]:4d}   {v[0]:6.1f} {v[1]:6.1f}")
