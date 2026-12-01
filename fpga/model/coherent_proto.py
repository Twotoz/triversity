"""Prototype: a three-branch combiner without a fixed reference (floats).

Current (mrc3_model): B and C co-phased to A, weights from the envelope
statistic M4/M2^2. Proposed: every branch k (A too) co-phased to the sum of
the other branches (leave-one-out), weight from its coherence with that sum:
  per 16-sample block   X_k = sum x_k * conj(r_k),  E_k = sum |x_k|^2,
                        r_k = sum over j != k of w_j * rot_j(x_j)
  phase_k <- angle(X_k) (with the block slope as frequency), w_k = |X_k| / E_k
A branch of noise does not correlate with the others: its weight falls to ~0
whatever its envelope looks like. No branch leads.

Compares both on the edge scenario of run_edge_failover_tb.py (A, C noise,
B at the edge) and on three equal branches at low C/N, by the video error of
a plain discriminator against the FM source.

    python fpga/model/coherent_proto.py
"""
import sys
from pathlib import Path

import numpy as np
from scipy.signal import lfilter

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import mrc3_model  # noqa: E402

FS = 40_000_000
BLOCK = 16


def cells(raw6):
    """6-bit {I2 I1 I0 Q2 Q1 Q0} -> complex cell centres (as mrc3_model._cell)."""
    def c(v3):
        v = v3 & 7
        v = np.where(v >= 4, v - 8, v)
        return 4 * v + 2
    return c(raw6 >> 3) + 1j * c(raw6)


def scenario(kind, db, n=200_000, seed=11):
    rng = np.random.default_rng(seed)
    k = np.arange(n)
    fm = 3e6 + 1.4e6 * np.sin(k * .031) + .45e6 * np.sin(k * .59)
    phase = 2 * np.pi * np.cumsum(fm) / FS
    raws = []
    for idx, (delay, cfo) in enumerate([(0, 0), (0, 2500), (0, -3500)]):
        carrier = np.exp(1j * (np.roll(phase, -delay) + .8 * idx + 2 * np.pi * cfo * k / FS))
        noise = lfilter([.15, .35, .35, .15], [1], rng.normal(size=n) + 1j * rng.normal(size=n))
        noise /= np.sqrt(np.mean(np.abs(noise) ** 2))
        if kind == 'edge':          # A, C noise; B at db
            a = 10 ** (-db / 20)
            z = (carrier + a * noise) / np.sqrt(1 + a * a) if idx == 1 else noise
        else:                       # all three at db, independent noise
            a = 10 ** (-db / 20)
            z = (carrier + a * noise) / np.sqrt(1 + a * a)
        raws.append(mrc3_model.to_raw3(6 * z).astype(np.int64))
    return fm, np.array(raws)


def coherent(raws, mu=1 / 8):
    """The best branch anchors the phase; every other branch is tracked to the
    sum of the rest (leave-one-out) with the current tracker's smoothing
    (phase error / 4, frequency / 8); weights from coherence with that sum;
    the anchor moves to another branch only when its weight is 1.5x."""
    x = np.array([cells(r) for r in raws])
    nb, n = x.shape
    w = np.ones(nb)
    ph = np.zeros(nb)
    rate = np.zeros(nb)
    prev = np.full(nb, np.nan)
    ref = 0
    out = np.zeros(n, complex)
    t = np.arange(BLOCK)
    for s in range(0, n - BLOCK + 1, BLOCK):
        blk = x[:, s:s + BLOCK]
        y = blk * np.exp(1j * (ph[:, None] + rate[:, None] * t[None, :]))
        z = (w[:, None] * y).sum(0)
        out[s:s + BLOCK] = z
        for b in range(nb):
            r = z - w[b] * y[b]
            X = np.sum(np.conj(y[b]) * r)               # residual phase of b against the others
            E = np.sum(np.abs(blk[b]) ** 2)
            w[b] += mu * (abs(X) / max(E * max(np.sum(np.abs(r) ** 2), 1e-9) ** .5, 1e-9) - w[b])
            if b == ref:
                continue
            err = np.angle(X)
            rate[b] += (err / BLOCK) / 8
            ph[b] += rate[b] * BLOCK + err / 4
        if w.argmax() != ref and w.max() > 1.5 * w[ref]:
            ref = int(w.argmax())
        ph -= ph[ref]; rate -= rate[ref]                   # the anchor turns nothing
    return out


def current(raws):
    phis = np.zeros(raws.shape[1], np.int64)
    mrc3_model.run(raws, return_phi=True) if False else None
    out = np.zeros(raws.shape[1], np.int64)
    mrc3_model._run(raws, np.array([True, True, True]), np.ones((3, raws.shape[1]), np.bool_),
                    mrc3_model.G, mrc3_model.ISQ, mrc3_model.COS, mrc3_model.SIN, mrc3_model.ATAN, out, phis)
    return np.exp(1j * phis / 32768 * np.pi)


def video_error(z, fm):
    d = np.angle(z[1:] * np.conj(z[:-1])) * FS / (2 * np.pi)      # instantaneous frequency
    y = lfilter(np.ones(16) / 16, [1], d)
    ref = lfilter(np.ones(16) / 16, [1], fm[1:])
    span = slice(40_000, len(y) - 1000)
    return min(np.sqrt(np.mean((y[span] - np.roll(ref, s)[span]) ** 2)) for s in range(-40, 41)) / 1e6


def main():
    print('scenario            current   coherent   (video RMSE, MHz of FM; lower is better)')
    for kind, db in [('edge', 3), ('edge', 0), ('edge', -3), ('equal', 3), ('equal', 0), ('equal', -3)]:
        fm, raws = scenario(kind, db)
        a, b = video_error(current(raws), fm), video_error(coherent(raws), fm)
        print(f'{kind:5s} {db:+d} dB          {a:7.3f}   {b:8.3f}')


if __name__ == '__main__':
    main()
