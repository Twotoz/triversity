<div align="center">
  <img src="docs/logo.png" alt="C5VRX Triversity" width="600" />

  <p><strong>Three ESP32-C5 receivers, one FPGA, true diversity with IQ fusion</strong></p>
  <p>Three Seeed Studio XIAO ESP32-C5 receive the same 5.8 GHz FPV channel on their own antennas; a Sipeed Tang Nano 20K fuses their IQ before demodulation and drives an 800x480 screen in colour, with a menu and a DVR.</p>

  <p>
    <a href="https://twotoz.github.io/triversity/"><img src="https://img.shields.io/badge/Web%20Flasher-Triversity-1f6feb?style=flat" alt="Web flasher" /></a>
    <a href="https://twotoz.github.io/C5VRX/"><img src="https://img.shields.io/badge/C5VRX-Website-1f6feb?style=flat" alt="C5VRX website" /></a>
    <a href="https://discord.gg/3YNgJRHmzD"><img src="https://img.shields.io/badge/Discord-Join-5865F2?logo=discord&amp;logoColor=white" alt="Join the C5VRX Discord" /></a>
    <img src="https://img.shields.io/badge/receivers-3%C3%97%20ESP32--C5-111111" alt="3x ESP32-C5" />
    <img src="https://img.shields.io/badge/FPGA-Tang%20Nano%2020K-success" alt="Tang Nano 20K" />
    <img src="https://img.shields.io/badge/RF-5.8%20GHz%20(48%20channels)-6f42c1" alt="5.8 GHz" />
    <img src="https://img.shields.io/badge/output-800x480%20colour%20LCD-orange" alt="Colour LCD" />
    <img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="GPL-3.0-only" />
  </p>

  <p>
    <img src="docs/osd_menu.png" alt="Triversity menu" width="49%" />
    <img src="docs/osd_live.png" alt="Triversity live view" width="49%" />
  </p>
</div>

---

Each C5 streams raw IQ (3-bit I + 3-bit Q, 40 MS/s) plus its sample clock to
the FPGA. The FPGA aligns the three streams, combines them **before** FM
demodulation (maximal-ratio combining with a phase tracker per branch),
demodulates once and shows the picture with an on-screen menu.

- Three receivers, three antennas, one picture: a fading antenna counts less,
  a dead one drops out, and together they push the FM threshold down.
- Mode Single, Diversity (two C5s fused) or Triversity (three fused).
- Gain, DC and AFC stay local on each C5; the FPGA sets the channel and the
  settings over one shared wire.
