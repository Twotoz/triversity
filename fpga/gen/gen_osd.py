"""Triversity: the OSD's look, generated for the FPGA (rtl/ui/osd_font.vh,
rtl/ui/osd_pages.vh), and the reference renderer the RTL is checked against.

Grid: 66 x 20 cells of 12 x 24 pixels on the 800 x 480 LCD (4 px margin left
and right). Every cell is a glyph with 2-bit coverage (anti-aliased), a
foreground colour and a background:

  background  0 video, 1 panel (dimmed video), 2 bar (panel; the accent bar
              when its row is selected, dark while it is being edited),
              3 dark
  foreground  0 white, 1 grey, 2 accent, 3 red, 4 green, 5 amber, 6 dark,
              7 panel (rounded panel corners and pill caps over video)

Glyphs: ASCII from JetBrains Mono SemiBold (SIL OFL 1.1, JetBrains) at 20 px,
and drawn symbols in codes 1..31 (pill caps, panel corners, divider, dot,
chevrons, arrows, signal bars, level segments, check).

Aspect: hmaps() writes rtl/video/hmap.vh, the LCD column mapping per mode.

Pages (template words, 18 bits: bg[17:16] fg[15:13] field[12:7] char[6:0]):
0 live view, 1 menu, 2 receivers, 3 settings. Field cells are filled in live
by rtl/ui/menu.v; fill() below is the reference for that logic.

    python fpga/gen/gen_osd.py      writes rtl/ui/osd_font.vh and osd_pages.vh
"""
import os
import re
import sys
from itertools import chain
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
RTL = HERE.parent / 'rtl' / 'ui'
COLS, ROWS, CW, CH, X0 = 66, 20, 12, 24, 4
FONT = os.environ.get('TRI_OSD_FONT', '/usr/share/fonts/truetype/jetbrains-mono/JetBrainsMono-SemiBold.ttf')   # fonts-jetbrains-mono 2.304

# colours (8-bit RGB); 7 is the panel, computed from the video
PAL = [(240, 242, 245), (153, 176, 201), (28, 103, 186), (255, 69, 58), (48, 209, 88), (255, 176, 32), (8, 19, 34)]
DARK = PAL[6]
FOLDER_BLUE = (37, 73, 117)
NAV_SURFACE = (20, 45, 73)
PANE_SURFACE = (13, 31, 53)
WHITE, GREY, ACCENT, RED, GREEN, AMBER, DARKFG, PANEL = range(8)
BG_VIDEO, BG_PANEL, BG_BAR, BG_DARK, BG_FOLDER, BG_FOLDER_CAP, BG_NAV_SURFACE, BG_PANE_SURFACE = range(8)

# symbol codes
CAP_L, CAP_R, C_TL, C_TR, C_BL, C_BR, DIV, DOT, CHEV_L, CHEV_R, ARR_U, ARR_D = range(1, 13)
BARS0 = 13                                   # 13..17: signal 0..4 bars
SEG_ON, SEG_OFF, MIDDOT, CHECK = range(18, 22)
LOGO0, LOGO_N, LOGO_BLUE = 22, 10, 4   # 22..31: the C5VRX logo, 10 cells (C5 in 0..3)
LOGO = HERE.parent.parent / 'docs' / 'c5vrx_logo.png'

FREQS = [5658, 5695, 5732, 5769, 5806, 5843, 5880, 5917, 5865, 5845, 5825, 5805, 5785, 5765, 5745, 5725,
         5733, 5752, 5771, 5790, 5809, 5828, 5847, 5866, 5705, 5685, 5665, 5645, 5885, 5905, 5925, 5945,
         5740, 5760, 5780, 5800, 5820, 5840, 5860, 5880, 5362, 5399, 5436, 5473, 5510, 5547, 5584, 5621]
BANDS = 'RABEFL'

FIELDS = ['', 'CAPL', 'CAPR', 'LIVECH', 'REC', 'NOSIG', 'RXBAR', 'VSTD', 'CHVAL', 'SCANV', 'RECV', 'RXCNT',
          'RXROW', 'GAINV', 'AFCV', 'BRIGHTV', 'CALV', 'EDL', 'EDR', 'MODEV', 'ASPV', 'LOGOV', 'LOGO',
          'KLOCKV', 'ASYNCV', 'NFILTV', 'HZ90V',
          'BOOTBLD', 'BOOTVER', 'BOOTRX', 'BOOTSD', 'NATIVEV', 'QUICK_TITLE', 'QUICK_VALUE', 'ROW_L', 'ROW_R']
FID = {n: i for i, n in enumerate(FIELDS)}

# menu geometry
S0, S1 = 3, 16             # fixed navigation column
P0, P1 = 18, 60            # panel columns (inclusive)
SHELL_RIGHT = 62
TOP, BOT = 3, 16           # panel rows (inclusive)
CHROME_ROWS = (1, 18)
PANE_TOP, PANE_BOTTOM = 4, 14
ITEM0 = 7                  # first item row
MAIN_ITEMS = [('Channel', 'CHVAL'), ('Mode', 'MODEV'), ('Scan', 'SCANV'), ('Record', 'RECV'), ('Receivers', 'RXCNT'),
              ('Signal', None), ('Settings', None), ('Exit', None)]
SIG_ITEMS = [('Keep lock', 'KLOCKV'), ('Adaptive sync', 'ASYNCV'), ('Noise filter', 'NFILTV'),
             ('Native AGC (EXP)', 'NATIVEV'), ('Back', None)]
SET_ITEMS = [('Direct Gain', 'GAINV'), ('AFC', 'AFCV'), ('Aspect', 'ASPV'), ('Logo', 'LOGOV'), ('Brightness', 'BRIGHTV'),
             ('Calibrate', 'CALV'), ('Back', None)]
