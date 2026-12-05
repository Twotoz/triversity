"""Verify USB UART controls, clock-loss heartbeat and the capture wire format."""
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

import rtl
from lcd_iq_debug import PacketReader, decode_capture


def main():
    here = Path(__file__).resolve().parent
    with tempfile.TemporaryDirectory() as loc:
        work = Path(loc)
        sim = str(work / "tb")
        subprocess.run(["iverilog", "-g2005", "-s", "tb_lcd_iq_debug", "-o", sim,
                        str(here / "tb_lcd_iq_debug.v"), *rtl.src("lcd_iq_debug.v")], check=True)
        subprocess.run(["vvp", "-n", sim], cwd=work, check=True)
        replay = subprocess.run([sys.executable, str(here / "lcd_iq_debug.py"),
                                 "--input", "lcd_iq_debug.bin", "--lines", "lines.csv",
                                 "--iq", "samples.npz"], cwd=work, check=True, text=True, capture_output=True)
        assert "3 captures" in replay.stdout
        assert "gain_a" in (work / "lines.csv").read_text().splitlines()[0]
        with np.load(work / "samples.npz") as exported:
            assert exported["samples"].shape == (3, 16, 4)
        raw = (work / "lcd_iq_debug.bin").read_bytes()
        subprocess.run(["iverilog", "-g2005", "-DTRI_LCDBUF", "-DTRI_LCD_IQ_DEBUG",
                        *rtl.inc(), "-s", "tb_lcd_iq_plain", "-o", sim,
                        str(here / "tb_lcd_iq_debug.v"), *rtl.src("lcd_out.v")], check=True)
        subprocess.run(["vvp", "-n", sim], cwd=work, check=True)

    reader = PacketReader()
    packets = []
    for pos in range(0, len(raw), 73):
        packets.extend(reader.feed(raw[pos:pos + 73]))
    assert reader.rejected == 0
    beats = [struct.unpack("<3I", payload) for kind, payload in packets if kind == 0]
    assert len(beats) >= 2 and beats[-1][2] & 7 == 6, beats
    captures = [decode_capture(payload) for kind, payload in packets if kind == 1]
    assert [c["events"] for c in captures] == [["periodic"], ["manual"], ["manual"]]
    assert captures[-1]["force"] == "c" and not captures[-1]["filter"]
    assert captures[-1]["position"] == 0xabc12345
    assert [r["gain"] for r in captures[-1]["receivers"]] == [53, 54, 55]
    assert [captures[-1]["lines"][-1][f"gain_{lane}"] for lane in "abc"] == [53, 54, 55]
    for c in captures:
        data = np.frombuffer(c["samples"].tobytes(), dtype="<u4")
        np.testing.assert_array_equal(data, np.arange(c["first_tick"], c["first_tick"] + 16))
        assert c["tick"] - c["first_tick"] == 8
        assert all(row["burst_amp"] == 0x123 and row["h_sync"] for row in c["lines"])
        times = [row["offset_us"] for row in c["lines"]]
        assert all(a < b for a, b in zip(times, times[1:]))
    damaged = bytearray(raw)
    damaged[10] ^= 0x40
    parser = PacketReader()
    assert len(list(parser.feed(damaged))) == len(packets) - 1 and parser.rejected == 1
    print("LCD IQ debug PASS: UART controls, pre/post history, line order, CRC, clock-loss heartbeat and plain LCD pixels")


if __name__ == "__main__":
    main()