- All three C5s run the same firmware; the wiring decides which is A, B or C.
- Three buttons on C5 A (Up, Select, Down) drive the menu.
- Colour (NTSC and PAL), 60 / 50 pictures a second on the screen.
- HQ DVR: every field as a 720-wide colour JPEG on the Tang's TF card, 60 / 50
  fields a second, next to Triversity and the full menu (fields buffered in
  the Tang's SDRAM).

> [!NOTE]
> **Triversity is an official C5VRX version**, made by Twotoz and the C5VRX
> contributors as part of the C5VRX project.

> [!NOTE]
> **Status:** C5 firmware and FPGA bitstream build; models, RTL, the video
> path and the OSD are verified in simulation. Nothing has run on a board yet.

## Flashing

Use the [web flasher](https://twotoz.github.io/triversity/) in desktop Chrome
or Edge to program each XIAO and the Tang Nano 20K over their own USB ports.
For a downloaded FPGA bitstream, run the `openFPGALoader` command shown next
to the download.

Gowin Programmer can reject the Apicula-generated `.fs` files with
`different id-code`. The Tang Nano 20K has a `GW2AR-18C` and reports JTAG
ID `0x0000081b`, which is shared by other `GW2A(R)-18(C)` parts. If the
board is a Tang Nano 20K and reports that ID, use the web flasher or
`openFPGALoader`. For the LCD build:

```sh
openFPGALoader -b tangnano20k --detect
openFPGALoader -b tangnano20k triversity_lcd.fs    # temporary SRAM test
openFPGALoader -b tangnano20k -f triversity_lcd.fs # persistent SPI flash
```

Pushes to `main` that change the firmware or FPGA design publish a release
(`release.yml`). The Pages workflow mirrors recent releases into the web flasher.

### Bitstreams

The LCD and HDMI share the Tang's pins, so choose the build for your screen.

![FPGA build comparison. LCD-TRIDVR combines three C5s, HQ DVR and the compact OSD on LCD. LCD-DVR and HDMI-DVR combine two C5s. The other builds combine three C5s.](docs/fpga-bitstreams.svg)

<details>
<summary>Bitstream filenames and build commands</summary>

| build | file | `fpga/build.sh` |
|---|---|---|
| LCD | `triversity_lcd.fs` | `NODVR=1 LCDBUF=1` |
| LCD-DVR | `triversity_lcd_dvr.fs` | `TRIDVR=1 NOC=1` |
| LCD-TRIDVR (test build) | `triversity_lcd_tridvr.fs` in CI, `triversity_dvr.fs` locally | `TRIDVR=1 LITE=1` |
| HDMI | `triversity_hdmi.fs` (locally `triversity_hdmibuf.fs`) | `HDMIBUF=1` |
| HDMI-DVR | `triversity_hdmi_dvr.fs` | `TRIDVR=1 HDMI=1 NOC=1` |
| HDMI90 | `triversity_hdmi90.fs` | `HDMI90=1 NOC=1` |
| LCD-DEBUG | `triversity_lcd_debug.fs` | `NODVR=1 DEBUG=1` |
| HDMI-DEBUG | `triversity_hdmi_debug.fs` | `HDMI=1 NODVR=1 DEBUG=1` |

</details>

The buffered LCD is ~3 ms behind the camera; HDMI (480p60 / 576p50 from the field
buffer, a fixed raster for strict monitors) and HDMI90 up to a field and a frame.
The others are locked to the camera line by line; a line-by-line HDMI raster
(`HDMI=1 NODVR=1`, HDMI-DEBUG) puts the field's top wherever the VTX came up.

DVR: the HQ DVR, a colour JPEG of every field to the TF card. The full menu
does not fit next to it, so the DVR builds have the compact OSD (`hq_ui.v`,
7-segment glyphs, the live view only): UP / DOWN channel, SELECT record on /
off. Hold SELECT to cycle Diversity and Single, or Triversity, Diversity
and Single on LCD-TRIDVR. Keep lock, Adaptive sync and Noise filter are on,
with Direct Gain and AFC as the C5s keep them. The compact LCD OSD picks
4:3 or 16:9 automatically. LCD-DVR and LCD-TRIDVR drive the panel line by
line while the DVR uses SDRAM. LCD-DEBUG also drives the LCD line by line.

The live picture has an overscan (18 of 800 columns off the left, 8 off the
right): cameras start the picture up to ~1.1 us after the standard, a black
bar at the edge otherwise. The DVR keeps the full line. The buffered LCD holds
the camera's pace with a frequency lock: the panel moves the whole picture a
line whenever the frame length steps, so the frame length moves one clock a
field and every frame keeps 525 / 625 lines. LCD-TRIDVR (three C5s next to
the DVR) is the stripped build for comparison videos (`LITE=1`): the receive chain (three-branch
combiner, Keep lock, Adaptive sync, Noise filter, colour, Direct Gain Level) and the HQ DVR are the
same as in the other builds, the live view has no per-C5 signal bars (a fused C5 shows full bars, the
others empty), no frequency digits and no channel toast timer, there is no link log, and only C5 A's
markers (its buttons, the start-up channel) reach the UI. It is a manual FPGA build only
(`fpga-lcd-tridvr` artifact), not in the pull-request checks.
Automatic releases carry six variants. To include HDMI90, manually run the
Release workflow with `include_hdmi90` enabled.

The HQ DVR buffers the fields in the Tang's built-in 8 MB SDRAM (block order,
up to four fields), so recording never takes block RAM or time from the
picture; the LCD and the 90 Hz builds use that SDRAM for their field buffer
instead. `fpga/build.sh` tries placements, seed and density, until one routes:
at ~85 % (the DVR builds) not every one does. `PLACEMENT=3:0.8 fpga/build.sh` builds
exactly one placement; every build writes `fpga/build/placement.txt` (commit,
placement, Yosys and nextpnr versions). CI and releases use the same pinned OSS
CAD Suite (2026-11-24, `.github/actions/build-fpga`), so a placement that routed
locally can be given to the FPGA workflow's manual run. The Release workflow
also takes an exact `hdmi90_placement` when HDMI90 is enabled. Each release
carries a `.placement.txt` per bitstream.

## Experimental hardware — flight safety warning

> [!WARNING]
> **Triversity is an experimental FPV receiver that has not flown yet. Bugs,
> signal loss or incompatibility with your VTX can cause sudden loss of video.
> Loss of FPV video can lead to a crash, property damage or serious injury.**
> Do not rely on it as your only means of keeping safe control of an aircraft.

- Test every firmware, bitstream and settings combination on the ground
  first, propellers removed.
- Scanning, channel changes, calibration and mode changes can interrupt the
  picture: do them on the ground.
- Provided under [GPL-3.0-only](LICENSE), including its warranty and
  liability provisions in sections 15–17.

## Menu

Rendered by the FPGA RTL in simulation (`fpga/sim/run_osd_tb.py`), pixel for
pixel what the LCD shows. The picture behind it went through the receive chain
too (three C5s at 13 dB C/N, IQ fusion, discriminator, sync): the grain is the
receiver's own.

| | |
|---|---|
| ![Editing the channel](docs/osd_menu_edit.png) | ![Editing the mode](docs/osd_menu_mode.png) |
| ![Receivers](docs/osd_receivers.png) | ![Aspect: Stretch](docs/osd_settings_aspect.png) |
| ![Signal](docs/osd_signal.png) | |

| | live view | menu | editing a value |
|---|---|---|---|
| Up / Down | channel | move | change (live) |
| Select | open menu | open / toggle / edit | done |
| Hold Select | | close | close |

The main menu ends with **Exit**. The Tang's own buttons work too: S1 is Down,
S2 Select (held: close), so with Down wrapping round and Exit the whole menu
works without the buttons on C5 A (S1 is no longer a reset).

**Start-up screen** (the menu builds): the Triversity logo, revealed from the
top, and below it C5 A / B / C, the build and its git commit, the channel, the
SD card and the video. A C5's dot is green once it is heard, red when it
reports its DC fault or is still silent after 1 s. The screen stays at least
1 s, then goes when there is video or on Select, after 3 s at the latest (also
with no C5 at all: then the picture is black and the menu still works). The
mode setting stays as set: a C5 that is missing or reports its DC fault is left
out of the fusion until it works (Diversity or Single meanwhile), also when it
starts later than the screen.

![Start-up screen](docs/osd_boot.png)

- **Channel**: all 48 (R, A, B, E, F, L); the pill lights up after a change.
- **Mode**: how many C5s are fused: Single (A), Diversity (A + B, IQ fusion)
  or Triversity (A + B + C, IQ fusion). C5s left out keep running and show
  Idle; the live view greys them out. Bottom left, the live view shows each
  C5's share of the combined signal as a bar (15 steps over three cells, on a
  faint track): blue while it is mixed in, amber when the failover hands the
  picture to that one C5, a grey letter for a C5 that gets nothing or is not
  heard.
