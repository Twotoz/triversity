"""Capture or replay LCD_IQ_DEBUG USB packets from the Tang Nano 20K."""
import argparse
import binascii
import csv
import struct
import sys
import time
from pathlib import Path

import numpy as np

from analyze_iq_trace import decode, field_status


MAGIC = b"\xa5\x5aD1"
SAMPLE_RATE = 40_000_000
HEADER_BYTES, LINE_COUNT, LINE_BYTES = 128, 32, 16
SAMPLE_OFFSET = HEADER_BYTES + LINE_COUNT * LINE_BYTES
SOURCE = ("mix", "a", "b", "c")
KP = ("default", "narrow", "wide", "adaptive")
EVENTS = ("colour mute", "burst phase", "video lock", "fusion", "IQ fold",
          "concealment", "periodic", "manual")


class PacketReader:
    def __init__(self):
        self.pending = bytearray()
        self.rejected = 0

    def feed(self, data):
        self.pending.extend(data)
        while True:
            start = self.pending.find(MAGIC)
            if start < 0:
                del self.pending[:-3]
                return
            del self.pending[:start]
            if len(self.pending) < 7:
                return
            kind, length = struct.unpack_from("<BH", self.pending, 4)
            sample_bytes = length - SAMPLE_OFFSET
            if not ((kind == 0 and length == 12) or
                    (kind == 1 and 4 <= sample_bytes <= 16384 and sample_bytes & (sample_bytes - 1) == 0)):
                self.rejected += 1
                del self.pending[0]
                continue
            end = 7 + length
            if len(self.pending) < end + 2:
                return
            want = struct.unpack_from("<H", self.pending, end)[0]
            if binascii.crc_hqx(self.pending[4:end], 0xffff) != want:
                self.rejected += 1
                del self.pending[0]
                continue
            payload = bytes(self.pending[7:end])
            del self.pending[:end + 2]
            yield kind, payload


def bits(word, offset, width=1):
    return (int(word) >> offset) & ((1 << width) - 1)


def burst_status(word):
    return {
        "burst_amp": bits(word, 0, 16),
        "porch_noise": bits(word, 16, 11),
        "phase_ok": bits(word, 27),
        "burst_valid": bits(word, 28),
        "h_sync": bits(word, 29),
        "kill": bits(word, 30),
        "muted": bits(word, 31),
    }


def receiver_status(words, trigger_tick):
    seen, state, gain_mode, marker = words
    cn = bits(gain_mode, 0, 12)
    count = bits(marker, 0, 16)
    flags = bits(state, 8, 8)
    age = ((trigger_tick - seen) & 0xffffffff) / (SAMPLE_RATE / 1000)
    return {
        "marker_count": count,
        "marker_age_ms": age if count else None,
        "gain": bits(state, 0, 8),
        "flags": flags,
        "afc_locked": bits(flags, 0),
        "video": bits(flags, 1),
        "busy": bits(flags, 2),
        "dc_needed": bits(flags, 3),
        "channel": bits(state, 16, 8),
        "signal": bits(state, 24, 8),
        "cn_db": (cn - 1000) / 10 if cn else None,
        "gain_mode": bits(gain_mode, 16, 12),
        "settings": bits(marker, 16, 12),
    }


def decode_capture(payload):
    header = struct.unpack_from("<32I", payload)
    capture_id, tick, start, summary = header[:4]
    samples = np.frombuffer(payload, dtype=np.uint8, offset=SAMPLE_OFFSET).reshape(-1, 4)
    rows = np.frombuffer(payload[HEADER_BYTES:SAMPLE_OFFSET], dtype="<u4").reshape(LINE_COUNT, 4)
    lines = []
    for time_tick, burst, mix, gain in rows[:bits(summary, 16, 6)]:
        offset = ((int(time_tick) - tick + 0x80000000) & 0xffffffff) - 0x80000000
        lines.append({
            "capture": capture_id,
            "offset_us": offset / (SAMPLE_RATE / 1e6),
            **burst_status(burst),
            "weight_a": bits(mix, 0, 8), "weight_b": bits(mix, 8, 8), "weight_c": bits(mix, 16, 8),
            "source": bits(mix, 24, 2), "reference_weak": bits(mix, 26), "reference_lost": bits(mix, 27),
            "aligned_b": bits(mix, 28), "aligned_c": bits(mix, 29),
            "pal": bits(mix, 30), "locked": bits(mix, 31),
            "gain_a": bits(gain, 0, 8), "gain_b": bits(gain, 8, 8), "gain_c": bits(gain, 16, 8),
            "read_slot": bits(gain, 26, 2), "write_slot": bits(gain, 24, 2),
            "race_reader": bits(gain, 28), "write_replaced_pending": bits(gain, 29),
            "write_action": bits(gain, 30, 2),
        })
    return {
        "id": capture_id,
        "tick": tick,
        "first_tick": start,
        "missed": bits(summary, 0, 16),
        "events": [name for i, name in enumerate(EVENTS) if bits(summary, 22 + i)],
        "position": header[4],
        "burst": burst_status(header[5]),
        "colour": header[6],
        "buffer": header[7],
        "mix": header[8],
        "quality": header[9],
        "rq": [bits(header[10], i * 10, 10) for i in range(3)],
        "sync_q": bits(header[11], 0, 16),
        "video_gain_q8": bits(header[11], 16, 16),
        "align": header[12],
        "field_counters": field_status(header[14]),
        "receivers": [receiver_status(header[16 + i * 4:20 + i * 4], tick) for i in range(3)],
        "filter": bits(header[28], 0),
        "force": SOURCE[bits(header[28], 1, 2)],
        "kp_mode": KP[bits(header[28], 3, 2)],
        "lines": lines,
        "samples": samples,
    }


