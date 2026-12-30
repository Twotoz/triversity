// C5VRX by Twotoz and the C5VRX contributors: three-branch ("Tripleversity")
// combiner and demodulator. Pre-detection maximal-ratio combining of C5 A
// with up to two more C5s (3-bit I/Q each: the top three bits of their 4-bit
// lane), a cross-product phase and frequency tracker per extra branch, then the CORDIC angle
// and the Rescue PLL, the only demodulator. The arithmetic and pipeline of
// mrc_core.v, generalised; bit-exact with fpga/model/mrc3_model.py
// run(..., disc=True, valid=..., rescue=2)
// (fpga/sim/run_tb3.py). raw_b / raw_c must be aligned to raw_a (align_bc.v).
// va/vb/vc: the sample of that C5 is IQ (0 while it sends a marker): weight 0,
// its moments hold, and the tracker predicts phase without a new measurement.
// The PLL's code comes from the D32-R2 table (1024 sectors, 0.7 of a step
// outside the video window), one code per sample.
`default_nettype none

// tracker and rotation of one extra branch k against A (the mrc_core.v B path)
module mrc3_trk (
    input  wire              clk,
    input  wire              rst,
    input  wire              run2,
    input  wire              upd2,                         // S2: this sample updates the tracker
    input  wire [6:0]        idx2,
    input  wire signed [4:0] ca_i1, ca_q1, ck_i1, ck_q1,   // S1 cells
    output reg  signed [12:0] rk_i3, rk_q3                 // S3: c_k rotated by theta_k
);
    reg [15:0] cs_rom [0:255];
`include "rom_cs_init.vh"
    wire [17:0] p_ii, p_qq, p_qi, p_iq;
    mul9 u_ii (.a({{4{ca_i1[4]}}, ca_i1}), .b({{4{ck_i1[4]}}, ck_i1}), .y(p_ii));
    mul9 u_qq (.a({{4{ca_q1[4]}}, ca_q1}), .b({{4{ck_q1[4]}}, ck_q1}), .y(p_qq));
    mul9 u_qi (.a({{4{ca_q1[4]}}, ca_q1}), .b({{4{ck_i1[4]}}, ck_i1}), .y(p_qi));
    mul9 u_iq (.a({{4{ca_i1[4]}}, ca_i1}), .b({{4{ck_q1[4]}}, ck_q1}), .y(p_iq));
    reg signed [10:0] pr2, pi2;
    reg signed [4:0]  ck_i2, ck_q2;
    always @(posedge clk) begin
        pr2 <= $signed(p_ii[10:0]) + $signed(p_qq[10:0]);
        pi2 <= $signed(p_qi[10:0]) - $signed(p_iq[10:0]);
        ck_i2 <= ck_i1; ck_q2 <= ck_q1;
    end
    // A short cross-product sum gives the phase at the centre of each
    // 16-sample block. The slope of consecutive angles gives the relative
    // frequency. Keep advancing the oscillator through invalid marker blocks.
    wire boundary = run2 && idx2[3:0] == 4'd15;
    reg signed [15:0] xr, xi;
    wire signed [15:0] xr_n = xr + pr2, xi_n = xi + pi2;
    reg interrupted;
    reg th_go;
    reg signed [15:0] th_x, th_y;
    wire [15:0] th_ang;
    wire th_done;
    cordic_iter #(.W(16), .N(10)) u_th (.clk(clk), .start(th_go), .x_in(th_x), .y_in(th_y), .ang(th_ang), .done(th_done));
    always @(posedge clk) begin
        th_go <= 1'b0;
        if (rst || boundary) begin
            xr <= 0; xi <= 0; interrupted <= 1'b0;
            if (!rst && upd2 && !interrupted && (xr_n != 0 || xi_n != 0)) begin
                th_x <= xr_n; th_y <= xi_n; th_go <= 1'b1;
            end
        end else if (run2) begin
            if (upd2) begin xr <= xr_n; xi <= xi_n; end
            else interrupted <= 1'b1;
        end
    end

    // Phase is in turns with 16 integer phase bits and four fractional bits.
    // One step in this representation equals one measured block-phase slope.
    reg [15:0] angle;
    reg measured, previous, have_rate, started;
    reg signed [15:0] rate, step;
    wire signed [15:0] slope = th_ang - angle;
    wire signed [16:0] slope_error = $signed({slope[15], slope}) - $signed({rate[15], rate});
    always @(posedge clk) begin
        if (rst) begin
            angle <= 0; measured <= 0; previous <= 0; rate <= 0; have_rate <= 0;
        end else begin
            if (boundary) begin previous <= measured; measured <= 0; end
            if (th_done) begin
                if (previous) begin
                    rate <= have_rate ? rate + (slope_error >>> 3) : slope;
                    have_rate <= 1'b1;
                end
                angle <= th_ang;
                measured <= 1'b1;
            end
        end
    end
    reg [19:0] phase;
    wire signed [19:0] r = {{4{rate[15]}}, rate};
    wire signed [19:0] half_rate = r >>> 1;
    wire [19:0] advance = phase + {{4{step[15]}}, step};
    // At the next block the measurement is 24.5 samples old.
    wire [19:0] target = {angle, 4'b0} + (r <<< 4) + (r <<< 3) + half_rate;
    wire signed [19:0] error = target - advance;
    wire update = boundary && measured;
    wire [19:0] phase_n = !update ? advance : !started ? target : advance + $unsigned(error >>> 2);
    wire [19:0] rounded = phase_n + 20'd2048;
    reg [15:0] cs_r;
    wire signed [7:0] cos_r = $signed(cs_r[15:8]), sin_r = $signed(cs_r[7:0]);
    always @(posedge clk) begin
        if (rst) begin
            phase <= 0; step <= 0; started <= 0;
            cs_r <= {8'sd63, 8'sd0};
        end else if (run2) begin
            phase <= phase_n;
            if (update) begin step <= rate; started <= 1'b1; end
            cs_r <= cs_rom[rounded[19:12]];
        end
    end
    wire [17:0] r_ic, r_qs, r_is, r_qc;
    mul9 u_ic (.a({{4{ck_i2[4]}}, ck_i2}), .b({cos_r[7], cos_r}), .y(r_ic));
    mul9 u_qs (.a({{4{ck_q2[4]}}, ck_q2}), .b({sin_r[7], sin_r}), .y(r_qs));
    mul9 u_is (.a({{4{ck_i2[4]}}, ck_i2}), .b({sin_r[7], sin_r}), .y(r_is));
    mul9 u_qc (.a({{4{ck_q2[4]}}, ck_q2}), .b({cos_r[7], cos_r}), .y(r_qc));
    always @(posedge clk) begin
        rk_i3 <= $signed(r_ic[12:0]) - $signed(r_qs[12:0]);
        rk_q3 <= $signed(r_is[12:0]) + $signed(r_qc[12:0]);
    end
endmodule

// KPA: the Rescue PLL's loop gain, 0 kp 1/4 always (the old loop), 1 adaptive
// (kp 1/4 or 1/2 from the loop's own phase error, mrc3_model KP_*), 2 kp 1/2 always
module mrc3_core #(parameter HAS_C = 1, parameter FAILOVER = 0, parameter KPA = 1) (   // HAS_C 0: two C5s (A, B), C's tracker and products left out
    input  wire       clk,
    input  wire       rst,
    input  wire [5:0] raw_a,        // {I2 I1 I0, Q2 Q1 Q0}, two's complement per component
    input  wire [5:0] raw_b,
    input  wire [5:0] raw_c,
    input  wire       en_b,
    input  wire       en_c,
    input  wire       avail_b, avail_c, // live receiver & selected in the menu, independent of A alignment
    input  wire       va, vb, vc,   // per sample, with raw_*
    output reg  [5:0] code,         // the Rescue PLL's code (the only demodulator)
    output wire       ref_lost,
    output wire       ref_weak,      // align_bc: A poor or clearly worse than the best other branch
    output wire       ref_b,         // align_bc: A lost, B and C healthy: B is the reference (#36)
    output wire [23:0] wts          // logger: the weights in use {C, B, A}
`ifdef TRI_LCD_IQ_DEBUG
    , input wire [1:0] trace_force   // 0 Mix, 1 A, 2 B, 3 C
    , input wire [1:0] trace_kp      // 0 KPA, 1 kp 1/4, 2 kp 1/2, 3 adaptive
    , output wire [31:0] trace_quality, trace_rq
    , output reg [1:0] trace_code_source
`endif
);
    reg [7:0] g_rom   [0:255];
    reg [7:0] isq_rom [0:511];