- **Scan**: every channel 0.5 s, picks the one with the best sync.
- **Record**: Off -> On (video + link log) -> Log (link log only) -> Off;
  No card, Ready, the recording time, Log, Card err. The link log: every
  sixth field (0.1 s) a record with per C5 the C/N, signal and AFC / video
  flags, the combining weights, sync lock and quality, channel, mode, the Signal switches, the Noise filter's level and the DVR's field number (so it lines up with the video).
  `tools/trilog.py` turns it into CSV and a plot.
- **Receivers**: per C5 signal, C/N, gain row and AFC state.
- **Kept across power-ups**: the C5s store the menu's settings (link frames
  'S' / 'T': Keep lock, Adaptive sync, Noise filter, Logo, Aspect, Mode,
  Brightness or the 90 Hz mode; written 2 s after a change) and send them back
  at start-up (marker 7); with the channel, Direct Gain and AFC (marker 8)
  the menu starts as it was left. Recording always starts off.
- **Signal** (Keep lock, Adaptive sync, Noise filter and Native AGC On / Off; the first three On after power-up):
  - *Keep lock*: the picture and its timing stay up for ~0.5 s after the sync
    is lost (8000 lines) instead of going to the black free-run screen
    (`sim/sync_perf.py`: three 10 ms dropouts at 6 dB C/N, 525 lines on the
    free-run screen off, none on).
  - *Adaptive sync*: once the line lock is full the line phase is pulled in
    by e/8 instead of e/4: less horizontal jitter on a noisy signal; while
    locking it stays e/4 (line-start jitter at 0 dB C/N 71 -> 40 ns RMS; the
    same as off from 3 dB up).
  - *Noise filter*: adaptive noise suppression on the luma. The noise on the
    back porch (64 lines) picks a level 0..3; the luma then runs through a
    one-pole low-pass of that strength (`y += (x - y) >> level`). Level 0
    above ~13 dB C/N, so a good picture keeps all its detail; +2.4 to +3.9
    dB luma SINAD between 3 and 9 dB C/N (`sim/perf_vrx.py`).