def iq_quality(samples):
    raw = samples[:, :3]
    valid = raw & 64 != 0
    iq = decode(raw)
    power = np.abs(iq) ** 2
    same = ((iq[:-1].real < 0) == (iq[1:].real < 0)) & ((iq[:-1].imag < 0) == (iq[1:].imag < 0))
    step_i = np.abs(np.diff(iq.real, axis=0)) == 3
    step_q = np.abs(np.diff(iq.imag, axis=0)) == 3
    i_away = np.maximum(abs(iq[1:].real), abs(iq[:-1].real)) > .5
    q_away = np.maximum(abs(iq[1:].imag), abs(iq[:-1].imag)) > .5
    jumps = same & ((step_i & q_away) | (step_q & i_away))
    corners = (abs(iq.real) == 3.5) & (abs(iq.imag) == 3.5)
    stats = []
    for lane in range(3):
        v = valid[:, lane]
        adjacent = v[1:] & v[:-1]
        stats.append({
            "valid": int(v.sum()),
            "mean_power": float(power[v, lane].mean()) if v.any() else 0.0,
            "corners_pm": round(1000 * (v & corners[:, lane]).sum() / max(1, v.sum())),
            "jumps_pm": round(1000 * (adjacent & jumps[:, lane]).sum() / max(1, adjacent.sum())),
        })
    return stats


def show_capture(capture, previous_fields=None):
    mix, burst, quality, align = (capture[k] for k in ("mix", "burst", "quality", "align"))
    weights = "/".join(str(bits(mix, 8 * i, 8)) for i in range(3))
    event = ", ".join(capture["events"]) or "-"
    real, predicted, anchors, _, _, error = capture["field_counters"]
    field_delta = ""
    if previous_fields:
        previous_tick, previous_real, previous_predicted = previous_fields
        elapsed = ((capture["tick"] - previous_tick) & 0xffffffff) / SAMPLE_RATE
        if 0 < elapsed < 4:
            field_delta = f' ({(real-previous_real)&255}/{(predicted-previous_predicted)&255} in {elapsed:.3f}s)'
    print(f'#{capture["id"]} {capture["tick"] / SAMPLE_RATE:.3f}s [{event}] '
          f'{"PAL" if bits(mix, 30) else "NTSC"} lock={bits(mix,31)} '
          f'IQ source={capture["force"]} weights A/B/C={weights} '
          f'fallback={("0", "1 (B)", "2 (C)", "3 (B+C on B)")[bits(mix,24,2)]} pll={"kp1/2" if bits(capture["quality"], 12) else "kp1/4"}'
          f' ({capture["kp_mode"]}) missed={capture["missed"]}')
    print(f'  burst={burst["burst_amp"]} porch={burst["porch_noise"]} '
          f'phase={burst["phase_ok"]} H={burst["h_sync"]} valid={burst["burst_valid"]} muted={burst["muted"]} '
          f'V real/predicted={real}/{predicted}{field_delta} V reanchors={anchors} error={error:+d} samples '
          f'lag B/C={bits(align,0,6)}/{bits(align,6,6)}')
    for i, (rx, stats) in enumerate(zip(capture["receivers"], iq_quality(capture["samples"]))):
        age = rx["marker_age_ms"]
        gain = f'G{rx["gain"]}' if age is not None and age < 3000 else "no recent marker"
        cn = "--" if rx["cn_db"] is None else f'{rx["cn_db"]:.1f}'
        print(f'  {"ABC"[i]} {gain} C/N={cn} chan={rx["channel"]} flags=0x{rx["flags"]:02x} '
              f'AFC={rx["afc_locked"]} video={rx["video"]} DC={rx["dc_needed"]} '
              f'RQ={capture["rq"][i]} good={bits(quality,9+i)} usable={bits(quality,6+i)} '
              f'valid={stats["valid"]} power={stats["mean_power"]:.1f} '
              f'corners/jumps={stats["corners_pm"]}/{stats["jumps_pm"]} pm')


