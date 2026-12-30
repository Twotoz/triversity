#!/usr/bin/env python3
"""C5VRX/Twotoz: the production gain write (main/phy.c, main/rf.c) on a model
of the PBUS and the gain index register.

Mocked: phy_pbus_*, phy_force_rx_gain and register 0x600A702C, with the
behaviour of the pinned libphy disassembly: work mode loads a row's words, and
leaving debug mode forces G50 and then clears the force bit. Every state the
analog chain passes through is recorded. This proves the software sequence,
not the RF behaviour: that needs the IQ capture on the board (console K).
"""
from pathlib import Path
import os
import re
import shlex
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

SDK = r'''
#undef NDEBUG
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "arc_phy.h"
#define C5VRX_PHY_PINNED 1
typedef int esp_err_t;
#define ESP_OK 0
#define ESP_FAIL -1
#define ESP_ERR_INVALID_ARG 0x102
#define ESP_ERR_INVALID_STATE 0x103
#define ESP_ERR_INVALID_RESPONSE 0x108
#define PHY_DCO_TRY_MAX 8
typedef struct { bool measured; int codes[2], residual_mcells[2]; } phy_dco_result_t;
esp_err_t phy_dco_search_from(bool (*)(int[2]), const int[2], phy_dco_result_t *);
esp_err_t phy_dco_search_verified(bool (*)(int[2]), bool (*)(int[2]), const int[2], phy_dco_result_t *);
esp_err_t phy_dco_search_flat_from(bool (*)(int[2]), const int[2], phy_dco_result_t *);
static bool dsp_dco_step(const float *j, float i, float q, int t, int *a, int *b)
{ (void)j; (void)i; (void)q; (void)t; (void)a; (void)b; return false; }
unsigned char phy_param[2048];
static unsigned locks;
static void lock_take(void) { ++locks; }
static void lock_give(void) { assert(locks); --locks; }
void phy_begin(void) { lock_take(); }
void phy_end(void) { lock_give(); }
void phy_observation_changed(void) { assert(locks); }
bool phy_try_actuator(uint32_t g) { (void)g; lock_take(); return true; }
void phy_end_actuator(void) { lock_give(); }
static void experimental_phy_prepare_restore(void) {}
static bool experimental_phy_restore(void) { return true; }

/* ---- the chip ---- */
static arc_gain_table_t s_table;
static uint32_t s_forced;
static uint16_t bus[11][2];
static bool debug, load_in_debug;
static int drop_write = -1;
static unsigned bus_writes;
typedef struct { uint16_t rf, bb, fine, dc[2]; } state_t;
static state_t trace[64];
static unsigned traces;
static void note(void)
{
    assert(traces < 64);
    trace[traces++] = (state_t){bus[8][0], bus[0][1], bus[1][1], {bus[2][1], bus[3][1]}};
}
static void load_row(unsigned g)
{
    arc_gain_tuple_t t;
    assert(arc_gain_tuple_decode(&s_table, (uint8_t)g, &t));
    bus[8][0] = t.rf_code; bus[8][1] = 0x11;
    bus[0][0] = (uint16_t)(0x20 + (t.bb_code & 8)); bus[0][1] = (uint16_t)(t.bb_code | (t.bb_code & 8 ? 0x100 : 0));
    bus[1][0] = 0x33; bus[1][1] = (uint16_t)(0xd0 | t.fine_code);
    bus[2][0] = (uint16_t)(200 + t.rf_stage); bus[3][0] = (uint16_t)(220 + t.rf_stage);   /* bank 1 */
    bus[2][1] = 256; bus[3][1] = 250;                                                    /* the chip's own DC */
    note();
}
uint16_t phy_pbus_rd(uint32_t b, uint32_t k) { return bus[b][k - 1]; }
void phy_pbus_force_test(uint32_t b, uint32_t k, uint32_t v)
{
    assert(debug && locks);
    ++bus_writes;
    if (drop_write >= 0 && !drop_write--) return;
    if (bus[b][k - 1] == v) return;
    bus[b][k - 1] = (uint16_t)v;
    note();
}
void phy_pbus_debugmode(void) { debug = true; }
void phy_force_rx_gain(bool on, uint8_t g)
{
    s_forced = (uint32_t)g << 24 | (on ? 1u << 23 : 0u);
    if (!debug || load_in_debug) load_row(g);
}
void phy_pbus_workmode(void)
{
    debug = false;
    load_row(s_forced >> 24);
    phy_force_rx_gain(true, 50);
    s_forced &= ~(1u << 23);
}
'''

