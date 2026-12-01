"""Triversity: rtl/video/chroma.v bit-exact against chroma_model.hw_decode on
codes through the receive chain (colour test picture, three C5s at 20 dB C/N)
and the RTL vid_sync's line counter. Compares Y, U, V every clock of a field's picture area.

    python fpga/sim/run_chroma_tb.py [NTSC|PAL]       (needs C5VRX's research/)
"""
import subprocess, sys, tempfile
from pathlib import Path
import numpy as np
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE)); sys.path.insert(0, str(HERE.parent / 'model'))
import rtl as rtl_  # noqa: E402
import chroma_model as C  # noqa: E402
LAT = 6


def check_burst_recovery():
    with tempfile.TemporaryDirectory() as tmp:
        exe = str(Path(tmp) / 'tb')
        subprocess.run(['iverilog', '-g2012', *rtl_.inc(), '-s', 'tb_chroma_burst', '-o', exe,
                        str(HERE / 'tb_chroma_burst.v'), *rtl_.src('chroma.v')], check=True)
        for ppm in (100, -100):
            subprocess.run(['vvp', '-n', exe, f'+ppm={ppm}'], check=True)


def compare_rtl(label, codes, hc, pal, line_sync, k0, k1, vhold=None):
    vhold = np.zeros_like(hc) if vhold is None else vhold
    Y, U, V = C.hw_decode(codes[:k1], hc[:k1], pal[:k1], line_sync[:k1], vhold=vhold[:k1])
    with tempfile.TemporaryDirectory() as t:
        t = Path(t)
        stop = k1 + LAT + 2
        (t / 'code.hex').write_text('\n'.join(f'{c:02x}' for c in codes[:stop]) + '\n')
        hcpal = (vhold[:stop] << 14) | (line_sync[:stop] << 13) | (pal[:stop] << 12) | hc[:stop]
        (t / 'hcpal.hex').write_text('\n'.join(f'{h:04x}' for h in hcpal) + '\n')
        subprocess.run(['iverilog', '-g2012', *rtl_.inc(), '-o', str(t / 'tb'), str(HERE / 'tb_chroma.v'),
                        *rtl_.src('chroma.v')], check=True)
        subprocess.run(['vvp', '-n', str(t / 'tb'), f'+n={k1 + LAT + 2}', f'+k0={k0}', f'+k1={k1 + LAT + 1}'],
                       cwd=t, check=True, capture_output=True)
        o = np.loadtxt(t / 'out.txt', dtype=np.int64)
    k = o[:, 0] - LAT
    m = (k >= k0) & (k < k1)
    h = hc[np.clip(k, 0, len(codes) - 1)]
    m &= (h >= 410) & (h < 2500)          # blanking transitions are outside the picture comparison
    sv = lambda x: np.where(x >= 512, x - 1024, x)
    got = np.stack([o[m, 1], sv(o[m, 2]), sv(o[m, 3])], 1)
    want = np.stack([Y[k[m]], U[k[m]], V[k[m]]], 1)
    bad = np.nonzero((got != want).any(1))[0]
    print(f'{label}: {m.sum()} clocks, {len(bad)} differ')
    if len(bad):
        j = bad[0]
        print('first at clock', k[m][j], 'hc', hc[k[m][j]], 'rtl', got[j], 'model', want[j])
        raise AssertionError(f'{label}: RTL differs from model')
    return Y, U, V