def read_packets(opts, reader):
    if opts.input:
        with opts.input.open("rb") as source:
            while data := source.read(16384):
                yield from reader.feed(data)
        return
    import serial

    port = serial.Serial(port=None, baudrate=1_000_000, timeout=.2)
    port.port, port.dtr, port.rts = opts.port, False, False
    with port:
        commands = {"default": "0", "narrow": "1", "wide": "2", "adaptive": "3",
                    "mix": "m", "a": "a", "b": "b", "c": "c", "on": "f", "off": "n",
                    "events": "e", "periodic": "p", "manual": "h"}
        for option in (opts.source, opts.filter, opts.trigger, opts.kp):
            if option:
                port.write(commands[option].encode("ascii"))
        if opts.capture:
            port.write(b"t")
        # The FPGA only sends while it hears from the host at least once a
        # second; "x" closes the link so the next JTAG load finds the bridge idle.
        port.write(b"k")
        keepalive = time.monotonic()
        destination = opts.output.open("wb") if opts.output else None
        try:
            deadline = time.monotonic() + opts.seconds
            while time.monotonic() < deadline:
                if time.monotonic() - keepalive > .25:
                    port.write(b"k")
                    keepalive = time.monotonic()
                data = port.read(port.in_waiting or 1)
                if destination:
                    destination.write(data)
                yield from reader.feed(data)
        finally:
            port.write(b"x")
            port.flush()
            if destination:
                destination.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--port", help="USB UART on the Tang Nano")
    source.add_argument("--input", type=Path, help="replay a saved byte stream")
    parser.add_argument("--seconds", type=float, default=12)
    parser.add_argument("--source", choices=SOURCE)
    parser.add_argument("--filter", choices=("on", "off"))
    parser.add_argument("--kp", choices=KP, help="PLL loop gain: build default, narrow 1/4, wide 1/2, adaptive")
    parser.add_argument("--trigger", choices=("events", "periodic", "manual"))
    parser.add_argument("--capture", action="store_true", help="request an immediate capture")
    parser.add_argument("--output", type=Path, help="save the raw USB stream")
    parser.add_argument("--lines", type=Path, help="export per-line diagnostics as CSV")
    parser.add_argument("--iq", type=Path, help="export packed IQ and demod samples as NPZ")
    opts = parser.parse_args()
    if opts.seconds <= 0 or (opts.input and any((opts.source, opts.filter, opts.trigger, opts.capture, opts.output))):
        parser.error("set a positive duration and use capture controls only with --port")

    reader = PacketReader()
    captures = beats = 0
    previous = None
    previous_fields = None
    groups = []
    lines = opts.lines.open("w", newline="") if opts.lines else None
    writer = None
    try:
        for kind, payload in read_packets(opts, reader):
            if kind == 0:
                version, heartbeat, flags = struct.unpack("<3I", payload)
                clocks = "".join(name if bits(flags, i) else "-" for i, name in enumerate("ABC"))
                status = (clocks, bits(flags, 3, 2), bits(flags, 5), bits(flags, 8, 2))
                if previous != status or heartbeat % 8 == 0:
                    print(f'USB heartbeat {heartbeat} build={version:07x} clocks={clocks} '
                          f'source={SOURCE[status[1]]} noise-filter={status[2]} kp={KP[status[3]]}')
                previous = status
                beats += 1
                continue
            capture = decode_capture(payload)
            show_capture(capture, previous_fields)
            previous_fields = (capture["tick"], *capture["field_counters"][:2])
            captures += 1
            if opts.iq:
                groups.append((capture["id"], capture["first_tick"], capture["samples"]))
            if lines and capture["lines"]:
                if writer is None:
                    writer = csv.DictWriter(lines, fieldnames=capture["lines"][0])
                    writer.writeheader()
                writer.writerows(capture["lines"])
    finally:
        if lines:
            lines.close()
    if opts.iq and groups:
        ids, ticks, samples = zip(*groups)
        np.savez_compressed(opts.iq, capture=ids, first_tick=ticks,
                            sample_rate=SAMPLE_RATE, samples=np.stack(samples))
    print(f"{captures} captures, {beats} USB heartbeats, {reader.rejected} bad packets")
    sys.exit(0 if captures or beats else 1)


if __name__ == "__main__":
    main()