# The 90 Hz HDMI build shows its output mode in place of LCD brightness.
SET_ITEMS_H90 = [(('90 Hz', 'HZ90V') if v == 'BRIGHTV' else (l, v)) for l, v in SET_ITEMS]
W_VAL = dict(NFILTV=3, KLOCKV=3, ASYNCV=3, NATIVEV=5, ASPV=9, LOGOV=3, MODEV=10, CHVAL=9, SCANV=11, RECV=9, RXCNT=3, GAINV=5, AFCV=3, BRIGHTV=8, CALV=6, HZ90V=8)
N_ITEMS = [0, 8, 1, 7, 6]  # selectable rows per page (receivers: Back only, row ITEM0 + 4); 4 = Signal


def glyphs_vh():
    """The glyphs as committed in rtl/ui/osd_font.vh (what the RTL draws): the
    testbench uses these, so another version of the font cannot differ."""
    g = [[[0] * CW for _ in range(CH)] for _ in range(128)]
    for m in re.finditer(r"font\[(\d+)\] = 24'h([0-9a-f]+);", (RTL / 'osd_font.vh').read_text()):
        a, v = int(m.group(1)), int(m.group(2), 16)
        code, y = a // 32, a % 32
        if y < CH:
            g[code][y] = [(v >> (2 * x)) & 3 for x in range(CW)]
    return g


# 7-segment glyphs (the TRI_TRIDVR build: no font ROM; rtl/video/lcd_out.v seg_row
# draws them with logic). Segments gfedcba, rectangles x0, x1, y0, y1 inclusive.
SEG_RECT = [(3, 8, 3, 4), (8, 9, 3, 12), (8, 9, 11, 20), (3, 8, 19, 20), (2, 3, 11, 20), (2, 3, 3, 12), (3, 8, 11, 12)]
SEG_MASK = {**{ord(str(d)): m for d, m in enumerate([0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F])},
            ord('A'): 0x77, ord('a'): 0x77, ord('B'): 0x7C, ord('b'): 0x7C, ord('C'): 0x39, ord('c'): 0x58,
            ord('D'): 0x5E, ord('d'): 0x5E, ord('E'): 0x79, ord('e'): 0x79, ord('F'): 0x71, ord('f'): 0x71,
            ord('G'): 0x3D, ord('g'): 0x3D, ord('I'): 0x30, ord('i'): 0x30, ord('L'): 0x38, ord('l'): 0x38,
            ord('N'): 0x37, ord('n'): 0x54, ord('O'): 0x3F, ord('o'): 0x5C, ord('R'): 0x50, ord('r'): 0x50,
            ord('S'): 0x6D, ord('s'): 0x6D, ord('-'): 0x40}


def seg_glyphs():
    """The TRI_TRIDVR build's glyphs (coverage 0 / 1 / 3), as lcd_out.v seg_row."""
    g = [[[0] * CW for _ in range(CH)] for _ in range(128)]
    for code in range(128):
        for y in range(CH):
            for x in range(CW):
                c = 0
                m = SEG_MASK.get(code, 0)
                if any(m >> k & 1 and x0 <= x <= x1 and y0 <= y <= y1 for k, (x0, x1, y0, y1) in enumerate(SEG_RECT)):
                    c = 3
                elif code == DOT:
                    c = 3 if (2 * x - 11) ** 2 + (2 * y - 23) ** 2 <= 80 else 0
                elif code == MIDDOT:
                    c = 3 if 5 <= x <= 6 and 11 <= y <= 12 else 0
                elif code == ord(':'):
                    c = 3 if 5 <= x <= 6 and (7 <= y <= 8 or 15 <= y <= 16) else 0
                elif BARS0 <= code <= BARS0 + 4:
                    k = (x - 1) // 3
                    if x >= 1 and (x - 1) % 3 < 2 and k < 4 and y <= 20 and y >= 21 - 4 * (k + 1):
                        c = 3 if k < code - BARS0 else 1
                elif code in (CAP_L, CAP_R):
                    cx = 24 if code == CAP_L else 0
                    c = 3 if (2 * x + 1 - cx) ** 2 + (2 * y + 1 - 24) ** 2 <= 529 else 0
                g[code][y][x] = c
    return g


def emit_seg():
    """rtl/video/osd_seg.vh: seg_row() for lcd_out.v (TRI_TRIDVR) as tables:
    segments by row range, the round glyphs by row."""
    g = seg_glyphs()
    L = ['// Generated by fpga/gen/gen_osd.py (seg_glyphs); do not edit.',
         'function [6:0] segm; input [6:0] c;', '    case (c)']
    for code, m in sorted(SEG_MASK.items()):
        L.append(f"        7'd{code}: segm = 7'h{m:02x};")
    L += ["        default: segm = 7'h00;", '    endcase', 'endfunction',
          'function [23:0] seg_row; input [6:0] c; input [4:0] y;', '    reg [6:0] m; reg [11:0] on;', '    begin',
          '        m = segm(c); on = 12\'d0;']
    for k, (x0, x1, y0, y1) in enumerate(SEG_RECT):
        xm = sum(1 << x for x in range(x0, x1 + 1))
        L.append(f"        if (m[{k}] && y >= 5'd{y0} && y <= 5'd{y1}) on = on | 12'h{xm:03x};")
    L.append('        seg_row = {on[11], on[11], on[10], on[10], on[9], on[9], on[8], on[8], on[7], on[7], on[6], on[6],')
    L.append('                   on[5], on[5], on[4], on[4], on[3], on[3], on[2], on[2], on[1], on[1], on[0], on[0]};')
    L.append('        case (c)')
    for code in [DOT, MIDDOT, ord(':'), CAP_L, CAP_R] + list(range(BARS0, BARS0 + 5)):
        L.append(f"            7'd{code}: case (y)")
        for y in range(CH):
            v = sum(g[code][y][x] << (2 * x) for x in range(CW))
            if v:
                L.append(f"                5'd{y}: seg_row = 24'h{v:06x};")
        L.append("                default: seg_row = 24'h000000;")
        L.append('            endcase')
    L += ['            default: ;', '        endcase', '    end', 'endfunction']
    (RTL.parent / 'video' / 'osd_seg.vh').write_text('\n'.join(L) + '\n')