HARNESS = r'''
static int code_of(unsigned g, unsigned a) { return a ? 300 - (int)g : 200 + (int)(g * 7u % 40u); }
static void post(uint8_t g) { assert(phy_dco_hold(code_of(g, 0), code_of(g, 1)) == ESP_OK); }
static bool direct(uint8_t from, uint8_t to)
{
    arc_gain_tuple_t a, b;
    assert(arc_gain_tuple_decode(&s_table, from, &a) && arc_gain_tuple_decode(&s_table, to, &b));
    const int code[2] = {code_of(to, 0), code_of(to, 1)};
    return phy_gain_direct(from, a.packed_state, to, b.packed_state, code);
}
static uint32_t count(unsigned r) { uint32_t c[PHY_GAIN_DIRECT_RESULTS]; (void)phy_gain_direct_status(c); return c[r]; }
static double db(uint16_t bb, uint16_t fine)
{
    unsigned c = (bb & 127u) + 1u; double d = 0;
    while (c > 1u) { d += 6.0; c >>= 1; }
    return d + 0.83 * (5 - (int)(fine & 7u));
}
/* Whatever path ran: the row, its DC, bank 1, the hold and the index. */
static void check_row(unsigned g)
{
    arc_gain_tuple_t t;
    assert(arc_gain_tuple_decode(&s_table, (uint8_t)g, &t));
    assert(debug && phy_dco_held() && s_gain == g && (s_forced >> 24) == g && (s_forced & (1u << 23)) && !locks);
    assert(bus[8][0] == t.rf_code && bus[8][1] == 0x11 && bus[1][0] == 0x33);
    assert(bus[0][0] == 0x20 + (t.bb_code & 8) && bus[0][1] == (t.bb_code | (t.bb_code & 8 ? 0x100 : 0)));
    assert(bus[1][1] == (0xd0 | t.fine_code));
    assert(bus[2][0] == 200 + t.rf_stage && bus[3][0] == 220 + t.rf_stage);
    assert(bus[2][1] == code_of(g, 0) && bus[3][1] == code_of(g, 1));
    assert(s_dco_codes[0] == code_of(g, 0) && s_dco_codes[1] == code_of(g, 1));
}
static void set(unsigned g) { traces = bus_writes = 0; assert(rf_set_gain((uint8_t)g, 0)); check_row(g); }
static unsigned foreign_rf(uint16_t rf) { unsigned n = 0; for (unsigned k = 0; k < traces; ++k) n += trace[k].rf != rf; return n; }

int main(void)
{
    arc_gain_table_from_bytes(&s_table, NULL, ARC_5G_GAIN_MAX);
    s_post_gain_hook = post;
    s_direct_gain_hook = NULL;
    phy_dco_bank1_reset(54, 83);
    load_row(83);

    /* Vendor path: the old row's own DC, G50 (another RF stage), and the new
     * row on the chip's DC all pass before the calibrated pair is back. */
    for (unsigned g = 30; g <= 83; ++g) set(g);
    set(83); set(82);
    const uint16_t top = bus[8][0];
    unsigned chip_dc = 0;
    for (unsigned k = 0; k < traces; ++k) chip_dc += trace[k].dc[0] == 256 && trace[k].dc[1] == 250;
    assert(foreign_rf(top) >= 1 && chip_dc >= 3);
    const unsigned vendor_states = traces;

    /* Direct, every pair of rows inside the top stage. */
    s_direct_gain_hook = direct;
    unsigned most = 0, pairs = 0;
    for (unsigned a = 54; a <= 83; ++a)
        for (unsigned b = 54; b <= 83; ++b) {
            if (a == b) continue;
            set(a);
            traces = 0; note();
            const state_t old = trace[0];
            const uint32_t before = count(PHY_GAIN_DIRECT_OK);
            set(b);
            assert(count(PHY_GAIN_DIRECT_OK) == before + 1 && !foreign_rf(top) && bus_writes <= 5);
            if (traces > most) most = traces;
            const state_t now = trace[traces - 1];
            const double hi = db(old.bb, old.fine) > db(now.bb, now.fine) ? db(old.bb, old.fine) : db(now.bb, now.fine);
            for (unsigned k = 0; k < traces; ++k) {
                assert(db(trace[k].bb, trace[k].fine) <= hi + 1e-9);
                for (unsigned x = 0; x < 2; ++x) assert(trace[k].dc[x] == code_of(a, x) || trace[k].dc[x] == code_of(b, x));
            }
            ++pairs;
        }
    assert(!count(PHY_GAIN_DIRECT_READBACK) && !count(PHY_GAIN_DIRECT_LIVE_DIFFERS));

    /* Another RF stage: the vendor path, with the right end state. */
    set(54);
    uint32_t n = count(PHY_GAIN_DIRECT_OTHER_STAGE);
    set(53); assert(count(PHY_GAIN_DIRECT_OTHER_STAGE) == n + 1);
    set(52); assert(!foreign_rf(bus[8][0]));

    /* A release returns to the row the direct write left. */
    set(70); set(74);
    traces = 0; assert(phy_dco_release());
    arc_gain_tuple_t t; assert(arc_gain_tuple_decode(&s_table, 74, &t));
    assert(!debug && bus[1][1] == (0xd0 | t.fine_code) && (s_forced >> 24) == 74);
    n = count(PHY_GAIN_DIRECT_NOT_HELD);
    set(75); assert(count(PHY_GAIN_DIRECT_NOT_HELD) == n + 1);

    /* A captured gain table forgets the words: every row is learned again. */
    phy_gain_words_reset();
    n = count(PHY_GAIN_DIRECT_UNKNOWN_ROW);
    set(76); set(77); assert(count(PHY_GAIN_DIRECT_UNKNOWN_ROW) == n + 2);
    set(76); assert(!foreign_rf(top));

    /* Someone else changed the live row: not written over blindly. */
    bus[0][1] ^= 1;
    n = count(PHY_GAIN_DIRECT_LIVE_DIFFERS);
    set(77); assert(count(PHY_GAIN_DIRECT_LIVE_DIFFERS) == n + 1);

    /* A lost write and a chip that loads the row in debug mode are both seen
     * in the readback and repaired by the vendor path; three in a row stop it. */
    n = count(PHY_GAIN_DIRECT_READBACK);
    drop_write = 0; set(76); assert(count(PHY_GAIN_DIRECT_READBACK) == n + 1);
    set(77); assert(count(PHY_GAIN_DIRECT_READBACK) == n + 1);   /* a good write clears the streak */
    load_in_debug = true;
    set(76); set(77); set(76);
    assert(count(PHY_GAIN_DIRECT_READBACK) == n + 4);
    load_in_debug = false;
    set(77); assert(count(PHY_GAIN_DIRECT_DISABLED) == 1 && foreign_rf(top));

    printf("PASS: %u row pairs direct, at most %u states each inside the RF stage (vendor path: %u, through G50)\n",
           pairs, most, vendor_states);
    return 0;
}
'''


