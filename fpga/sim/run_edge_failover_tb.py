"""The range edge: A falls into noise while B is still a few dB over it.

On the board (walks 2026-11-30) only B (with an LNA) carried at the edge:
A and C at maximum gain with C/N about -3 dB, B at +1 .. +5 dB. With A as
the fixed reference, B's alignment to A misses (no correlation peak in
noise) and drops B, while the failover only took B above about +5 dB
(M4/M2^2 good threshold). The output was A's noise.

Scenario: 0 .. 120k samples all three at about +18 dB (B and C align),
then A and C noise only and B at +3 dB (EDGE_DB). The combiner should hand
over to B and its video should track the FM source.

The same handover is checked with A stuck at one IQ word and with A's noise
driven into the quantizer rails. Specify --a-fault to run only one case.
The default run also checks backup selection during an A marker.

    python fpga/sim/run_edge_failover_tb.py [--db=3] [--a-fault=noise|stuck|clipped]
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
N = 330_000
EDGE = 120_000


def inputs(edge_db, a_fault="noise"):
    rng = np.random.default_rng(4711)
    k = np.arange(N)
    fm = 3e6 + 1.4e6 * np.sin(k * .031) + .45e6 * np.sin(k * .59)
    phase = 2 * np.pi * np.cumsum(fm) / FS
    edge_noise = 10 ** (-edge_db / 20)
    waves = []
    for index, (delay, cfo) in enumerate([(31, 0), (14, 2500), (10, -3500)]):
        carrier = np.exp(1j * (np.roll(phase, -delay) + .8 * index + 2 * np.pi * cfo * k / FS))
        noise = lfilter([.15, .35, .35, .15], [1],
                        rng.normal(size=len(k)) + 1j * rng.normal(size=len(k)))
        noise /= np.sqrt(np.mean(np.abs(noise) ** 2))
        z = carrier + .12 * noise
        if index == 1:
            z[EDGE:] = carrier[EDGE:] + edge_noise * noise[EDGE:]
            z[EDGE:] /= np.sqrt(1 + edge_noise ** 2)        # the C5's AGC holds the level
        elif index == 0 and a_fault == "stuck":
            z[EDGE:] = (10 + 3j) / 6
        elif index == 0 and a_fault == "clipped":
            z[EDGE:] = (65 / 6) * noise[EDGE:]
        else:
            z[EDGE:] = noise[EDGE:]
        waves.append(mrc3_model.to_raw3(6 * z).astype(np.int64))
    valid = np.full(len(k), 7)
    return fm, valid << 18 | waves[2] << 12 | waves[1] << 6 | waves[0]


def compile_rtl(work):
    exe = work / "tb"
    subprocess.run(["iverilog", "-g2012", *rtl.inc(), "-s", "tb_fade_failover", "-o", str(exe),
                    str(HERE / "tb_fade_failover.v"), *rtl.src("align_bc.v", "mrc3_core.v",
                                                             "cordic_angle.v", "cordic_iter.v", "mul_dsp.v")], check=True)
    return exe


def rtl_run(work, n):
    exe = compile_rtl(work)
    result = subprocess.run(["vvp", "-n", str(exe), f"+n={n}"], cwd=work, check=True,
                            text=True, capture_output=True)
    samples = [line for line in result.stdout.splitlines() if len(line) == 3]
    assert len(samples) == n
    return np.array([int(line, 16) if "x" not in line.lower() else 0 for line in samples])


def check_marker_backup():
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        exe = compile_rtl(work)
        subprocess.run(["vvp", "-n", str(exe), "+marker_backup"], cwd=work, check=True)


def video_error(words, fm, span):
    expected = lfilter(np.ones(8) / 8, [1], 25.5 + fm / 1e6 * 4.2)
    expected = np.roll(expected, 2048 - 31 + 20)
    y = lfilter(np.ones(8) / 8, [1], words & 63)
    return min(np.sqrt(np.mean((y[span] - np.roll(expected, delay)[span]) ** 2)) for delay in range(-24, 25))


def check_edge(edge_db, a_fault):
    fm, iq = inputs(edge_db, a_fault)
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        (work / "fade.hex").write_text("".join(f"{v:06x}\n" for v in iq))
        out = rtl_run(work, len(iq))
    source = out >> 6 & 3
    strong = slice(60_000, EDGE - 5_000)
    edge = slice(EDGE + 40_000, N - 5_000)
    on_b = np.mean(source[edge] == 1)
    err_strong, err_edge = video_error(out, fm, strong), video_error(out, fm, edge)
    print(f"edge B at +{edge_db:g} dB, A {a_fault}, C noise: B selected {on_b:.1%}; "
          f"video RMSE strong {err_strong:.2f}, edge {err_edge:.2f} DAC codes")
    # B must carry (A's noise gives about 15 DAC codes); FM at 0 dB itself is
    # near its threshold (about 4.4), at +3 dB about 2.3. Below 0 dB the
    # envelope statistic cannot tell B from noise, so that is not checked.
    return edge_db < 0 or (on_b > .95 and err_edge < (6 if edge_db < 2 else 3.5))


def main():
    edge_db = float(next((a.split('=')[1] for a in sys.argv if a.startswith('--db=')), 3))
    a_fault = next((a.split('=')[1] for a in sys.argv if a.startswith('--a-fault=')), None)
    faults = ("noise", "stuck", "clipped")
    if a_fault is not None and a_fault not in faults:
        sys.exit(f"invalid A fault: {a_fault}")
    if a_fault is None:
        check_marker_backup()
    results = [check_edge(edge_db, fault) for fault in (faults if a_fault is None else (a_fault,))]
    ok = all(results)
    print("PASS" if ok else "FAIL")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