- **Settings**: Direct Gain model (Level, Ultra, RSSI), AFC, aspect, logo,
  brightness, calibrate (filter and DC on every C5). The 90 Hz HDMI build has
  **90 Hz** in place of brightness: Free (the output runs on the crystal, the
  newest complete field; the default), Camera (the frames are locked to the
  fields, 3 to 2 NTSC / 9 to 5 PAL, and a field is shown while it is still
  coming in once the display cannot overtake it: ~12 ms less delay in NTSC).
  `sim/run_hdmi90_tb.py --mode=1`. (Smooth, a motion-compensated Camera,
  `rtl/video/motion.v`, is left out of the build: with it HDMI90 no longer
  placed; `fbuf` keeps it behind `SMOOTH`, `run_hdmi90_tb.py --mode=2 --motion`.)
- **Aspect**: 4:3 (the picture in the middle 640 columns, black bars), 16:9
  (full width, for 16:9 cameras), Stretch (a 4:3 picture over the full width:
  true geometry in the middle, the edges stretched), Auto (16:9 when the camera
  says so with CGMS-A on NTSC or WSS on PAL, else 4:3; detection checked in
  simulation, not yet with a real FPV camera).
- **Logo**: the small C5VRX logo in the live view, on or off.

The OSD is made for the 5" 800x480 screen: 12 x 24 pixel characters, a
monospace font that stays sharp at that size, no thin lines.

## Colour

The FPGA decodes the colour itself, from the same demodulated signal: burst
PLL, U / V demodulation, saturation from the burst, luma with the chroma
subtracted. Both pictures below are the source next to what the RTL
(`vid_sync.v` with `chroma.v`) makes of it after three C5s at 20 dB C/N.

| NTSC | PAL |
|---|---|
| ![NTSC](docs/colour_ntsc.png) | ![PAL](docs/colour_pal.png) |

FM noise rises with frequency and the colour sits at 3.6 / 4.4 MHz, so the
colour gets more noise than the brightness. Two measures halve its noise power
(measured on colour bars at 13 and 20 dB C/N): a narrower chroma filter (two
subcarrier periods) and U / V averaged with the line above (PAL's delay line,
used on NTSC too). Colour turns off when the burst is too weak.

## Why IQ fusion

Classic true diversity switches between receivers after demodulation, and AV
mixing adds demodulated video: both help against fades but cannot move the FM
threshold, so if every receiver is below it, the result is noise. IQ fusion
adds the signals first, so one demodulator sees a better signal.

Host simulation against one C5VRX receiver (production D32-R2 decoder), same
channel model (NTSC, independent noise, Rayleigh fading per antenna):

| C/N gain vs one C5VRX | static | fading 100 Hz | fading 300 Hz |
|---|---|---|---|
| 3 C5s, picture lock 50 % | +3.2 dB | +3.8 dB | +3.6 dB |
| 3 C5s, picture lock 90 % | +3.9 dB | +8.3 dB | +5.7 dB |
| 2 C5s, lock 50 % | +1.6 dB | +2.5 dB | +2.5 dB |
| 2 C5s, lock 90 % | +2.1 dB | +4.4 dB | +2.0 dB |

Picture noise at equal C/N is 5-6 dB lower with three C5s. Simulation only:
no board, goggle or range result.

### Demodulator: the Rescue PLL

