"""Fusion without A (issue #36): B and C keep fusing when A is lost.

With A as the fixed reference, a lost A (noise, or IQ folded into the
quantizer rails by an LNA close in, the board 2026-12-06) left only the
single best of B and C: the failover never combined them. Here B becomes
the reference, C is aligned and phase-tracked against B, and the combiner
runs B+C.

Scenarios (B and C each at --db, independent noise; A lost):
  later    all three strong until EDGE (aligned to A), then A lost
  start    A lost from the first sample: C must align to B from scratch
  return   as later, and A comes back strong at RETURN: A leads again
  close    close in (board 2026-12-06): A and B overdriven by their LNAs fold
           their IQ (A into the corners, B so far that it rarely reaches
           them), C (no LNA) clean at --db-c: C must carry, not B

    python fpga/sim/run_ref_free_tb.py [--db=3] [--scenario=later|start|return]
"""
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
from scipy.signal import lfilter

import rtl

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "model"))
import mrc3_model  # noqa: E402

FS = 40_000_000
N = 520_000                 # tb_fade_failover holds 524288 samples
EDGE = 100_000
RETURN = 380_000


def inputs(db, scenario, a_fault="clipped", db_c=None):
    rng = np.random.default_rng(1936)
    k = np.arange(N)
    fm = 3e6 + 1.4e6 * np.sin(k * .031) + .45e6 * np.sin(k * .59)
    phase = 2 * np.pi * np.cumsum(fm) / FS
    db_c = db if db_c is None else db_c
    lost = slice(0 if scenario in ("start", "close") else EDGE, RETURN if scenario == "return" else N)
    waves = []
    for index, (delay, cfo) in enumerate([(31, 0), (14, 2500), (10, -3500)]):
        carrier = np.exp(1j * (np.roll(phase, -delay) + .8 * index + 2 * np.pi * cfo * k / FS))
        noise = lfilter([.15, .35, .35, .15], [1],
                        rng.normal(size=len(k)) + 1j * rng.normal(size=len(k)))
        noise /= np.sqrt(np.mean(np.abs(noise) ** 2))
        z = carrier + .12 * noise
        if scenario == "close" and index < 2:
            # folded: the AGC level of 6 overdriven to 9.5 (A) and 12 (B)
            z[lost] = (9.5 / 6 if index == 0 else 2) * (carrier[lost] + .1 * noise[lost])
        elif index == 0:
            z[lost] = (65 / 6) * noise[lost] if a_fault == "clipped" else noise[lost]
        else:
            weak_noise = 10 ** (-(db if index == 1 else db_c) / 20)
            z[lost] = (carrier[lost] + weak_noise * noise[lost]) / np.sqrt(1 + weak_noise ** 2)
        waves.append(mrc3_model.to_raw3(6 * z).astype(np.int64))
    valid = np.full(len(k), 7)
    return fm, valid << 18 | waves[2] << 12 | waves[1] << 6 | waves[0], lost


def rtl_run(work, n):
    exe = work / "tb"
    subprocess.run(["iverilog", "-g2012", *rtl.inc(), "-s", "tb_fade_failover", "-o", str(exe),
                    str(HERE / "tb_fade_failover.v"), *rtl.src("align_bc.v", "mrc3_core.v",
                                                             "cordic_angle.v", "cordic_iter.v", "mul_dsp.v")], check=True)
    result = subprocess.run(["vvp", "-n", str(exe), f"+n={n}"], cwd=work, check=True,
                            text=True, capture_output=True)
    samples = [line for line in result.stdout.splitlines() if len(line) == 3]
    assert len(samples) == n
    return np.array([int(line, 16) if "x" not in line.lower() else 0 for line in samples])


def video_error(words, fm, span):
    expected = lfilter(np.ones(8) / 8, [1], 25.5 + fm / 1e6 * 4.2)
    expected = np.roll(expected, 2048 - 31 + 20)
    y = lfilter(np.ones(8) / 8, [1], words & 63)
    # wide: an unaligned B or C sits up to about 60 samples from A's timing
    return min(np.sqrt(np.mean((y[span] - np.roll(expected, delay)[span]) ** 2)) for delay in range(-80, 81))


def run(db, scenario, a_fault, db_c=None):
    fm, iq, lost = inputs(db, scenario, a_fault, db_c)
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "fade.hex").write_text("".join(f"{v:06x}\n" for v in iq))
        out = rtl_run(work, len(iq))
    source = out >> 6 & 3
    # settle: alignment from scratch needs a few snapshots
    settle = 200_000 if scenario in ("start", "close") else 150_000
    span = slice(lost.start + settle, (lost.stop or N) - 5_000)
    fused = np.mean(source[span] == 3)
    single = np.mean((source[span] == 1) | (source[span] == 2))
    err = video_error(out, fm, span)
    line = (f"{scenario:6s} A {a_fault}, B +{db:g} dB, C +{db if db_c is None else db_c:g} dB: fused {fused:.1%}, single {single:.1%}; "
            f"video RMSE {err:.2f} DAC codes")
    ok = True
    if scenario == "close":
        on_c = np.mean(source[span] == 2)
        line += f"; C alone {on_c:.1%}"
        ok = on_c > .95
    if scenario == "return":
        back = slice(RETURN + 100_000, N - 5_000)
        on_a = np.mean(source[back] == 0)
        err_back = video_error(out, fm, back)
        line += f"; after A returns: A-led mix {on_a:.1%}, RMSE {err_back:.2f}"
        ok = on_a > .95 and err_back < 1.0
    print(line)
    return fused, err, ok


def main():
    db = float(next((a.split('=')[1] for a in sys.argv if a.startswith('--db=')), 3))
    only = next((a.split('=')[1] for a in sys.argv if a.startswith('--scenario=')), None)
    a_fault = next((a.split('=')[1] for a in sys.argv if a.startswith('--a-fault=')), "clipped")
    db_c = next((float(a.split('=')[1]) for a in sys.argv if a.startswith('--db-c=')), None)
    baseline = float(next((a.split('=')[1] for a in sys.argv if a.startswith('--single-rmse=')), 0))
    ok = True
    for scenario in ((only,) if only else ("later", "start", "return")):
        fused, err, scenario_ok = run(db, scenario, a_fault, db_c)
        # From +10 dB B+C must fuse and beat one C5 (0.86 codes at +10 dB). Below,
        # the B-C delay search is not reliable (peak wanders): no fusion is
        # allowed, never worse than one C5 (1.24 at +6 dB, 2.28 at +3 dB).
        if scenario == "close":
            ok &= scenario_ok and err < .7          # C alone (A-led mix of three: 0.60)
        elif baseline:
            ok &= scenario_ok and err < baseline
        elif db >= 10:
            ok &= scenario_ok and fused > .9 and err < .8
        else:
            ok &= scenario_ok and err < (1.3 if db >= 6 else 2.4)
    print("PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