`include "rom_gi_init.vh"

    function automatic [7:0] sq3;    // (4 v + 2)^2 as a table: v signed 3 bit
        input [2:0] v;
        case (v)
            3'd0, 3'd7: sq3 = 8'd4;   3'd1, 3'd6: sq3 = 8'd36;
            3'd2, 3'd5: sq3 = 8'd100; default:    sq3 = 8'd196;
        endcase
    endfunction
    function automatic rail3;         // a 3-bit component on its rail: +3 or -4
        input [2:0] v;
        rail3 = v == 3'b011 || v == 3'b100;
    endfunction
    // two samples {I, Q} in one quadrant, three cells apart on one axis (the
    // low bits complementary, the same sign) with the other axis off centre
    function automatic centre3;
        input [2:0] v;
        centre3 = v[1] == v[2] && v[0] == v[2];
    endfunction
    function automatic jump3;
        input [5:0] now, prev;
        reg same, step_i, step_q;
        begin
            same = now[5] == prev[5] && now[2] == prev[2];
            step_i = (now[4:3] ^ prev[4:3]) == 2'b11 && now[4] == now[3];   // 0 <-> 3, -1 <-> -4 (not 1 <-> 2)
            step_q = (now[1:0] ^ prev[1:0]) == 2'b11 && now[1] == now[0];
            jump3 = same && ((step_i && !(centre3(now[2:0]) && centre3(prev[2:0]))) ||
                             (step_q && !(centre3(now[5:3]) && centre3(prev[5:3]))));
        end
    endfunction
    function automatic signed [4:0] cell3;   // 4 v + 2, -14..14
        input [2:0] v;
        begin cell3 = {v[2], v[2], v[2:0]} * 4 + 2; end
    endfunction

    // ---- R0 / S1 ----------------------------------------------------------------
    reg  [5:0] ra, rb, rc;
    reg  [2:0] v0, v1, v2, v3;
    reg  [6:0] idx0, idx1, idx2, idx3;
    reg        run0, run1, run2, run3;
    always @(posedge clk) begin
        if (rst) begin idx0 <= 7'd0; run0 <= 1'b0; end
        else begin
            ra <= raw_a; rb <= raw_b; rc <= raw_c; v0 <= {vc, vb, va};
            idx0 <= run0 ? idx0 + 7'd1 : 7'd0;
            run0 <= 1'b1;
        end
    end
    reg signed [4:0] ca_i1, ca_q1, cb_i1, cb_q1, cc_i1, cc_q1;
    always @(posedge clk) begin
        ca_i1 <= cell3(ra[5:3]); ca_q1 <= cell3(ra[2:0]);
        cb_i1 <= cell3(rb[5:3]); cb_q1 <= cell3(rb[2:0]);
        cc_i1 <= cell3(rc[5:3]); cc_q1 <= cell3(rc[2:0]);
        idx1 <= idx0; run1 <= run0 & ~rst; v1 <= v0;
    end

    // ---- S2: powers ------------------------------------------------------------
    reg [8:0] pa2, pb2, pc2;
    reg signed [4:0] ca_i2, ca_q2;
    always @(posedge clk) begin
        pa2 <= sq3(ca_i1[4:2]) + sq3(ca_q1[4:2]);
        pb2 <= sq3(cb_i1[4:2]) + sq3(cb_q1[4:2]);
        pc2 <= sq3(cc_i1[4:2]) + sq3(cc_q1[4:2]);
        ca_i2 <= ca_i1; ca_q2 <= ca_q1;
        idx2 <= idx1; run2 <= run1 & ~rst; v2 <= v1;
    end

    wire poor_a;

    // ---- trackers (B, C) -----------------------------------------------------------
    // With B as the reference (ref_b) C's tracker measures C against B and
    // starts over on each change of reference; B's own tracker idles.
    reg  ref_b_r = 1'b0;
    always @(posedge clk) ref_b_r <= !rst && ref_b;
    wire ref_swap = ref_b != ref_b_r;
    wire signed [4:0] rf_i1 = ref_b ? cb_i1 : ca_i1, rf_q1 = ref_b ? cb_q1 : ca_q1;
    wire signed [12:0] rb_i3, rb_q3, rc_i3, rc_q3;
    mrc3_trk u_tb (.clk(clk), .rst(rst), .run2(run2), .upd2(v2[0] & v2[1] & ~poor_a), .idx2(idx2), .ca_i1(ca_i1), .ca_q1(ca_q1),
                   .ck_i1(cb_i1), .ck_q1(cb_q1), .rk_i3(rb_i3), .rk_q3(rb_q3));
    generate if (HAS_C) begin : tc
    mrc3_trk u_tc (.clk(clk), .rst(rst || ref_swap), .run2(run2),
                   .upd2(ref_b ? v2[1] & v2[2] : v2[0] & v2[2] & ~poor_a), .idx2(idx2), .ca_i1(rf_i1), .ca_q1(rf_q1),
                   .ck_i1(cc_i1), .ck_q1(cc_q1), .rk_i3(rc_i3), .rk_q3(rc_q3));
    end else begin : notc
    assign rc_i3 = 13'sd0; assign rc_q3 = 13'sd0;
    end endgenerate

    // ---- S3: moments ------------------------------------------------------------
    reg [15:0] m2 [0:2];
    reg [24:0] m4 [0:2];
    wire [8:0] pk [0:2];
    assign pk[0] = pa2; assign pk[1] = pb2; assign pk[2] = pc2;
    wire [17:0] psq [0:2];
    genvar gk;
    generate for (gk = 0; gk < 3; gk = gk + 1) begin : mom
        mul9 #(.A_SIGNED(0), .B_SIGNED(0)) u_sq (.a(pk[gk]), .b(pk[gk]), .y(psq[gk]));
    end endgenerate
    reg [15:0] snap_m2 [0:2];
    reg [24:0] snap_m4 [0:2];
    reg        snap_go;
    reg signed [4:0] ca_i3, ca_q3;
    integer k, kw, ku;
    always @(posedge clk) begin
        snap_go <= 1'b0;
        if (rst) begin
            for (k = 0; k < 3; k = k + 1) begin m2[k] <= 0; m4[k] <= 0; end
        end else if (run2) begin
            for (k = 0; k < 3; k = k + 1) if (v2[k]) begin
                m2[k] <= m2[k] + pk[k] - (m2[k] >> 6);
                m4[k] <= m4[k] + psq[k] - (m4[k] >> 6);
            end
            if (idx2 == 7'd127) snap_go <= 1'b1;
        end
        // When the weight engine sees snap_go it only enters S_LOAD.
        // Capture the already-updated moments on that edge, before S_LOAD
        // reads them. Invalid samples are already handled by the integrators.
        if (snap_go) begin
            for (k = 0; k < 3; k = k + 1) begin
                snap_m2[k] <= m2[k];
                snap_m4[k] <= m4[k];
            end
        end
        ca_i3 <= ca_i2; ca_q3 <= ca_q2;
        idx3 <= idx2; run3 <= run2 & ~rst; v3 <= v2;
    end

    // ---- weight engine: three branches in turn ------------------------------------
    // 20 clocks a branch (the products on DSP blocks): the weights are ready
    // well before the hand-over at idx3 == 127 of the next period.
    reg  [7:0]  w_use [0:2];
    reg  [7:0]  pend  [0:2];
    reg         have_pend;
    reg  [3:0]  st;
    reg  [1:0]  wj;
    reg  [40:0] num, dsh;
    reg  [9:0]  q;
    reg  [3:0]  bitn;
    reg  [8:0]  mi;
    reg  [31:0] mp_acc;
    reg  [7:0]  g_q, isq_q, g_addr;
    always @(posedge clk) begin g_q <= g_rom[g_addr]; isq_q <= isq_rom[mi]; end
    localparam S_IDLE = 0, S_LOAD = 1, S_SQ = 2, S_SH = 3, S_CHK = 4, S_DIV = 5, S_LUT = 6,
               S_LUT2 = 7, S_GM = 8, S_WR = 9, S_NEXT = 10, S_STORE = 11;
    // Use a single subtractor for the overflow check and each quotient bit.
    // The extra bit is the borrow, so it also replaces the magnitude compare.
    wire [40:0] divisor = st == S_CHK ? {dsh[39:0], 1'b0} : dsh;
    wire [41:0] remainder = {1'b0, num} - {1'b0, divisor};
    wire take_bit = !remainder[41];
    wire [15:0] m2j = snap_m2[wj];
    // the weight engine's two products share one DSP multiplier (m2^2 in S_SQ, g x isq in S_WR)
    wire [35:0] sq_p; wire [17:0] gi_p = sq_p[17:0];
    wire        w_gi = st == S_WR;
    mul18 #(.A_SIGNED(0), .B_SIGNED(0)) u_sq2 (.a(w_gi ? {10'd0, g_q} : {2'b0, m2j}), .b(w_gi ? {10'd0, isq_q} : {2'b0, m2j}), .y(sq_p));
    wire [24:0] m4j = snap_m4[wj];
    wire [9:0]  rq  = (q > 10'd511) ? 10'd511 : (q < 10'd256) ? 10'd256 : q;
    wire [7:0]  w_new = (mp_acc[15:8] == 8'd0) ? 8'd1 : mp_acc[15:8];
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; have_pend <= 1'b0;
            for (kw = 0; kw < 3; kw = kw + 1) pend[kw] <= 8'd1;
        end else case (st)
            S_IDLE: if (snap_go) begin wj <= 2'd0; st <= S_LOAD; end
            S_LOAD: begin
                num <= {2'b0, m4j, 14'd0};
                mi <= (m2j[15:6] > 10'd511) ? 9'd511 : m2j[14:6];
                q <= 10'd0; st <= S_SQ;
            end
            S_SQ: begin mp_acc <= sq_p[31:0]; st <= S_SH; end           // m2^2 (DSP)
            S_SH: begin dsh <= {mp_acc, 9'd0}; bitn <= 4'd9; st <= S_CHK; end
            S_CHK: begin
                if (mp_acc == 0) begin pend[wj] <= 8'd1; st <= S_NEXT; end
                else if (take_bit) begin q <= 10'd1023; st <= S_LUT; end
                else st <= S_DIV;
            end
            S_DIV: begin
                if (take_bit) num <= remainder[40:0];
                q <= {q[8:0], take_bit};
                dsh <= dsh >> 1;
                if (bitn == 0) st <= S_LUT; else bitn <= bitn - 4'd1;
            end
            S_LUT:  begin g_addr <= rq[7:0]; st <= S_LUT2; end
            S_LUT2: st <= S_GM;
            S_GM:   st <= S_WR;
            S_WR:   begin mp_acc <= {16'd0, gi_p[15:0]}; st <= S_STORE; end   // g x isq (DSP)
            S_STORE: begin pend[wj] <= w_new; st <= S_NEXT; end
            S_NEXT: begin
                if (wj != 2'd2) begin wj <= wj + 2'd1; st <= S_LOAD; end
                else begin have_pend <= 1'b1; st <= S_IDLE; end
            end
            default: st <= S_IDLE;
        endcase
    end

    // Per-branch quality from the weight engine's scale-free M4/M2^2 (rq =
    // 256 x M4/M2^2: 256 a constant envelope, 512 Gaussian noise). FM plus
    // noise at C/N rho gives (rho^2 + 4 rho + 2) / (rho + 1)^2: +6 dB 348,
    // +3 dB 398, 0 dB 448, -3 dB 484. A branch is usable down to about 0 dB
    // (good at rq <= 440, bad from 470). The old 360 / 400 marks needed about
    // +5 dB: at the range edge (walks 2026-11-30: A and C at -3 dB, B +1 .. +5)
    // nothing took over while B's alignment to A's noise had dropped B.
    // A weak reference can rotate strong B/C signals by its noise. A stuck
    // IQ word or noise clipped into the corners also looks like a constant
    // envelope, so check sample activity and power before trusting rq.
    wire [2:0] good;
    wire [2:0] iq_usable;
    wire       a_worse;
    wire usable_b = avail_b && iq_usable[1];
    wire usable_c = HAS_C && avail_c && iq_usable[2];
    reg  [9:0] rq_s [0:2];
    generate if (FAILOVER) begin : quality
        reg [3:0] score [0:2];
        reg [2:0] stable;
        reg [3:0] rel;
        reg       worse;
        reg [5:0] activity_round;
        reg [2:0] activity, stuck, clipped, folded;
        // A C5 overdriven by its LNA close in folds its IQ lane (board
        // 2026-12-06, corners / jumps per mille: A 91 / 105-140, B 97 / 117,
        // the C5 without LNA 0 / 5-10). Its power stays under the clip mark
        // and its rq looks good, so it was trusted: the failover could leave
        // a clean C for a folding B. Two marks (lcd_iq_debug.py's): IQ in the
        // corners (both components on a rail), and jumps (two samples in one
        // quadrant three cells apart on an axis, the other axis off centre),
        // which a band-limited carrier never makes. Heavy folding can miss the
        // corners, so both count. Noise or FM at the AGC level (sim, to_raw3):
        // under 20 corners and 55 jumps; noise on the board under 11 jumps.
        // The upper marks are twice the lower ones, so each counter runs to the
        // lower mark twice: lo at the first pass, hi at the second. That needs
        // no magnitude comparators, and as only the last state matters the
        // counters are LFSRs (XNOR, from 0), without carry chains: the LCD
        // builds are at the placer's limit. *_LAST: the state after 163 / 261 steps.
        localparam [7:0] CORNER_LAST = 8'hdd;
        localparam [8:0] JUMP_LAST = 9'h1f9;
        reg [7:0] corner_n [0:2];
        reg [8:0] jump_n [0:2];
        reg [2:0] corner_lo, corner_hi, jump_lo, jump_hi;
        integer fb;
        wire [2:0] corner = {
            vc && rail3(raw_c[5:3]) && rail3(raw_c[2:0]),
            vb && rail3(raw_b[5:3]) && rail3(raw_b[2:0]),
            va && rail3(raw_a[5:3]) && rail3(raw_a[2:0])
        };
        wire [2:0] jump = {
            vc && v0[2] && jump3(raw_c, rc),
            vb && v0[1] && jump3(raw_b, rb),
            va && v0[0] && jump3(raw_a, ra)
        };
        wire [2:0] changed = {
            vc && {raw_c[5], raw_c[2]} != {rc[5], rc[2]},
            vb && {raw_b[5], raw_b[2]} != {rb[5], rb[2]},
            va && {raw_a[5], raw_a[2]} != {ra[5], ra[2]}
        };
        // 8192 samples cover more than three video lines. The porch and
        // sync tip still rotate IQ during a flat or near-zero-IF picture.
        always @(posedge clk) begin
            if (rst) begin
                activity_round <= 0;
                activity <= 0;
                stuck <= 0;
                folded <= 0;
                corner_lo <= 0; corner_hi <= 0; jump_lo <= 0; jump_hi <= 0;
                for (fb = 0; fb < 3; fb = fb + 1) begin corner_n[fb] <= 0; jump_n[fb] <= 0; end
            end else if (run0) begin
                if (&idx0) activity_round <= activity_round + 1'b1;
                if ((&idx0) && (&activity_round)) begin
                    stuck <= ~(activity | changed);
                    activity <= 0;
                    // per 8192 samples, on from 328 corners or 524 jumps (40 and 64
                    // per mille), off under 164 and 262 (20 and 32)
                    folded <= corner_hi | jump_hi | (folded & (corner_lo | jump_lo));
                    corner_lo <= 0; corner_hi <= 0; jump_lo <= 0; jump_hi <= 0;
                    for (fb = 0; fb < 3; fb = fb + 1) begin corner_n[fb] <= 0; jump_n[fb] <= 0; end
                end else begin
                    activity <= activity | changed;
                    for (fb = 0; fb < 3; fb = fb + 1) begin
                        if (corner[fb]) begin
                            corner_n[fb] <= {corner_n[fb][6:0], ~(corner_n[fb][7] ^ corner_n[fb][5] ^ corner_n[fb][4] ^ corner_n[fb][3])};
                            if (corner_n[fb] == CORNER_LAST) begin
                                corner_n[fb] <= 0; corner_lo[fb] <= 1'b1;
                                if (corner_lo[fb]) corner_hi[fb] <= 1'b1;
                            end
                        end
                        if (jump[fb]) begin
                            jump_n[fb] <= {jump_n[fb][7:0], ~(jump_n[fb][8] ^ jump_n[fb][4])};
                            if (jump_n[fb] == JUMP_LAST) begin
                                jump_n[fb] <= 0; jump_lo[fb] <= 1'b1;
                                if (jump_lo[fb]) jump_hi[fb] <= 1'b1;
                            end
                        end
                    end
                end
            end
        end
        integer b;
        // m2 holds 64 times the mean IQ power. Above 256, one or both
        // components spend substantial time at the limits of the ADC.
        wire clip_now = (|m2j[15:14]) || (clipped[wj] && (&m2j[13:11]));   // >= 16384, or 14336 once clipped
        wire [9:0] rq_q = (|m2j[15:11]) && !clip_now && !stuck[wj] ? rq : 10'd511;
        wire [9:0] other = !usable_c || (usable_b && rq_s[1] <= rq_s[2]) ? rq_s[1] : rq_s[2];
        wire       others = usable_b || usable_c;
        wire signed [9:0] rq_d = $signed(rq_q) - $signed(rq_s[wj]);
        always @(posedge clk) begin
            if (rst) begin
                score[0] <= 4'd8;
                score[1] <= 4'd0;
                score[2] <= 4'd0;
                rq_s[0] <= 10'd511; rq_s[1] <= 10'd511; rq_s[2] <= 10'd511;
                rel <= 4'd0;
                clipped <= 0;
            end else if (st == S_STORE) begin
                clipped[wj] <= clip_now;
                // averaged over rounds (1/8): one round's rq of noise (380-460 at
                // 3-bit IQ) overlaps FM at 0 dB (370-435); the mean separates them
                rq_s[wj] <= rq_s[wj] + {{3{rq_d[9]}}, rq_d[9:3]};
                if (rq_q <= 10'd440) begin
                    if (!(&score[wj])) score[wj] <= score[wj] + 1'b1;
                end else if (rq_q >= 10'd470) begin
                    if (score[wj] != 0) score[wj] <= score[wj] - 1'b1;
                end
                // A against the best other branch, once a round (B, C from the last
                // one), on the round averages: a noise A jitters (rq 380-460) about
                // a weak B's mean. Back to A at once when A is clearly strong this
                // round (rq <= 300, about +10 dB: noise never gets there).
                if (wj == 2'd0) begin
                    if (others && rq_q <= 10'd300 && rq_q <= other + 10'd16) rel <= 4'd0;
                    else if (others && rq_s[0] > other + 10'd16) begin
                        if (!(&rel)) rel <= rel + 1'b1;
                    end else if (!others || rq_s[0] <= other) begin
                        if (rel != 0) rel <= rel - 1'b1;
                    end
                end
            end
            if (rst) stable <= 3'b001;
            else for (b = 0; b < 3; b = b + 1)
                if (score[b] >= 4'd12) stable[b] <= 1'b1;
                else if (score[b] <= 4'd3) stable[b] <= 1'b0;
            if (rst) worse <= 1'b0;
            else if (rel >= 4'd12) worse <= 1'b1;
            else if (rel <= 4'd3) worse <= 1'b0;
        end
        assign good = stable;
        assign iq_usable = ~(stuck | clipped | folded);
        assign a_worse = worse;
    end else begin : no_quality
        assign good = 3'b001;
        assign iq_usable = 3'b111;
        assign a_worse = 1'b0;
    end endgenerate

    // ---- S4: combine ------------------------------------------------------------------
    reg signed [23:0] zi4, zq4;
    // When A is clearly worse than the best other branch the better one is
    // taken whatever its absolute quality (near 0 dB rq jitters around any
    // fixed mark and fell back to A's noise).
    wire raw_b_ok = usable_b && v3[1] && (good[1] || a_worse);
    wire raw_c_ok = usable_c && v3[2] && (good[2] || a_worse);
    assign ref_lost = FAILOVER && ((a_worse && (usable_b || usable_c)) ||
        ((!good[0] || !iq_usable[0]) && ((usable_b && good[1]) || (usable_c && good[2]))));
    assign poor_a = ref_lost;
    assign ref_weak = FAILOVER && (!good[0] || !iq_usable[0] || a_worse);
    // During a short A marker, keep using the aligned mix if a secondary
    // actually contributes. Otherwise try a proven B or C directly.
    wire need_backup;
    reg [1:0] source4;
    // the better of B and C (the lower rq), with a margin against toggling
    wire b_better = source4 == 2'd2 ? rq_s[1] + 10'd24 < rq_s[2] : rq_s[1] <= rq_s[2] + 10'd24;
    wire select_b = need_backup && raw_b_ok && (!raw_c_ok || b_better);
    wire select_c = need_backup && raw_c_ok && !select_b;
    // #36: with A lost and B and C healthy, B is the reference. Once C is
    // aligned to B (align_bc) the mix runs B + C (source 3) instead of the
    // single better one; until then, and during a B or C marker, the failover.
    assign ref_b = FAILOVER && HAS_C && poor_a && usable_b && usable_c && (good[1] || a_worse);
    wire fuse_bc = ref_b && en_c && raw_b_ok && raw_c_ok;
    wire [1:0] automatic_source = fuse_bc ? 2'd3 : select_b ? 2'd1 : select_c ? 2'd2 : 2'd0;
`ifdef TRI_LCD_IQ_DEBUG
    wire [1:0] source_n = trace_force == 0 ? automatic_source : trace_force - 2'd1;
    wire use_combiner = trace_force == 0;
    wire forced_valid = trace_force == 3 ? (HAS_C && avail_c && v3[2]) :
                        trace_force == 2 ? (avail_b && v3[1]) : v3[0];
    assign trace_rq = {2'd0, rq_s[2], rq_s[1], rq_s[0]};
`else
    wire [1:0] source_n = automatic_source;
    wire use_combiner = 1'b1;
`endif
    reg signed [4:0] backup_i3, backup_q3, c_i3_raw, c_q3_raw, cb_i2, cb_q2, cc_i2, cc_q2;
    always @(posedge clk) begin
        cb_i2 <= cb_i1; cb_q2 <= cb_q1; cc_i2 <= cc_i1; cc_q2 <= cc_q1;
        backup_i3 <= cb_i2; backup_q3 <= cb_q2; c_i3_raw <= cc_i2; c_q3_raw <= cc_q2;
    end
    wire signed [4:0] raw_i = source_n == 2'd1 ? backup_i3 : c_i3_raw;
    wire signed [4:0] raw_q = source_n == 2'd1 ? backup_q3 : c_q3_raw;
    // the reference slot: A, or B unrotated when B is the reference (source 3)
    wire fused_b = source_n == 2'd3;
    wire single = source_n == 2'd1 || source_n == 2'd2;
    wire [7:0] wa_eff = fused_b ? (v3[1] ? w_use[1] : 8'd0) : v3[0] ? w_use[0] : 8'd0;
    wire signed [4:0] rf_i3 = fused_b ? backup_i3 : ca_i3, rf_q3 = fused_b ? backup_q3 : ca_q3;
    wire [7:0] wb_eff, wc_eff;
    generate if (FAILOVER) begin : mix
        reg [7:0] w_b, w_c;
        wire [7:0] target_b = en_b ? w_use[1] : 8'd0;
        wire [7:0] target_c = en_c ? w_use[2] : 8'd0;
        always @(posedge clk) begin
            if (rst || !usable_b || poor_a) w_b <= 0;
            else if (run3 && idx3[2:0] == 0 && w_b != target_b)
                w_b <= w_b < target_b ? w_b + 1'b1 : w_b - 1'b1;
            if (rst || !usable_c || (poor_a && !ref_b) || ref_swap) w_c <= 0;
            else if (run3 && idx3[2:0] == 0 && w_c != target_c)
                w_c <= w_c < target_c ? w_c + 1'b1 : w_c - 1'b1;
        end
        assign wb_eff = use_combiner && usable_b && v3[1] ? w_b : 8'd0;
        assign wc_eff = use_combiner && usable_c && v3[2] ? w_c : 8'd0;
    end else begin : no_mix
        assign wb_eff = use_combiner && en_b && v3[1] ? w_use[1] : 8'd0;
        assign wc_eff = use_combiner && en_c && v3[2] ? w_use[2] : 8'd0;
    end endgenerate
    assign need_backup = FAILOVER && (poor_a ||
        (!v3[0] && !(en_b && wb_eff != 8'd0) && !(HAS_C && en_c && wc_eff != 8'd0)));
    assign wts = source4 == 2'd1 ? 24'h00ff00 : source4 == 2'd2 ? 24'hff0000 :
                 source4 == 2'd3 ? {wc_eff, wa_eff, 8'd0} : {wc_eff, wb_eff, wa_eff};
    wire [17:0] a_i, a_q;
    wire [35:0] b_i, b_q, c_i, c_q;
    mul9  u_ai (.a({1'b0, wa_eff}), .b({{4{rf_i3[4]}}, rf_i3}), .y(a_i));
    mul9  u_aq (.a({1'b0, wa_eff}), .b({{4{rf_q3[4]}}, rf_q3}), .y(a_q));
    mul18 u_bi (.a({10'd0, wb_eff}), .b({{5{rb_i3[12]}}, rb_i3}), .y(b_i));
    mul18 u_bq (.a({10'd0, wb_eff}), .b({{5{rb_q3[12]}}, rb_q3}), .y(b_q));
    generate if (HAS_C) begin : pc
    mul18 u_ci (.a({10'd0, wc_eff}), .b({{5{rc_i3[12]}}, rc_i3}), .y(c_i));
    mul18 u_cq (.a({10'd0, wc_eff}), .b({{5{rc_q3[12]}}, rc_q3}), .y(c_q));
    end else begin : nopc
    assign c_i = 36'd0; assign c_q = 36'd0;
    end endgenerate
    reg valid4;
    reg [11:0] run_d;                  // run, carried along zi4 and the CORDIC (below)
    always @(posedge clk) begin
        if (rst) begin
            for (ku = 0; ku < 3; ku = ku + 1) w_use[ku] <= 8'd1;
        end else if (run3 && idx3 == 7'd127 && have_pend) begin
            for (ku = 0; ku < 3; ku = ku + 1) w_use[ku] <= pend[ku];
        end
        source4 <= rst ? 2'd0 : source_n;
        valid4 <= !rst && (
`ifdef TRI_LCD_IQ_DEBUG
                   !use_combiner ? forced_valid :
`endif
                   (wa_eff != 0 || wb_eff != 0 || wc_eff != 0 || source_n != 0));
        zi4 <= single ? $signed({{7{raw_i[4]}}, raw_i, 12'd0}) : $signed({a_i[17:0], 6'd0}) + $signed(b_i[23:0]) + $signed(c_i[23:0]);
        zq4 <= single ? $signed({{7{raw_q[4]}}, raw_q, 12'd0}) : $signed({a_q[17:0], 6'd0}) + $signed(b_q[23:0]) + $signed(c_q[23:0]);
    end

    // ---- combined angle and the Rescue PLL (mrc3_model.rescue50) ----
    reg [10:0] valid_d;
    reg [10:0] source_b_d, source_c_d;
    always @(posedge clk) begin
        valid_d <= {valid_d[9:0], valid4};
        // source 3 (B + C on B) sets both: its own seam against the A-led mix and the singles
        source_b_d <= {source_b_d[9:0], source4[0]};
        source_c_d <= {source_c_d[9:0], source4[1]};
    end
    wire [15:0] phi_raw;
    wire [1:0] phi_src = {source_c_d[10], source_b_d[10]};
`ifdef TRI_LCD_IQ_DEBUG
    always @(posedge clk) trace_code_source <= rst ? 2'd0 : phi_src;
`endif
    reg [1:0] prior_src;
    reg [15:0] phase_bias, last_phi, last_step;
    wire seam = FAILOVER && phi_src != prior_src;
    wire [15:0] phi = seam ? last_phi + last_step : phi_raw + phase_bias;
    always @(posedge clk) begin
        if (rst || !run_d[11]) begin
            phase_bias <= 0; last_phi <= 0; last_step <= 0; prior_src <= 0;
        end else if (FAILOVER) begin
            if (seam) phase_bias <= phi - phi_raw;
            if (valid_d[10]) begin last_phi <= phi; last_step <= phi - last_phi; end
            prior_src <= phi_src;
        end
    end
    cordic_angle #(.W(18), .N(10)) u_phi (.clk(clk), .x_in(zi4[23:6]), .y_in(zq4[23:6]), .ang(phi_raw));
    // run, carried along zi4 (1) and the CORDIC (N + 1 = 11)
    always @(posedge clk) run_d <= rst ? 12'd0 : {run_d[10:0], run3};
    // code table in block RAM (gen_tables.disc_rom: mrc3_model.disc50's arithmetic);
    // the PLL reads it at its step, d = (fo + fo[k-1]) / 4
    reg [15:0] disc [0:1023];
`include "disc_rom.vh"
    // Rescue PLL on phi[15:4] (mrc3_model.rescue50): e = p - th, fo = F/128 + kp e,
    // F += e (kp 1/4) or 4 e (kp 1/2) (saturating, 17 bits), th += fo (all from 0
    // at reset). The table index is (fo + fo[k-1]) / 4 clamped to -512..511.
    reg  [11:0] th;
    reg  signed [16:0] F;
    reg  signed [11:0] fo_r;
    reg         wide;
    wire signed [11:0] e  = phi[15:4] - th;
    wire signed [11:0] fo = (F >>> 7) + (wide ? (e >>> 1) : (e >>> 2));
    wire signed [17:0] e_in = wide ? $signed({{4{e[11]}}, e, 2'b00}) : $signed({{6{e[11]}}, e});
    wire signed [17:0] Fn = F + e_in;
    wire signed [12:0] fs = fo + fo_r;
    wire        [9:0]  fi = fs[12:11] == 2'b01 ? 10'h1ff : fs[12:11] == 2'b10 ? 10'h200 : fs[11:2];
    reg  [15:0] pq;
    always @(posedge clk) pq <= disc[fi];
    wire        run_phi = run_d[11];
    // Adaptive gain: sum |e| over 2048 samples; wide -> narrow at once above
    // KP_HI, narrow -> wide after KP_HOLD quiet blocks in a row below KP_LO.
    // KP_LO = 214 << 11, KP_HI = 150 << 11: written out on the mean's bits, no
    // 23-bit comparators.
    localparam [3:0]  KP_HOLD = 4'd8;
`ifdef TRI_LCD_IQ_DEBUG
    wire [1:0] kp_sel = trace_kp == 0 ? KPA[1:0] : trace_kp == 1 ? 2'd0 : trace_kp == 2 ? 2'd2 : 2'd1;
`else
    wire [1:0] kp_sel = KPA[1:0];
`endif
    reg  [22:0] e_acc;
    reg  [10:0] e_cnt;
    reg  [3:0]  quiet;
    // e_acc + |e|: the negation's + 1 is the adder's carry in
    wire [23:0] e_sum_c = {e_acc, 1'b1} + {11'd0, e ^ {12{e[11]}}, e[11]};
    wire [22:0] e_sum = e_sum_c[23:1];
    wire [11:0] e_mean = e_sum[22:11];
    wire e_ge_214 = (|e_mean[11:8]) || ((&e_mean[7:6]) && (e_mean[5] || (e_mean[4] && (e_mean[3] || (&e_mean[2:1])))));
    wire e_ge_150 = (|e_mean[11:8]) || (e_mean[7] && ((|e_mean[6:5]) || (e_mean[4] && (e_mean[3] || (&e_mean[2:1])))));
    wire e_quiet = !e_ge_214;                                                  // e_sum < KP_LO
    wire e_noisy = e_ge_150 && (e_mean != 12'd150 || (|e_sum[10:0]));          // e_sum > KP_HI
    always @(posedge clk) begin
        if (rst) begin
            th <= 12'd0; F <= 17'sd0; fo_r <= 12'sd0;
            wide <= KPA == 2; e_acc <= 0; e_cnt <= 0; quiet <= 0;
        end else if (run_phi) begin
            th <= th + fo;
            F <= Fn[17] != Fn[16] ? {Fn[17], {16{~Fn[17]}}} : Fn[16:0];
            fo_r <= fo;
            e_cnt <= e_cnt + 1'b1;
            e_acc <= &e_cnt ? 23'd0 : e_sum;
            if (&e_cnt) begin
                if (kp_sel == 2'd0) wide <= 1'b0;
                else if (kp_sel == 2'd2) wide <= 1'b1;
                else if (wide) begin
                    if (e_noisy) begin wide <= 1'b0; quiet <= 0; end
                end else if (e_quiet) begin
                    if (quiet == KP_HOLD - 1) wide <= 1'b1;
                    else quiet <= quiet + 1'b1;
                end else quiet <= 0;
            end
        end
    end
    always @(posedge clk) code <= rst ? 6'd25 : pq[5:0];
`ifdef TRI_LCD_IQ_DEBUG
    // bits 0-5 (folded, unclipped) are not measured by this combiner: 0; bit 12 the PLL's kp 1/2
    assign trace_quality = {14'd0, a_worse, poor_a, source4, 1'b0, wide, good, iq_usable, 6'd0};
`endif
endmodule
`default_nettype wire