One demodulator: a phase-locked loop on the combined angle (FM threshold
extension: it rides through the noise "clicks" that break up a plain
discriminator's picture), its code from the D32-R2 table. On the board
(2026-11-26, one C5 close by) its smoothing looked better than the sharper but
grainier discriminator, and under fading it holds the picture. The
discriminator, Auto (look-ahead selection, `sim/fading/`) and the D3
experiment are gone. `sim/perf_rescue.py`, picture lock with the goggle model,
colour scene (On = the PLL, Off = the old discriminator):

| | Off | PLL |
|---|---|---|
| 1 C5, -2 dB C/N | 0.04 | 0.93 |
| 1 C5, 0 dB | 0.31 | 1.00 |
| 1 C5, 0 dB, fading 300 Hz | 0.46 | 0.76 |
| 3 C5s, -4 dB | 0.38 | 1.00 |
| 3 C5s, -2 dB, fading 300 Hz | 0.72 | 0.97 |

On a strong signal the simulation scores it ~3 dB below the discriminator
(softer detail: 20 dB C/N, one C5, SINAD 9.5 -> 6.9 dB).

## Wiring

FPGA board: [Sipeed Tang Nano 20K](https://link.amazon/B0cnSBh4M) (affiliate link).

![Triversity wiring: Tang Nano 20K with three XIAO ESP32-C5](docs/wiring.png)

| XIAO pad | signal | C5 A | C5 B | C5 C |
|---|---|---|---|---|
| D0 | clock (RX40) | 76 | 72 | 73 |
| D1 | Q sign | 80 | 71 | 74 |
| D2 | Q bit 2 | 56 | 53 | 75 |
| D3 | I sign | 54 | 52 | 85 |
| D4 | I bit 2 | 55 | 18 | 15 |
| D5 | I bit 1 | 86 | 19 | 16 |
| D6 | Q bit 1 | 79 | 20 | 17 |
| D10 | channel link (UART RX) | 51 | 51 | 51 |
| MTDO, MTCK (back) | Q0, I0, internal only, not connected | - | - | - |

Buttons, C5 A only, on its free side pads (each to GND, internal pull-up):

| pad | GPIO | button |
|---|---|---|
| D9 | 9 | Up |
| D8 | 8 | Select |
| D7 | 12 | Down |

The XIAO's own B (BOOT) button still flashes as usual and can act as Select.
On the Tang: S1 Down, S2 Select (see Menu).
C5 A forwards a press in-band in its IQ stream; the FPGA drops C5 A from the
combination for those few microseconds (B and C cover it) and handles the menu.

Numbers are Tang Nano 20K pins; the 40-pin LCD keeps its own pins.

- C5 C sits on the underside of the carrier, so its row runs D0..D6 like A and B.
- Pin 51 is the onboard amplifier enable: the channel link is sent inverted
  (idle low), which keeps the amplifier off.
- 5V and GND: one input (+ / -), GND from the Tang pin next to 5V to every C5.
- 33-47 ohm series resistor on every IQ line, close to the XIAO.
- Avoid GPIO11 (D6) for timing-critical bits; only Q bit 1 uses it.

## Repository

```
c5/            C5 firmware (ESP-IDF), one image for C5 A, B and C
  main/        receiver, gain, calibration, AFC, FPGA link and markers
  test/        host tests
fpga/          FPGA design for the Tang Nano 20K
  rtl/rx/      capture alignment, markers, IQ fusion, discriminator
  rtl/video/   sync, line buffer, LCD output
  rtl/ui/      menu and OSD (glyphs and pages generated)
  rtl/io/      link to the C5s, DVR
  boards/      pin constraints
  gen/         generators: OSD look (gen_osd.py), combiner tables
  model/       Python models of the combiner
  sim/         testbenches and their runners
  build.sh     bitstream (open-source Gowin flow)
tools/         PC tools: DVR file and video, the Pages site
web/           web flasher
docs/          images
```

Two firmware chains, two CI workflows: `c5.yml` (host tests, ESP-IDF build)
and `fpga.yml` (all testbenches, bitstream); `release.yml` publishes both,
`pages.yml` deploys the web flasher.

## C5 firmware

`c5/` is a stripped C5VRX-5 receiver for this job: the same image runs on
all three C5s (ESP-IDF v6.0.2, `idf.py set-target esp32c5 build`; CI builds it
and runs the host tests in `c5/test/run_tests.sh`).

Kept from C5VRX, unchanged in behaviour: RF front end and PHY baseline (11p
helper, digital filter mode 12), Direct Gain with LEVEL AGC (and ULTRA, RSSI)
and LEVEL TOP, C/N-AUTO noise maps, DC tables, base map and live DC servo, LOW
DC, sampling-phase alignment at boot, manual filter/DC calibration (F, B),
AFC with PAL/NTSC detection, VTX profiles, flight log and field diagnostics.

Removed: the BitScrambler decoders and their tables, PARLIO TX and the DAC,
output level and AUTO OUTPUT, the on-screen menu, splash and BOOT-button UI,
the channel scanner and the bench labs. The FPGA demodulates, draws the menu
and scans.

New:

- PARLIO RX clock exported on D0; IQ pads as in the wiring table.
- FPGA link on D10 (`c5/main/fpga_link.h`): channel, gain model, AFC and
  calibration requests from the FPGA's menu.
- In-band markers on the IQ pads: button presses and once a second the gain
  row, C/N, flags (AFC lock, video, busy, DC fault, lane, PAL), channel and
  signal strength, for the FPGA's OSD.

- IQ LED: the Q sign bit is also copied onto the XIAO's own user LED. Half lit =
  IQ flowing; fully on or off = IQ stopped. Console `L` turns it off (80 MHz
  edges next to the antenna: switch it off for a noise comparison).

USB console: `T` status, `h` keys, `L` IQ LED, `` ` `` reboot to download.

## FPGA

`fpga/build.sh` builds the bitstream (Yosys, nextpnr-himbaechel, Apicula);
`openFPGALoader -b tangnano20k -f fpga/build/triversity.fs` flashes it.

### LCD IQ debug

Build the headless buffered LCD image with `LCD_IQ_DEBUG=1 fpga/build.sh`.
The result is `fpga/build/triversity_lcd_iq_debug.fs`. It shows camera video
on the LCD and uses the Tang Nano's onboard USB UART at 1,000,000 baud,
8N1. The C5s use their stored RF settings. USB commands change the displayed
FPGA source and noise filter or request captures.

```sh
openFPGALoader -b tangnano20k -m fpga/build/triversity_lcd_iq_debug.fs
python fpga/sim/lcd_iq_debug.py --port COM18 --seconds 20 --output bench.bin
python fpga/sim/lcd_iq_debug.py --input bench.bin --lines lines.csv --iq samples.npz
```

Replace `COM18` with the Tang Nano's USB serial port. The reader needs NumPy
and pyserial for live USB capture. For a requested capture with only receiver
B on the LCD, use `--source b --trigger manual --capture` with `--port`.
The other source settings are `mix`, `a` and `c`. Both other IQ inputs
continue to be recorded in single-receiver mode. `--filter on|off` controls
the FPGA noise filter. `--trigger events|periodic|manual` controls automatic
capture. Event mode also takes periodic snapshots. The SRAM load is temporary.

Each snapshot contains 4,096 consecutive 40 MS/s samples, starting 2,048
samples before the trigger. Each row has the aligned 3-bit I and 3-bit Q
from A, B and C with marker validity, followed by the demodulator code and
its selected source. The raw IQ is tapped at the combiner inputs. The
demodulator code has the video pipeline's own delay. The capture also
contains the latest 32 line observations, including burst amplitude and
phase, porch noise, muted colour, H/V lock, receiver gains, mix weights,
and the buffered LCD's concealment and pending-write state. The snapshot
header includes C5 flags, C/N, channel, gain policy and marker age, FPGA
quality scores, input-edge selection, alignment, V-sync error and
events missed while a capture was pending.
Per-line gain values are the most recent in-band C5 markers. Gain writes
between markers are not observable through the FPGA link.

A separate USB heartbeat shows which C5 sample clocks are present even
when A's clock stops and there is no new aligned IQ. Packets have the
signature `A5 5A 44 31`, type, little-endian payload length and a CRC-16
over the type, length and payload. The reader can replay the raw stream
and export the line history and packed IQ samples. IQ timestamps count
A sample-clock cycles modulo 2³².

### Video pipeline

- IQ path on C5 A's 40 MHz clock: capture of the three C5s, alignment of B and
  C to A, marker detection (a C5 sending a marker is left out for those
  samples), pre-detection MRC and the Rescue PLL
  (`rtl/rx/mrc3_core.v`, bit-exact with `model/mrc3_model.py`).
- Video: sync slicer on a low-passed luma (locks down to 0 dB C/N; on the
  plain luma it needed 14 dB: FM clicks cut the sync pulses and pulled the
  pre-lock slicer below the sync tip) with H/V flywheel, PAL/NTSC detection, automatic black
  and white levels, colour (`rtl/video/chroma.v`, bit-exact with
  `model/chroma_model.py`), 800 RGB565 pixels a line into a line buffer.
- LCD, menu and link on a 33.75 MHz PLL clock from the Tang's crystal: every
  video line shown twice (480 lines, genlocked, no frame buffer). OSD: 66 x 20
  cells of 12 x 24 pixels, anti-aliased glyphs, panels that dim the video.
- HQ DVR (in the default build): every field as a
  baseline JPEG, 720x240 (NTSC) or 720x288 (PAL), colour 4:2:0, 59.94 / 50
  fields a second; the PC weaves pairs into 720x480 / 720x576 frames.
  `rtl/io/jpeg_enc.v` (DCT, quantiser, Huffman coder; byte for byte the same
  as `model/jpeg_model.py`) gets 16-line strips from `rtl/io/dvr_hq.v`;
  `rtl/io/sd_ring.v` writes the records to `TRIDVR.BIN` on the TF card
  (SPI mode at 20 MHz; found by its header sector, written as a ring: the
  oldest part is overwritten). The quality follows the field sizes (8 steps,
  JPEG quality 30 to 90) to about 1.5 MB/s, 88 MB a minute, what SPI mode
  keeps up with; a field that would not fit (slow card) is dropped whole.
  The fields wait in the SDRAM (`rtl/io/sdram.v`, the GW2AR's 2M x 32 part)
  in 8 x 8 block order, so the encoder reads a block as one burst and may
  lag up to three fields behind the camera.
- Grey DVR (`rtl/io/dvr.v`, `DVR=1 fpga/build.sh`, kept for reference: with the
  colour decoder and the menu it does not place): 400x240 in 16 grey levels at 30 fps.
- Fit (LCD): 84 % LUT4, 45 of 46 BSRAM, 21 MULT18 + 35 MULT9; 62 MHz on the
  40 MHz IQ clock, 48 MHz on the LCD clock (33.75 needed). HDMI: 85 % LUT4,
  59 MHz IQ clock, 48 MHz pixel clock (27 needed); at 85 % only some seeds
  place (`build.sh` tries a list in turn, `fpga/tools/fit.py` searches in parallel). The DSP blocks are kept at or below
  38.5 MULT18 equivalents (MULT18 + MULT9 / 2): above that nextpnr's placer
  does not finish. `fpga/tools/fit.py` shows the resources per module.

HQ DVR on the PC:

```
fpga/build.sh                                    # the bitstream (or triversity_lcd_dvr.fs from a release)
python tools/make_dvr_file.py /media/TF          # once, on a freshly formatted FAT32 card
python tools/hqdvr_to_mp4.py /media/TF/TRIDVR.BIN rec.mp4          # 720x480 at 29.97 fps (PAL 720x576, 25)
python tools/hqdvr_to_mp4.py /media/TF/TRIDVR.BIN rec.mp4 --bob    # every field, 59.94 / 50 fps
python tools/trilog.py /media/TF/TRIDVR.BIN log.csv --plot log.png # the link log (Record On or Log)
```

A recorded field as `hqdvr_to_mp4.py --bob` shows it: the JPEG exactly as the
RTL wrote it to the simulated card (the colour test scene through the receive
chain at 13 dB C/N, quality 60), line doubled to 720x480:

![HQ DVR field](docs/hqdvr_frame.png)

The HQ build's screen while recording:

![HQ DVR live view](docs/osd_hq_rec.png)

HDMI (`HDMI=1 [NODVR=1] fpga/build.sh` -> `triversity_hdmi.fs`; HDMI and HDMI-DVR): the LCD's pins 33-40
carry the TMDS pairs (emulated LVDS, LVCMOS33D), so one bitstream drives one
of the two. 720x480p59.94 (NTSC) or 720x576p50 (PAL, all 288 lines a field)
at 27 MHz, exactly twice the analog line rate: the same genlocked line
doubling as the LCD, no frame buffer. The display samples 720 pixels a line,
the DVR records the same pixels; the OSD is the LCD's grid cropped to
columns 3..62 (`run_osd_tb.py --hdmi` checks it pixel for pixel, the TMDS
encoder `run_tmds_tb.py`).

Buffered LCD (`NODVR=1 LCDBUF=1 fpga/build.sh`, the **LCD** build, `triversity_lcd.fs`;
without the HQ DVR): the panel runs on fixed timing from the crystal (every line
1072 / 1080 clocks) and reads each source line from the SDRAM field buffer
(`fbuf.v`, 400 words a line), one frame a field, about 3 ms behind the camera
(`LAG_W` in `lcd_out.v`). The panel never sees a line or frame shaped by the
source, so a lock, a dropout or a field-length change cannot shift the picture
or the OSD; while the frame lock settles it shows the last complete field.
`run_lcdbuf_tb.py` checks it from the source to the panel.

HDMI at 90 Hz (`HDMI90=1 fpga/build.sh` -> `triversity_hdmi90.fs`, the **HDMI90** build, for screens
that need 90 Hz; without the HQ DVR): the output free-runs from the crystal at
48.6 MHz, 720x480 at 89.88 Hz (NTSC, 1030 x 525) or 720x576 at 90.00 Hz (PAL,
864 x 625), and shows the newest complete field from a three-slot field buffer
in the SDRAM (`rtl/video/fbuf.v`), each line twice. The fields are shown once
or twice in turn (59.94 / 50 Hz into 90 Hz), never two in one frame; the
buffer adds up to a field and a frame of delay. `run_hdmi90_tb.py [--pal]`
checks it from the source to the pixels.

Simulation (`fpga/sim/`): `run_tb3.py` (combiner, bit-exact), `run_marker_tb.py`,
`run_link_tx_tb.py`, `run_chroma_tb.py` (colour, bit-exact),
`run_dvr_tb.py` (SD card model with a FAT32 image, fast and slow card), `run_osd_tb.py` (OSD pixel for pixel against `gen/gen_osd.py`; `--hq` the HQ build's screen),
`run_align_tb.py` (the shared B/C alignment against two separate engines on FM-modulated video),
`run_jpeg_tb.py` (JPEG encoder byte for byte against `model/jpeg_model.py`; NTSC, PAL, stalled output),
`run_dvr_hq_tb.py` (HQ DVR to the SD card model, every record byte-exact, read back with `tools/hqdvr_to_mp4.py`; `--log` with the link log, read back with `tools/trilog.py`),
`run_ans_tb.py` (Noise filter, bit-exact), `perf_vrx.py` (picture performance: one C5 against three per scenario, the Noise filter), `perf_rescue.py` (the PLL against the old discriminator; `run_tb3.py` checks the PLL bit-exact),
`run_aspect_tb.py` (CGMS-A / WSS through the receive chain),
`run_hdmi90_tb.py` (the 90 Hz HDMI output: field buffer, SDRAM and output, every pixel, NTSC and PAL),
`run_video_tb.py` (test picture through the whole chain; needs C5VRX's
`research/` next to this repo or in `$C5VRX_RESEARCH`).

![Simulated LCD output](docs/fpga_video_sim.png)

## Open questions for the first prototype

1. IQ pad timing at the FPGA (the modem bus runs at ~80 MS/s, sampled at 40).
2. Frequency offset between the three C5s before AFC lock.
3. Self-noise: C5 noise floor with the FPGA and LCD on and off.
4. C5 boot with the FPGA powered (D2/D3 are strapping pins).

## Credits

Triversity is part of [C5VRX](https://github.com/Twotoz/C5VRX) by Twotoz and
the C5VRX contributors. The combiner (Tripleversity in C5VRX), its models and
the receiver research come from C5VRX (`hardware_experiments/tang9k_dual`,
`hardware_experiments/tripleversity` and the D32-R2 decoder). The C5 firmware
in `c5/` is C5VRX-5 `main/`, `CMakeLists.txt`, `sdkconfig.defaults` and
`partitions.csv` at commit `f3d172f` (C5VRX main `8b60fef` plus the
`claude/tang-9k-c5-5bit-iq-hmes6d` branch), stripped for this job, with its
host tests from C5VRX `test/`; each changed file's header says what changed.
Visit the [C5VRX website](https://twotoz.github.io/C5VRX/) for the project and
its Discord invite. GPL-3.0-only (`LICENSE`).

OSD font: JetBrains Mono (SIL Open Font License 1.1). Board photos: Sipeed
(Tang Nano 20K) and Seeed Studio (XIAO ESP32-C5).