def check_adaptive_bw(std):
    p = std == 'PAL'
    width = 2560 if p else 2542
    k = np.arange(76 * width)
    ln, hc = np.divmod(k, width)
    pal = np.full_like(k, p)
    # vid_sync clears seen between lines, then qualifies the next sync pulse.
    line_sync = (ln != 58) & (hc >= 85)
    phase = 2 * np.pi * C.FSC[std] / C.FS * k
    swing = (1 - 2 * (ln & 1)) * np.pi / 4 if p else 0
    phase_fault = np.where((ln >= 52) & (ln <= 53), 2.2, 0)
    burst = (hc >= 220) & (hc < 320)
    porch = (hc >= 334) & (hc < 368)
    active = hc >= 420
    noise = np.select([ln == 30, ln == 31, (ln >= 32) & (ln <= 34)], [6, 6, 12])
    value = np.where(burst, 20 - 8 * np.sin(phase + swing + phase_fault), 20)
    value = np.where(porch, 20 + noise * (1 - 2 * ((k // 2) & 1)), value)
    value = np.where(active, 32 + 8 * np.sin(phase), value)
    codes = np.rint(value).astype(int)
    y, u, v = compare_rtl(f'{std} adaptive B/W', codes, hc, pal, line_sync, 2 * width, len(k) - 8)
    y0, u0, v0 = C.hw_decode(codes, hc, pal, line_sync, adaptive_bw=False)
    patch = (hc[:len(y)] >= 800) & (hc[:len(y)] < 1000)
    np.testing.assert_array_equal(y[patch], y0[:len(y)][patch])
    clean = (ln[:len(y)] == 29) & patch
    np.testing.assert_array_equal(u[clean], u0[:len(y)][clean])
    np.testing.assert_array_equal(v[clean], v0[:len(y)][clean])
    mag = lambda a, b, l: np.mean(np.hypot(a[l * width + 800:l * width + 1000],
                                          b[l * width + 800:l * width + 1000]))
    assert mag(u, v, 58) == 0                 # loss of line sync mutes this line
    for l, fraction in [(30, .75), (31, .5), (32, 0), (37, 0), (38, .25),
                        (39, .5), (40, .75), (41, 1), (52, .5), (53, 0), (61, 0)]:
        baseline = mag(u0, v0, l)
        assert baseline > 0, f'{std} line {l}: missing baseline colour'
        measured = mag(u, v, l)
        assert abs(measured / baseline - fraction) < (.10 if fraction else 1e-9), (std, l, measured, baseline, fraction)

    # On a monochrome output line with genuine source chroma, test whether
    # bypassing subtraction leaks subcarrier into the flat-luma test patch.
    y_bypass, _, _ = C.hw_decode(codes, hc, pal, line_sync, subtract_mono=False)
    segment = slice(33 * width + 800, 33 * width + 1000)
    rms = lambda a: np.sqrt(np.mean((a[segment] - 256) ** 2))
    print(f'{std} monochrome luma error: subtract {rms(y):.2f}, bypass {rms(y_bypass):.2f} (8-code units RMS)')
    assert rms(y) < rms(y_bypass)


def main():
    std = sys.argv[1] if len(sys.argv) > 1 else 'NTSC'
    if std == 'NTSC':
        check_burst_recovery()
    check_adaptive_bw(std)
    if '--synthetic-only' in sys.argv:
        return
    cache = HERE.parent / 'build' / f'colour_codes_{std}_20.npz'
    if not cache.exists():
        subprocess.run([sys.executable, str(HERE.parent / 'model' / 'chroma_model.py'), std, '20'], check=True)
    z = np.load(cache)
    codes, hc, pal = z['codes'], z['hc'], z['pal']
    n = len(codes)
    line_sync = z['line_sync'] if 'line_sync' in z else np.ones_like(hc)
    vhold = z['vhold'] if 'vhold' in z else None
    if vhold is None:   # a cache from before vid_sync's vertical-interval hold: rebuild it
        cache.unlink()
        subprocess.run([sys.executable, str(HERE.parent / 'model' / 'chroma_model.py'), std, '20'], check=True)
        z = np.load(cache)
        codes, hc, pal, line_sync, vhold = z['codes'], z['hc'], z['pal'], z['line_sync'], z['vhold']
    compare_rtl(std, codes, hc, pal, line_sync, n - 700000, n - 400000, vhold)


if __name__ == '__main__':
    main()