def logo_tiles():
    """The C5VRX logo (docs/c5vrx_logo.png, alpha) 116 px wide in 10 cells."""
    im = Image.open(LOGO).convert('RGBA')
    im = im.crop(im.getchannel('A').point(lambda a: 255 if a > 128 else 0).getbbox())
    h = round(im.height * 116 / im.width)
    a = im.getchannel('A').resize((116, h), Image.LANCZOS)
    canvas = Image.new('L', (CW * LOGO_N, CH), 0)
    canvas.paste(a, (0, (CH - h) // 2))
    return [canvas.crop((k * CW, 0, (k + 1) * CW, CH)) for k in range(LOGO_N)]


def glyphs():
    """128 glyphs, 24 rows x 12 columns of 2-bit coverage."""
    f = ImageFont.truetype(FONT, 20)
    S = 4
    out = []
    tiles = logo_tiles()
    for code in range(128):
        if LOGO0 <= code < LOGO0 + LOGO_N:
            img = tiles[code - LOGO0]
        elif 32 <= code < 127:
            img = Image.new('L', (CW, CH), 0)
            ImageDraw.Draw(img).text((0, -2), chr(code), font=f, fill=255)
        else:
            W, H = CW * S, CH * S
            big = Image.new('L', (W, H), 0)
            d = ImageDraw.Draw(big)
            r = 10 * S
            if code == CAP_L:
                d.ellipse((0, 0, 2 * W, H - 1), fill=255)
            elif code == CAP_R:
                d.ellipse((-W, 0, W - 1, H - 1), fill=255)
            elif code in (C_TL, C_TR, C_BL, C_BR):
                d.rectangle((0, 0, W, H), fill=255)
                cx = 0 if code in (C_TL, C_BL) else W - 2 * r
                cy = 0 if code in (C_TL, C_TR) else H - 2 * r
                corner = Image.new('L', (W, H), 0)
                cd = ImageDraw.Draw(corner)
                qx = 0 if code in (C_TL, C_BL) else W - r
                qy = 0 if code in (C_TL, C_TR) else H - r
                cd.rectangle((qx, qy, qx + r - 1, qy + r - 1), fill=255)
                cd.ellipse((cx, cy, cx + 2 * r - 1, cy + 2 * r - 1), fill=0)
                big = Image.composite(Image.new('L', (W, H), 0), big, corner)
            elif code == DIV:
                d.rectangle((0, H // 2 - S // 2, W, H // 2 + S // 2 - 1), fill=255)
            elif code == DOT:
                d.ellipse((W / 2 - 4.5 * S, H / 2 - 4.5 * S, W / 2 + 4.5 * S, H / 2 + 4.5 * S), fill=255)
            elif code in (CHEV_L, CHEV_R):
                a, b = (7.5 * S, 3.5 * S) if code == CHEV_L else (4.5 * S, 8.5 * S)
                d.line([(a, H / 2 - 5 * S), (b, H / 2), (a, H / 2 + 5 * S)], fill=255, width=int(2.2 * S), joint='curve')
            elif code in (ARR_U, ARR_D):
                y0, y1 = (H / 2 + 3.5 * S, H / 2 - 3.5 * S) if code == ARR_U else (H / 2 - 3.5 * S, H / 2 + 3.5 * S)
                d.polygon([(2 * S, y0), (10 * S, y0), (6 * S, y1)], fill=255)
            elif BARS0 <= code <= BARS0 + 4:
                n = code - BARS0
                for k in range(4):
                    x, h = (1 + 3 * k) * S, (4 + 3 * k) * S
                    d.rectangle((x, H / 2 + 7 * S - h, x + 2 * S - 1, H / 2 + 7 * S - 1), fill=255 if k < n else 80)
            elif code in (SEG_ON, SEG_OFF):
                d.rounded_rectangle((1 * S, H / 2 - 5 * S, 10 * S, H / 2 + 5 * S), radius=2 * S, fill=255 if code == SEG_ON else 80)
            elif code == MIDDOT:
                d.ellipse((W / 2 - 1.6 * S, H / 2 - 1.6 * S, W / 2 + 1.6 * S, H / 2 + 1.6 * S), fill=255)
            elif code == CHECK:
                d.line([(2 * S, H / 2), (5 * S, H / 2 + 3.5 * S), (10.5 * S, H / 2 - 4.5 * S)], fill=255, width=int(2.2 * S), joint='curve')
            img = big.resize((CW, CH), Image.LANCZOS)
        px = img.load()
        out.append([[min(3, (px[x, y] + 42) // 85) for x in range(CW)] for y in range(CH)])
    return out


class Page:
    def __init__(self):
        self.t = [[0] * COLS for _ in range(ROWS)]

    @staticmethod
    def word(bg, fg, field, ch):
        return bg << 16 | fg << 13 | field << 7 | ch

    def put(self, r, c, s, fg=WHITE, bg=BG_PANEL):
        for k, ch in enumerate(s):
            self.t[r][c + k] = self.word(bg, fg, 0, ch if isinstance(ch, int) else ord(ch))

    def field(self, r, c, name, w, fg=WHITE, bg=BG_PANEL):
        for k in range(w):
            self.t[r][c + k] = self.word(bg, fg, FID[name], k)

    def panel(self, r0, r1, c0, c1):
        for r in range(r0, r1 + 1):
            for c in range(c0, c1 + 1):
                self.t[r][c] = self.word(BG_DARK, WHITE, 0, 32)

    def bar(self, r, c0, c1, bg_caps):
        self.field(r, c0, 'CAPL', 1, bg=bg_caps)
        self.field(r, c1, 'CAPR', 1, bg=bg_caps)
        for c in range(c0 + 1, c1):
            self.t[r][c] = self.word(BG_BAR, WHITE, 0, 32)

    def item(self, r, label, value, chevron):
        c0, c1 = P0 + 1, P1 - 1
        self.put(r, c0, ' ' * (c1 - c0 + 1), bg=BG_BAR)
        self.field(r, c0, 'ROW_L', 1, fg=ACCENT, bg=BG_DARK)
        self.field(r, c1, 'ROW_R', 1, fg=ACCENT, bg=BG_DARK)
        self.put(r, c0 + 2, label, fg=GREY, bg=BG_BAR)
        if chevron:
            self.put(r, c1 - 1, [CHEV_R], fg=ACCENT, bg=BG_DARK)
        if value:
            width = W_VAL[value]
            vc = c1 - width - 1
            self.field(r, vc, value, width, fg=WHITE, bg=BG_BAR)
            self.field(r, vc - 1, 'EDL', 1, fg=WHITE, bg=BG_BAR)
            self.field(r, c1 - 1, 'EDR', 1, fg=WHITE, bg=BG_BAR)


def surface_corners(left, right):
    return ((TOP, left, C_TL), (TOP, right, C_TR),
            (BOT, left, C_BL), (BOT, right, C_BR))


def navigation_column():
    p = Page()
    p.panel(TOP, BOT, S0, S1)
    for r, c, glyph in surface_corners(S0 + 1, S1):
        p.put(r, c, [glyph], fg=DARKFG, bg=BG_DARK)
    p.put(5, S0 + 2, 'Browse', fg=WHITE, bg=BG_DARK)
    for i, (name, _) in enumerate(MAIN_ITEMS):
        row = ITEM0 + i
        p.put(row, S0 + 1, ' ' * (S1 - S0 - 1), fg=GREY, bg=BG_BAR)
        p.field(row, S0 + 1, 'ROW_L', 1, fg=ACCENT, bg=BG_DARK)
        p.field(row, S1 - 1, 'ROW_R', 1, fg=ACCENT, bg=BG_DARK)
        p.put(row, S0 + 2, name, fg=GREY, bg=BG_BAR)
        if 4 <= i <= 6:
            p.put(row, S1 - 2, [CHEV_R], fg=GREY, bg=BG_BAR)
    return p


def menu_chrome():
    p = Page()
    top, bottom = CHROME_ROWS
    p.panel(top, bottom, S0, SHELL_RIGHT)
    for r, c, glyph in ((top, S0, C_TL), (top, SHELL_RIGHT, C_TR),
                        (bottom, S0, C_BL), (bottom, SHELL_RIGHT, C_BR)):
        p.put(r, c, [glyph], fg=DARKFG, bg=BG_VIDEO)
    # Middle rows are drawn by the page renderer, with a solid shell behind them.
    for r in range(TOP, BOT + 1):
        p.t[r] = [0] * COLS
    for r, c, glyph in surface_corners(P0, P1):
        p.put(r, c, [glyph], fg=DARKFG, bg=BG_DARK)
    logo_start = (S0 + SHELL_RIGHT + 1 - LOGO_N) // 2
    for i in range(LOGO_N):
        p.put(top + 1, logo_start + i, [LOGO0 + i], fg=ACCENT if i < LOGO_BLUE else WHITE, bg=BG_DARK)
    p.field(top + 1, S0 + 2, 'LIVECH', 9, bg=BG_DARK)
    p.field(top + 1, 53, 'VSTD', 8, fg=GREY, bg=BG_DARK)
    p.put(bottom - 1, S0 + 2, [ARR_U, ARR_D] + list(' Move / adjust'), fg=GREY, bg=BG_DARK)
    p.put(bottom - 1, 25, list('Select / hold ') + [ARR_D], fg=WHITE, bg=BG_DARK)
    p.put(bottom - 1, 49, list('Hold ') + [ARR_U] + list(' Back'), fg=GREY, bg=BG_DARK)

    return p


def quick_entry(cursor):
    label, value = MAIN_ITEMS[cursor]
    return label, value


def menu_frame(p, title):
    p.panel(PANE_TOP, PANE_BOTTOM, P0, P1)
    p.put(5, P0 + 3, title, fg=WHITE, bg=BG_DARK)


def pages(h90=False):
    live = Page()                                   # inside columns 3..62: the HDMI build shows those (720 px)
    live.bar(1, 3, 13, BG_VIDEO)                    # channel pill, accent after a change
    live.field(1, 4, 'LIVECH', 9, fg=WHITE, bg=BG_BAR)
    live.field(1, 50, 'REC', 13, fg=WHITE, bg=BG_PANEL)
    live.field(9, 26, 'NOSIG', 13, fg=WHITE, bg=BG_PANEL)
    live.field(18, 3, 'RXBAR', 14, fg=WHITE, bg=BG_PANEL)
    live.field(18, 51, 'LOGO', 12, fg=WHITE, bg=BG_PANEL)

    main = Page()
    main.panel(PANE_TOP, PANE_BOTTOM, P0, P1)
    main.field(5, P0 + 3, 'QUICK_TITLE', 14, fg=WHITE, bg=BG_DARK)
    main.field(7, P0 + 3, 'QUICK_VALUE', 12, fg=WHITE, bg=BG_DARK)

    rx = Page()
    menu_frame(rx, 'Receivers')
    hdr = [32] * 28
    for col, word in ((0, 'RX'), (4, 'Signal'), (12, 'C/N'), (17, 'Gain'), (23, 'State')):
        hdr[col:col + len(word)] = map(ord, word)
    rx.put(ITEM0 - 1, P0 + 2, hdr, fg=GREY, bg=BG_DARK)
    for k in range(3):
        rx.field(ITEM0 + k, P0 + 2, 'RXROW', 28, fg=WHITE, bg=BG_DARK)
    rx.item(ITEM0 + 3, 'Back', None, chevron=False)

    st = Page()
    menu_frame(st, 'Settings')
    for k, (label, val) in enumerate(SET_ITEMS_H90 if h90 else SET_ITEMS):
        st.item(ITEM0 + k, label, val, chevron=False)
    sg = Page()
    menu_frame(sg, 'Signal')
    for k, (label, val) in enumerate(SIG_ITEMS):
        sg.item(ITEM0 + k, label, val, chevron=False)
    return [live, main, rx, st, sg]


# ---- start-up screen (menu.v boot, lcd_out.v logo layer) ---------------------------------
# The Triversity logo (docs/logo.png) at 300 x 79, shown twice as large (600 x 158) at
# x 100, y 60 of the 800 x 480 grid; run-length coded, 9 bits a run: {class, length - 1}
# (classes: background, blue half / full, white half / full; runs of 1..64 pixels, every
# row complete). The RTL colours (RGB565):
BOOT_LX, BOOT_LY, BOOT_W, BOOT_H = 100, 60, 300, 79
BOOT_RGB565 = [0x0842, 0x0b50, 0x0aff, 0x7bf0, 0xef9e]   # bg, blue half, blue, white half, white
BOOT_LOGO = HERE.parent.parent / 'docs' / 'logo.png'


def boot_classes():
    im = Image.open(BOOT_LOGO).convert('RGB').resize((BOOT_W, BOOT_H), Image.LANCZOS)
    out = []
    for y in range(BOOT_H):
        row = []
        for x in range(BOOT_W):
            r, g, b = im.getpixel((x, y))
            cov = min(1.0, max(0.0, (250 - min(r, g, b)) / 200))   # distance from the white page
            q = round(cov * 2)                               # 0, half, full
            row.append(0 if q == 0 else (q if b - r > 60 else 2 + q))
        out.append(row)
    return out


def boot_runs():
    runs = []
    for row in boot_classes():
        x = 0
        while x < BOOT_W:
            n = 1
            while x + n < BOOT_W and row[x + n] == row[x] and n < 64:
                n += 1
            runs.append(row[x] << 6 | (n - 1))
            x += n
    assert len(runs) <= 2048, len(runs)
    return runs


def boot_video():
    """The start-up screen's picture (RGB565 per pixel, 800 x 480) as lcd_out.v draws it."""
    cls = boot_classes()
    out = [[BOOT_RGB565[0]] * 800 for _ in range(480)]
    for y in range(2 * BOOT_H):
        for x in range(2 * BOOT_W):
            c = cls[y // 2][x // 2]
            out[BOOT_LY + y][BOOT_LX + x] = BOOT_RGB565[c]
    return out


def boot_page():
    """Below the logo: the C5s found, then a small table (label left, value right)."""
    p = Page()
    p.field(10, 21, 'BOOTRX', 24, fg=WHITE, bg=BG_VIDEO)
    for r, label in ((12, 'Build'), (13, 'Channel'), (14, 'SD card'), (15, 'Video')):
        p.put(r, 21, label, fg=GREY, bg=BG_VIDEO)
    p.field(12, 28, 'BOOTBLD', 9, fg=WHITE, bg=BG_VIDEO)
    p.field(12, 38, 'BOOTVER', 7, fg=GREY, bg=BG_VIDEO)
    p.field(13, 36, 'LIVECH', 9, fg=WHITE, bg=BG_VIDEO)
    p.field(14, 36, 'BOOTSD', 9, fg=WHITE, bg=BG_VIDEO)
    p.field(15, 37, 'VSTD', 8, fg=WHITE, bg=BG_VIDEO)
    return p


# ---- reference field logic (rtl/ui/menu.v does the same) -----------------------------
def rjust(s, w):
    s = list(s)
    return [32] * (w - len(s)) + [c if isinstance(c, int) else ord(c) for c in s]


def chname(ch):
    return [ord(BANDS[ch // 8]), ord('1') + ch % 8, 32, MIDDOT, 32] + [ord(c) for c in str(FREQS[ch])]


def cn_text(raw):
    """C/N marker code (dB x 10 + 1000) as whole dB, rounded on the magnitude."""
    if raw == 0:
        return '--'
    v = raw - 1000
    db = min(99, ((abs(v) + 5) * 205) >> 11)
    return ('-' if v < 0 and db else '') + str(db)


def field_cells(name, w, st, row, sel, edit):
    """[(char, fg or None, bg or None)] for a field; None keeps the template value."""
    K = lambda chars, fg=None, bg=None: [(c if isinstance(c, int) else ord(c), fg, bg) for c in chars]
    hide = [(0, None, BG_VIDEO)] * w
    if name in ('CAPL', 'CAPR'):
        g = CAP_L if name == 'CAPL' else CAP_R
        if edit:
            return [(g, DARKFG, None)]
        return [(g, ACCENT if sel else PANEL, None)]
    if name in ('ROW_L', 'ROW_R'):
        glyph = CAP_L if name == 'ROW_L' else CAP_R
        return [(glyph if sel else 32, None, None)]
    if name in ('EDL', 'EDR'):
        return [(CHEV_L if name == 'EDL' else CHEV_R, None, None)] if edit else [(32, None, None)]
    if name in ('LIVECH', 'CHVAL'):
        return K(chname(st['channel']))
    if name == 'VSTD':
        return K(rjust('No video' if not st['locked'] else 'PAL' if st['pal'] else 'NTSC', w))
    if name == 'SCANV':
        if not st['scanning']:
            return K([32] * w)
        n = st['scan_ch'] + 1
        segs = [SEG_ON if n > 48 * k / 5 else SEG_OFF for k in range(5)]
        return K(segs + [32] + rjust(f'{n}/48', 5))
    if name == 'RECV':
        s = st['dvr_state']
        if not st.get('has_dvr', True):
            return K(rjust('No DVR', w))
        if not st['dvr']:
            if st.get('lg'):
                return K(rjust(['No card', 'Log', 'Log', 'Card err'][s], w), fg=RED if s == 3 else None)
            return K(rjust('Off', w))
        if s == 2:
            t = st['rec_s']
            v = K(rjust([DOT, 32] + list(f'{t // 60}:{t % 60:02d}'), w))
            return [(c, RED if c == DOT else f, b) for c, f, b in v]
        return K(rjust(['No card', 'Ready', '', 'Card err'][s], w), fg=RED if s == 3 else None)
    if name == 'ASPV':
        a = st['aspect']
        return K(rjust(['4:3', '16:9', 'Stretch', 'Auto 16:9' if st['wide'] else 'Auto 4:3'][a], w))
    if name == 'LOGOV':
        return K(rjust('On' if st['logo'] else 'Off', w))
    if name == 'LOGO':
        if not st['logo']:
            return hide
        return [(CAP_L, PANEL, BG_VIDEO)] + [(LOGO0 + k, ACCENT if k < LOGO_BLUE else WHITE, None) for k in range(LOGO_N)] + \
            [(CAP_R, PANEL, BG_VIDEO)]
    if name == 'MODEV':
        return K(rjust(['Single', 'Diversity', 'Triversity'][st['mode']], w))
    if name == 'RXCNT':
        n = sum(a < 3000 for a in st['age'])
        return K(f'{n}/3')
    if name == 'GAINV':
        return K(rjust(['Level', 'Ultra', 'RSSI'][st['gain_model']], w))
    if name == 'AFCV':
        return K(rjust('On' if st['afc'] else 'Off', w))
    if name == 'BOOTBLD':
        return K(rjust(st.get('build', 'LCD'), w))
    if name == 'BOOTVER':
        return K(st.get('version', '0000000'))
    if name == 'BOOTRX':
        out = []
        for k in range(3):                               # green: works; red: faulty, or silent after 1 s
            heard = st['age'][k] < 3000
            ok = heard and not st['flags'][k] & 8
            col = GREEN if ok else RED if heard or st.get('boot_ms', 0) >= 1000 else GREY
            out += K('C5 ' + 'ABC'[k] + ' ') + [(DOT, col, None)] + (K('   ') if k < 2 else [])
        return out
    if name == 'BOOTSD':
        if not st.get('has_dvr', True):
            return K(rjust('No DVR', w))
        return K(rjust(['No card', 'Ready', 'Ready', 'Card err'][st['dvr_state']], w))
    if name == 'HZ90V':
        return K(rjust(['Free', 'Camera', 'Smooth'][st.get('hz90', 0)], w))
    if name == 'NATIVEV':
        return K(rjust('On' if st.get('native_agc', False) else 'Off', w - 1)) + K('?' if st.get('native_pending') else ' ', fg=AMBER)
    if name in ('KLOCKV', 'ASYNCV', 'NFILTV'):
        key = dict(KLOCKV='klock', ASYNCV='async', NFILTV='nfilt')[name]
        return K(rjust('On' if st.get(key, False) else 'Off', w))
    if name == 'BRIGHTV':
        return K([SEG_ON if k <= st['bright'] else SEG_OFF for k in range(8)], fg=WHITE if sel or edit else None)
    if name == 'CALV':
        return K(rjust('Sent', w - 1) + [CHECK], fg=GREEN) if st['cal_ms'] else K([32] * w)
    if name == 'REC':
        if st.get('hq') and st['dvr'] and st['dvr_state'] in (0, 3):     # hq_ui.v: why it does not record
            body = [(CAP_L, PANEL, BG_VIDEO), (DOT, RED, None), (32, None, None)] + K('Card err' if st['dvr_state'] == 3 else 'No card ')
            return body + [(32, None, None)] + [(CAP_R, PANEL, BG_VIDEO)]
        if not (st['dvr'] and st['dvr_state'] == 2):
            return hide
        t = st['rec_s']
        body = [(CAP_L, PANEL, BG_VIDEO), (DOT, RED, None), (32, None, None)] + K('REC ') + K(rjust(f'{t // 60}:{t % 60:02d}', 5))
        return body + [(32, None, None)] * (w - 1 - len(body)) + [(CAP_R, PANEL, BG_VIDEO)]
    if name == 'NOSIG':      # no NO SIGNAL label (menu.v F_NOSIG): the picture or snow stays clear
        if True:
            return hide
        return [(CAP_L, PANEL, BG_VIDEO), (32, None, None)] + K('NO SIGNAL ') + [(CAP_R, PANEL, BG_VIDEO)]
    if name == 'RXBAR':
        out = [(CAP_L, PANEL, BG_VIDEO)]
        for k in range(3):
            stale = st['age'][k] >= 3000
            lvl = 0 if stale else min(4, (st['sig'][k] + 12) // 25)
            dim = stale or k > st['mode']                       # not fused in this mode
            out += [(32, None, None), (ord('ABC'[k]), GREY if dim else WHITE, None), (BARS0 + lvl, GREY if dim else WHITE, None)]
            out += [(32, None, None)] if k < 2 else []
        out += [(32, None, None)] * (w - 1 - len(out)) + [(CAP_R, PANEL, BG_VIDEO)]
        return out
    if name == 'RXROW':
        k = row - ITEM0
        stale = st['age'][k] >= 3000
        if stale:
            return K([ord('ABC'[k]), 32, 32, 32] + [SEG_OFF] * 5 + rjust('--', 6) + rjust('--', 6) + [32, 32] +
                     list(map(ord, 'Off  ')) + [32, 32], fg=GREY)
        segs = [(SEG_ON if st['sig'][k] > 20 * j else SEG_OFF, WHITE, None) for j in range(5)]
        cns = cn_text(st['cn'][k])
        flags = st['flags'][k]
        state = ('Idle', GREY) if k > st['mode'] else ('DC!', RED) if flags & 8 else ('Lock', GREEN) if flags & 1 else ('Seek', AMBER)
        return K([ord('ABC'[k]), 32, 32, 32]) + segs + K(rjust(cns, 6)) + K(rjust(f'G{min(99, st["gain"][k])}', 6)) + \
            K([32, 32]) + K(state[0].ljust(5), fg=state[1]) + K([32, 32])
    raise KeyError(name)


def fill(ps, st):
    """The cell grid (char, fg, bg) for the state st, as the RTL renders it."""
    page = st['page'] if st['open'] else 0
    parent_cursor = {2: 4, 3: 6, 4: 5}.get(page, st['cursor'])
    preview = {4: 2, 5: 4, 6: 3}.get(parent_cursor, 1) if page == 1 else page
    p = ps[preview]
    sel_row = ITEM0 + (3 if page == 2 else st['cursor']) if page else (1 if st['toast'] else -1)
    if st.get('boot'):
        p, page, sel_row = boot_page(), 0, -1
    side = navigation_column() if page else None
    chrome = menu_chrome() if page else None
    cells = [[None] * COLS for _ in range(ROWS)]
    for r in range(ROWS):
        c = 0
        while c < COLS:
            nav = side is not None and TOP <= r <= BOT and S0 <= c <= S1
            trail = nav and page != 1
            extra = chrome is not None and (
                ((CHROME_ROWS[0] <= r < TOP or BOT < r <= CHROME_ROWS[1]) and S0 <= c <= SHELL_RIGHT)
                or (r in (TOP, BOT) and c in (P0, P1)))
            pane = page and PANE_TOP <= r <= PANE_BOTTOM and P0 <= c <= P1
            row = chrome.t[r] if extra else side.t[r] if nav else p.t[r]
            w = row[c]
            surface = (BG_NAV_SURFACE if nav and c > S0 else BG_PANE_SURFACE if page and
                       TOP <= r <= BOT and P0 <= c <= P1 else BG_DARK)
            if page and TOP <= r <= BOT and S0 <= c <= SHELL_RIGHT and not nav and not pane and not extra:
                w = Page.word(BG_DARK, WHITE, 0, 32)
            bg, fg, fid, ch = w >> 16, (w >> 13) & 7, (w >> 7) & 63, w & 127
            sel = False if extra else r == ITEM0 + parent_cursor if nav else r == sel_row and (page != 1 or st['edit'])
            edit = sel and not nav and st['edit'] and page in (1, 3)
            if fid:
                n = 1
                while c + n < COLS and (row[c + n] >> 7) & 63 == fid and row[c + n] & 127 == n:
                    n += 1
                name = FIELDS[fid]
                if name in ('QUICK_TITLE', 'QUICK_VALUE'):
                    label, value = quick_entry(st['cursor'])
                    if name == 'QUICK_TITLE':
                        vals = [(ord(ch), None, None) for ch in label.ljust(n)]
                    else:
                        vals = field_cells(value, W_VAL[value], st, r, False, False) if value else []
                        if value == 'SCANV' and not st['scanning']:
                            vals = [(ord(ch), None, None) for ch in 'Ready']
                        vals += [(32, None, None)] * (n - len(vals))
                else:
                    vals = field_cells(name, n, st, r, sel, edit)[:n]
                if name in ('ROW_L', 'ROW_R') and sel and trail:
                    vals = [(vals[0][0], None, BG_FOLDER_CAP)]
                assert len(vals) == n, (FIELDS[fid], len(vals), n)
                for k, (vch, vfg, vbg) in enumerate(vals):
                    cells[r][c + k] = resolve(row[c + k], vch, vfg, vbg, sel, edit, page != 0, trail, surface)
                c += n
            else:
                cells[r][c] = resolve(w, ch, None, None, sel, edit, page != 0, trail, surface)
                c += 1
    return cells


def resolve(w, ch, fg, bg, sel, edit, menu, trail, surface):
    tbg, tfg = w >> 16, (w >> 13) & 7
    fg = tfg if fg is None else fg
    bg = tbg if bg is None else bg
    if bg == BG_BAR:
        original_bg = BG_DARK if menu else BG_PANEL
        bg = BG_BAR if sel and not trail else original_bg
        if sel and fg == GREY:
            fg = WHITE
    if bg == BG_DARK:
        bg = BG_FOLDER if trail and sel and tbg == BG_BAR else surface
    return ch, fg, bg


def render(g, cells, video):
    """cells -> 800 x 480 RGB image (8 bit), the RTL's pixel rule exactly;
    video pixels gray or (r, g, b)."""
    img = Image.new('RGB', (800, 480))
    px = img.load()
    for y in range(480):
        for x in range(800):
            v = video[y][x]
            vr, vg, vb = v if isinstance(v, tuple) else (v, v, v)
            ch, fg, bg = 0, WHITE, BG_VIDEO
            xc = x - X0
            if 0 <= xc < COLS * CW:
                ch, fg, bg = cells[y // CH][xc // CW]
            a = g[ch][y % CH][xc % CW] if 0 <= xc < COLS * CW else 0
            panel = (vr // 4 + 14, vg // 4 + 16, vb // 4 + 22)
            b = [(vr, vg, vb), panel, PAL[ACCENT], DARK, FOLDER_BLUE, NAV_SURFACE, NAV_SURFACE, PANE_SURFACE][bg]
            if bg in (BG_NAV_SURFACE, BG_PANE_SURFACE) and C_TL <= ch <= C_BR:
                b, f = DARK, b
            else:
                f = FOLDER_BLUE if bg == BG_FOLDER_CAP else panel if fg == PANEL else PAL[fg]
            px[x, y] = tuple(((b[i] * (3 - a) + f[i] * a) * 171) >> 9 for i in range(3))
    return img


def hmaps():
    """LCD column -> line buffer pixel (or None: black) per aspect mode:
    0 full width (16:9 cameras), 1 4:3 in 640 columns, 2 Stretch (4:3 to the
    full width, true geometry in the centre, the edges stretched: s(t) = 1.25 t
    - 0.25 t^3 on t = -1..1)."""
    full = list(range(800))
    box = [((x - 80) * 5) // 4 if 80 <= x < 720 else None for x in range(800)]
    pano = []
    for x in range(800):
        t = (x + 0.5 - 400) / 400
        pano.append(min(799, max(0, int(400 + 400 * (1.25 * t - 0.25 * t ** 3)))))
    return [full, box, pano]


def hmode(st):
    """The LCD mapping of the menu's Aspect (0 4:3, 1 16:9, 2 Stretch, 3 Auto)."""
    return [1, 0, 2, 0 if st['wide'] else 1][st['aspect']]


def freq_lines():
    return [f"    freq[{i}] = 16'h{int(str(f), 16):04x};" for i, f in enumerate(FREQS)]


# Every stored rectangle is traversed in raster order by menu.v. Outside
# those rectangles the template is transparent, with no ROM slot needed.
LIVE_ROWS = (1, 9, 18)
LIVE_COLS = (3, 62)
BOOT_ROWS = (10, 15)
BOOT_COLS = (21, 44)


def emit_pages(ps):
    live = [(r, c) for r in LIVE_ROWS for c in range(LIVE_COLS[0], LIVE_COLS[1] + 1)]
    panel = [(r, c) for r in range(PANE_TOP, PANE_BOTTOM + 1) for c in range(P0, P1 + 1)]
    boot = [(r, c) for r in range(BOOT_ROWS[0], BOOT_ROWS[1] + 1)
            for c in range(BOOT_COLS[0], BOOT_COLS[1] + 1)]
    side = [(r, c) for r in range(TOP, BOT + 1) for c in range(S0, S1 + 1)]
    extra = ([(r, c) for r in range(CHROME_ROWS[0], TOP) for c in range(S0, SHELL_RIGHT + 1)]
             + [(r, c) for r, c, _ in surface_corners(P0, P1)]
             + [(r, c) for r in range(BOT + 1, CHROME_ROWS[1] + 1) for c in range(S0, SHELL_RIGHT + 1)])
    regions = [live] + [panel] * (len(ps) - 1) + [boot, side, extra]
    starts = [0]
    for region in regions:
        starts.append(starts[-1] + len(region))
    assert starts[-1] <= 3 * 1024

    def compact(template_pages):
        for p, region in zip(template_pages + [boot_page(), navigation_column(), menu_chrome()], regions):
            stored = set(region)
            assert all(not val for r, row in enumerate(p.t) for c, val in enumerate(row)
                       if (r, c) not in stored)
            yield [p.t[r][c] for r, c in region]

    normal = list(chain.from_iterable(compact(ps)))
    h90 = list(chain.from_iterable(compact(pages(h90=True))))
    lines = ['// Generated by fpga/gen/gen_osd.py; do not edit.',
             f'reg [17:0] tmpl [0:{len(normal) - 1}];',
             f"localparam [11:0] TMPL_FIRST_MENU = 12'd{starts[1]}, TMPL_RECEIVERS = 12'd{starts[2]},",
             f"                   TMPL_SETTINGS = 12'd{starts[3]}, TMPL_SIGNAL = 12'd{starts[4]},",
             f"                   TMPL_BOOT = 12'd{starts[5]}, TMPL_STATUS = 12'd{starts[6]}, TMPL_CHROME = 12'd{starts[7]};",
             f"localparam [6:0] LIVE_LEFT = 7'd{LIVE_COLS[0]}, LIVE_RIGHT = 7'd{LIVE_COLS[1]},",
             f"                 STATUS_LEFT = 7'd{S0}, STATUS_RIGHT = 7'd{S1},",
             f"                 SHELL_RIGHT = 7'd{SHELL_RIGHT},",
             f"                 PANEL_LEFT = 7'd{P0}, PANEL_RIGHT = 7'd{P1},",
             f"                 BOOT_LEFT = 7'd{BOOT_COLS[0]}, BOOT_RIGHT = 7'd{BOOT_COLS[1]};",
             "localparam [4:0] " + ', '.join(f"LIVE_ROW_{i} = 5'd{r}" for i, r in enumerate(LIVE_ROWS)) + ';',
             f"localparam [4:0] PANEL_TOP = 5'd{TOP}, PANEL_BOTTOM = 5'd{BOT},",
             f"                 PANE_TOP = 5'd{PANE_TOP}, PANE_BOTTOM = 5'd{PANE_BOTTOM},",
             f"                 CHROME_TOP = 5'd{CHROME_ROWS[0]}, CHROME_BOTTOM = 5'd{CHROME_ROWS[1]},",
             f"                 BOOT_TOP = 5'd{BOOT_ROWS[0]}, BOOT_BOTTOM = 5'd{BOOT_ROWS[1]};",
             'initial begin']
    i = 0
    while i < len(normal):
        if normal[i] == h90[i]:
            lines.append(f"    tmpl[{i}] = 18'h{normal[i]:05x};")
            i += 1
            continue
        end = i + 1
        while end < len(normal) and normal[end] != h90[end]:
            end += 1
        lines.append('`ifdef TRI_MENU_H90')
        lines.extend(f"    tmpl[{k}] = 18'h{h90[k]:05x};" for k in range(i, end))
        lines.append('`else')
        lines.extend(f"    tmpl[{k}] = 18'h{normal[k]:05x};" for k in range(i, end))
        lines.append('`endif')
        i = end
    lines.extend(freq_lines() + ['end'])
    lines += ['function [121:0] quick_info; input [2:0] cursor;', '    case (cursor)']
    for cursor in range(len(MAIN_ITEMS)):
        label, value = quick_entry(cursor)
        assert len(label) <= 14
        lines.append(f"""        3'd{cursor}: quick_info = {{"{label:<14}", 4'd{W_VAL.get(value, 0)}, 6'd{FID.get(value, 0)}}};""")
    lines += ["""        default: quick_info = {"              ", 10'd0};""", '    endcase', 'endfunction']
    (RTL / 'osd_pages.vh').write_text('\n'.join(lines) + '\n')


def emit(g, ps):
    head = ['// Generated by fpga/gen/gen_osd.py; do not edit.']
    lines = head + ['initial begin']
    for code in range(128):
        for y in range(CH):
            v = sum(g[code][y][x] << (2 * x) for x in range(CW))
            lines.append(f"    font[{code * 32 + y}] = 24'h{v:06x};")
    lines.append('end')
    (RTL / 'osd_font.vh').write_text('\n'.join(lines) + '\n')
    emit_pages(ps)
    runs = boot_runs()
    (RTL.parent / 'video' / 'boot_logo.vh').write_text('\n'.join(head + ['initial begin'] +
        [f"    logo[{i}] = 9'h{v:03x};" for i, v in enumerate(runs)] + ['end']) + '\n')
    print('boot logo', len(runs), 'runs')
    (RTL / 'osd_freq.vh').write_text('\n'.join(head + ['initial begin'] + freq_lines() + ['end']) + '\n')
    lines = head + ['initial begin']
    lines += [f"    hmap[{x}] = 10'h{v:03x};" for x, v in enumerate(hmaps()[2])]
    lines.append('end')
    (RTL.parent / 'video' / 'hmap.vh').write_text('\n'.join(lines) + '\n')


def main():
    if '--pages-only' in sys.argv:
        emit_pages(pages())
    else:
        emit(glyphs(), pages())
        emit_seg()


if __name__ == '__main__':
    main()