class GainDirect(unittest.TestCase):
    def test_production_gain_write(self):
        phy = (ROOT / 'main/phy.c').read_text(encoding='utf-8')
        phy = phy[phy.index('/* ---- RX DC DACs'):]
        phy, n = re.subn(r'\*\(volatile uint32_t \*\)0x600A702Cu', 's_forced', phy)
        self.assertGreaterEqual(n, 4)
        rf = (ROOT / 'main/rf.c').read_text(encoding='utf-8')
        gain = rf[rf.index('bool rf_set_gain('):rf.index('void rf_force_gain(')]
        header = (ROOT / 'main/phy.h').read_text(encoding='utf-8')
        enum = header[header.index('typedef enum {\n    PHY_GAIN_DIRECT_OK'):header.index('bool phy_gain_direct(')]
        groups = '#define PHY_VBANK1_GROUPS 7u\n#define PHY_VBANK1_STAGES 9u\n'
        # rf.c's names here: s_rf_gain and the native AGC owner (off)
        state = ('static uint8_t s_gain = 83;\n#define s_rf_gain s_gain\nstatic bool s_native_agc;\nstatic void (*s_post_gain_hook)(uint8_t);\n'
                 'static bool (*s_direct_gain_hook)(uint8_t, uint8_t);\n')
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            source, exe = base / 'gain.c', base / 'gain.exe'
            source.write_text(SDK + enum + groups + phy + state + gain + HARNESS, encoding='utf-8')
            subprocess.run(shlex.split(os.environ.get('CC', 'cc')) +
                           ['-O2', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-I', str(ROOT / 'main'),
                            str(source), str(ROOT / 'main/arc_phy.c'), '-o', str(exe)], check=True)
            subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    unittest.main()
