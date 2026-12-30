// Align the three independent sample clocks before the carrier phase tracker.
// Search the same captured FM modulation at every candidate delay. The full
// search is shared by B and C; in lock, measure only the nearby positions.
`default_nettype none
module align_bc #(parameter HAS_C = 1) (
    input  wire       clk_b, clk_c,
    input  wire [7:0] raw_b_in, raw_c_in,   // captured in clk_b / clk_c
    input  wire       clk_a,
    input  wire       rst_a,
    input  wire       ref_lost,              // independent evidence of an A fade; keep the FIFO moving
    input  wire       ref_weak,              // A's quality poor or clearly under another branch: a missing
                                             // peak is A's noise, not a bad delay; hold the branch
    input  wire       ref_b,                 // A lost, B the reference (mrc3_core, #36): B holds its
                                             // delay and C is aligned against B instead of A
    input  wire [7:0] raw_a,                // current A sample (clk_a)
    output wire [7:0] raw_a_d,              // A delayed to the centre of the search range
    output wire [7:0] raw_b, raw_c,
    output wire       en_b, en_c,
    output wire       b_alive, c_alive,
    output wire [5:0] lag_b, lag_c
);
    // ---- per C5: buffer, write pointer into clk_a, alive, read taps ----
    wire [5:0] wps [0:1];
    reg  [5:0] rp [0:1];
    wire [7:0] tm [0:1], t0 [0:1], tp [0:1];
    wire [1:0] alive;
    genvar s;
    generate for (s = 0; s < 1 + HAS_C; s = s + 1) begin : st
        wire       wclk = s == 0 ? clk_b : clk_c;
        wire [7:0] din  = s == 0 ? raw_b_in : raw_c_in;
        reg  [7:0] mem [0:63];
        integer    mi;
        initial for (mi = 0; mi < 64; mi = mi + 1) mem[mi] = 8'd0;
        reg  [5:0] wp = 6'd0, wp_gray = 6'd0;
        always @(posedge wclk) begin
            mem[wp] <= din;
            wp      <= wp + 6'd1;
            wp_gray <= (wp + 6'd1) ^ ((wp + 6'd1) >> 1);
        end
        reg [5:0] g1 = 6'd0, g2 = 6'd0, wq = 6'd0, wq_prev;
        reg [6:0] still; reg al;
        wire [5:0] bin = {g2[5], g2[5] ^ g2[4], ^g2[5:3], ^g2[5:2], ^g2[5:1], ^g2[5:0]};
        always @(posedge clk_a) begin
            g1 <= wp_gray; g2 <= g1; wq <= bin; wq_prev <= wq;
            if (rst_a) begin still <= 7'd0; al <= 1'b0; end
            else if (wq == wq_prev) begin
                if (still != 7'd127) still <= still + 7'd1;
                if (still >= 7'd63) al <= 1'b0;
            end else begin still <= 7'd0; al <= 1'b1; end
        end
        assign wps[s] = wq; assign alive[s] = al;
        // lags -1, 0, +1: one read port at rp + 1 and a shift register (as align_b)
        reg [7:0] bm = 8'd0, b0 = 8'd0, bp = 8'd0;
        wire [5:0] next_rp = rp[s] + 6'd1;
        always @(posedge clk_a) begin bp <= mem[next_rp]; b0 <= bp; bm <= b0; end
        assign tm[s] = bm; assign t0[s] = b0; assign tp[s] = bp;
    end
    if (!HAS_C) begin : no_c
        assign wps[1] = 0;
        assign alive[1] = 0;
        assign tm[1] = 0;
        assign t0[1] = 0;
        assign tp[1] = 0;
    end
    endgenerate
    reg [7:0] a_history [0:31];
    integer a_init;
    initial for (a_init = 0; a_init < 32; a_init = a_init + 1)
        a_history[a_init] = 8'd0;
    reg [4:0] aw = 0;
    wire [4:0] a_read = aw + 5'd1;
    reg [7:0] a1 = 8'd0;
    always @(posedge clk_a) begin
        a_history[aw] <= raw_a;
        a1 <= a_history[a_read];
        aw <= a_read;
    end
    assign raw_a_d = a1;
    assign raw_b = t0[0]; assign raw_c = t0[1];
    assign b_alive = alive[0]; assign c_alive = alive[1];


    localparam START = 3'd0, WARM = 3'd1, SNAP = 3'd2, SCAN = 3'd3,
               SAVE = 3'd4, REVIEW = 3'd5, DECIDE = 3'd6;
    localparam [5:0] CENTRE = 6'd28, LAST = 6'd56;
    reg [2:0] state;
    reg sel, full_search;
    reg [1:0] en, positioned, unmute;
    reg [5:0] previous_delay [0:1];
    reg [3:0] short_searches [0:1];
    reg [1:0] misses [0:1];
    reg [2:0] slip_count [0:1];
    wire [1:0] advance, hold, slip;
    reg [10:0] quiet [0:1];     // let the combiner's weight ramp down before a coarse seek
    wire [5:0] fill [0:1];
    assign fill[0] = wps[0] - rp[0];
    assign fill[1] = wps[1] - rp[1];
    wire [1:0] at_edge, signal_lost;
    assign at_edge[0] = fill[0] < 6'd3 || fill[0] > 6'd61;
    assign at_edge[1] = fill[1] < 6'd3 || fill[1] > 6'd61;
    // B as the reference (ref_b, #36): B keeps the delay it had (or the one
    // it has on entry) and follows the clock drift like an aligned branch;
    // only C is searched, against B. B's verified delay against A survives
    // the hold, so a C aligned to B is aligned to A when B was. Without that
    // C is dropped on the way back and both are acquired against A again.
    wire bref = HAS_C && ref_b;
    reg  bref_r = 1'b0, b_kept = 1'b0;
    reg  [1:0] agree = 2'd0;                 // searches in a row that found the same delay against B
    wire [1:0] track = {en[1], en[0] | bref};
    genvar lane;
    generate for (lane = 0; lane < 2; lane = lane + 1) begin : drift
        wire [6:0] buffered = {1'b0, fill[lane]};
        wire [6:0] target = {1'b0, previous_delay[lane]};
        assign advance[lane] = buffered > target;
        assign hold[lane] = target > buffered;
        assign slip[lane] = track[lane] && (&slip_count[lane]) &&
                            (advance[lane] || hold[lane]);
    end endgenerate
    // the reference the delays are measured against: A, or B while A is lost
    wire [7:0] ref_tap = bref ? t0[0] : a1;
    genvar witness;
    generate for (witness = 0; witness < 1 + HAS_C; witness = witness + 1) begin : carrier
        align_carrier_valid u_valid (
            .clk(clk_a), .rst(rst_a || !en[witness] || (bref && witness == 0)),
            .a({ref_tap[7], ref_tap[3]}), .b({t0[witness][7], t0[witness][3]}),
            .lost(signal_lost[witness])
        );
    end endgenerate
    if (!HAS_C) assign signal_lost[1] = 1'b0;
    wire searching = !ref_lost || bref;
    wire start = state == START && alive[sel] && quiet[sel] == 0 && !at_edge[sel] && !(bref && !sel);
    wire decide = state == DECIDE && alive[sel] && !at_edge[sel] && searching;
    assign en_b = en[0]; assign en_c = en[1];
    assign lag_b = fill[0]; assign lag_c = fill[1];

    wire signed [7:0] sig_a, sig_other;
    wire marker_a, marker_other;
    align_fm_signature u_sa (.clk(clk_a), .raw(ref_tap), .shape(sig_a), .marker(marker_a));
    align_fm_signature u_sb (.clk(clk_a), .raw(t0[sel]), .shape(sig_other), .marker(marker_other));

    // Score every candidate against the same 51.2 us snapshot during
    // acquisition and wide verification. Short tracking uses 25.6 us.
    // Four-sample spacing in the sums leaves lags at single-sample resolution.
    (* ram_style = "block" *) reg signed [7:0] history_a [0:2047], history_b [0:2047];
    reg [10:0] sample;
    reg [5:0] snapshot_delay;
    reg interrupted;
    reg [5:0] candidate, peak_at, review_at;
    reg [10:0] index;
    wire [10:0] snap_end = full_search ? 11'd2047 : 11'd1023;
    wire [10:0] scan_end = snap_end - 11'd35;
    wire [10:0] other_index = index + {5'b0, candidate} - 11'd28;
    reg signed [7:0] read_a, read_b;
    reg signed [24:0] scores [0:56];
    reg signed [24:0] xy, peak, runner_up, centre_score;
    reg [24:0] xx, yy, peak_power, centre_power;
    wire [24:0] power = xx + yy;
    wire issue = state == SCAN && index <= scan_end;
    reg read_valid, product_valid, read_last, product_last;
    wire [17:0] product, power_a, power_b;
    reg signed [15:0] product_q;
    reg [15:0] pa_q, pb_q;

    always @(posedge clk_a) begin
        if (state == SNAP) begin
            history_a[sample] <= sig_a;
            history_b[sample] <= sig_other;
        end
        if (issue) begin
            read_a <= history_a[index];
            read_b <= history_b[other_index];
        end
        read_valid <= issue;
        read_last <= index == scan_end;
        product_valid <= read_valid;
        product_last <= read_last;
        product_q <= product[15:0]; pa_q <= power_a[15:0]; pb_q <= power_b[15:0];
        if (state != SCAN) begin xy <= 0; xx <= 0; yy <= 0; end
        else if (product_valid) begin
            xy <= xy + {{9{product_q[15]}}, product_q};
            xx <= xx + {9'd0, pa_q};
            yy <= yy + {9'd0, pb_q};
        end
        if (state == SAVE) scores[candidate] <= xy;
    end
    wire [8:0] ma = {read_a[7], read_a}, mb = {read_b[7], read_b};
    mul9 u_xy (.a(ma), .b(mb), .y(product));
    mul9 u_xx (.a(ma), .b(ma), .y(power_a));
    mul9 u_yy (.a(mb), .b(mb), .y(power_b));

    wire outside_peak = ({1'b0, review_at} + 7'd2 < {1'b0, peak_at}) ||
                        ({1'b0, peak_at} + 7'd2 < {1'b0, review_at});
    wire [5:0] last = full_search ? LAST : CENTRE + 6'd2;
    wire peak_ok = peak > $signed(peak_power >> 3);
    wire [24:0] peak_margin = (peak_power >> 7) + (peak_power >> 9) + (peak_power >> 10);
    wire clear_peak = peak_ok && peak - runner_up > $signed(peak_margin);
    wire centre_ok = centre_score > $signed(centre_power >> 4);
    // The FIFO can drift while scoring the snapshot. Express the winning
    // position as a distance behind the synchronized writer at capture time.
    wire [6:0] desired_delay = {1'b0, snapshot_delay} + 7'd28 - {1'b0, peak_at};
    wire delay_ok = desired_delay >= 7'd4 && desired_delay <= 7'd60;
    wire [6:0] prev_delay = {1'b0, previous_delay[sel]};
    wire confirmed = desired_delay <= prev_delay + 7'd2 && prev_delay <= desired_delay + 7'd2;
    wire large_change = desired_delay > prev_delay + 7'd3 || prev_delay > desired_delay + 7'd3;

    // a change of reference restarts any search in progress
    always @(posedge clk_a) begin
        bref_r <= !rst_a && bref;
        // B entered as an A-aligned branch and kept its place throughout
        if (rst_a || (bref && at_edge[0])) b_kept <= 1'b0;
        else if (bref && !bref_r) b_kept <= en[0];
    end
    wire ref_change = bref != bref_r;
    always @(posedge clk_a) begin
        if (rst_a || !searching || ref_change) begin state <= START; sel <= bref; end
        else if (state != START && (!alive[sel] || at_edge[sel])) begin
            state <= START;
            if (HAS_C) sel <= bref | ~sel;
        end else case (state)
            START: if (start) begin
                full_search <= !en[sel] || (&short_searches[sel]);
                state <= WARM; sample <= 0;
            end else if (HAS_C) sel <= bref | ~sel;
            WARM: begin
                sample <= sample + 1'b1;
                if (sample == 11'd191) begin sample <= 0; interrupted <= 0; state <= SNAP; end
            end
            SNAP: begin
                sample <= sample + 1'b1;
                if (sample == {1'b0, snap_end[10:1]}) snapshot_delay <= fill[sel];
                if (marker_a || marker_other || slip[sel]) interrupted <= 1;
                if (sample == snap_end) begin
                    if (interrupted || marker_a || marker_other || slip[sel]) begin
                        state <= START;
                        if (HAS_C) sel <= bref | ~sel;
                    end else begin
                        candidate <= full_search ? 6'd0 : CENTRE - 6'd2;
                        peak <= 0; peak_power <= 0; peak_at <= CENTRE;
                        centre_score <= 0; centre_power <= 0;
                        index <= 11'd32; state <= SCAN;
                    end
                end
            end
            SCAN: begin
                if (issue) index <= index + 11'd4;
                if (product_valid && product_last) state <= SAVE;
            end
            SAVE: begin
                if (xy > peak) begin peak <= xy; peak_power <= power; peak_at <= candidate; end
                if (candidate == CENTRE) begin centre_score <= xy; centre_power <= power; end
                if (candidate == last) begin
                    review_at <= 0; runner_up <= 0;
                    state <= full_search ? REVIEW : DECIDE;
                end else begin
                    candidate <= candidate + 1'b1; index <= 11'd32; state <= SCAN;
                end
            end
            REVIEW: begin
                if (outside_peak && scores[review_at] > runner_up) runner_up <= scores[review_at];
                review_at <= review_at + 1'b1;
                if (review_at == LAST) state <= DECIDE;
            end
            DECIDE: begin state <= START; if (HAS_C) sel <= bref | ~sel; end
            default: state <= START;
        endcase
    end

    integer k;
    always @(posedge clk_a) for (k = 0; k < 2; k = k + 1) begin
        if (rst_a || !alive[k]) begin
            rp[k] <= wps[k] - 6'd32;
            en[k] <= 0; positioned[k] <= 0; unmute[k] <= 0; previous_delay[k] <= 0;
            short_searches[k] <= 0; misses[k] <= 0; quiet[k] <= 0; slip_count[k] <= 0;
        end else begin
            rp[k] <= rp[k] + 1'b1;
            // Track relative clock drift even while the other receiver is
            // being measured. The verified delay is separate from FIFO fill.
            if (!track[k] || !(advance[k] || hold[k]) || slip[k]) slip_count[k] <= 0;
            else slip_count[k] <= slip_count[k] + 1'b1;
            if (slip[k]) rp[k] <= advance[k] ? rp[k] + 6'd2 : rp[k];
            if (quiet[k] != 0) quiet[k] <= quiet[k] - 1'b1;
            if (unmute[k] && quiet[k] == 1) begin en[k] <= 1; unmute[k] <= 0; end
            if (k == 1 && (ref_change ? (bref ? !en[0] : !b_kept) : bref && at_edge[0])) begin
                // C's delay was measured against a B that was not aligned to A
                // (or B lost its place): fade C out and search it again
                if (en[k]) quiet[k] <= 11'd2047;
                en[k] <= 0; positioned[k] <= 0; unmute[k] <= 0;
                short_searches[k] <= 0; misses[k] <= 0;
            end else if (k == 0 && bref) begin
                // B is the reference: its delay holds, the drift is followed (slip)
                // entering unaligned: hold the tap where it is (no picture shift)
                if (!bref_r && !en[k]) previous_delay[k] <= fill[k];
                if (at_edge[k]) begin rp[k] <= wps[k] - 6'd32; previous_delay[k] <= 6'd32; end
            end else if ((ref_lost && !bref) || at_edge[k] || signal_lost[k]) begin
                if (at_edge[k]) rp[k] <= wps[k] - 6'd32;
                if (en[k]) quiet[k] <= 11'd2047;
                en[k] <= 0; positioned[k] <= 0; unmute[k] <= 0;
                short_searches[k] <= 0; misses[k] <= 0;
            end else if (searching && start && sel == k && !en[k] && !positioned[k]) begin
                rp[k] <= wps[k] - 6'd32;
            end else if (decide && sel == k) begin
                if (!en[k]) begin
                    if (clear_peak && delay_ok) begin
                        rp[k] <= wps[k] + 6'd1 - desired_delay[5:0];
                        positioned[k] <= 1;
                        previous_delay[k] <= desired_delay[5:0];
                        // Against B (both may be weak) the peak is broad: the runner-up
                        // reaches ~95 % (sim +10 dB) and at +6 dB the peak wanders
                        // over the whole range, so the old two agreeing searches
                        // passed by chance (C fused 11 samples off: video RMSE 3.0
                        // against 1.2 for B alone). Ask for three in a row.
                        agree <= !(positioned[k] && confirmed) ? 2'd0 : (&agree) ? agree : agree + 1'b1;
                        if (positioned[k] && confirmed && (!bref || agree != 0)) begin
                            // Let the retimed samples reach the combiner through
                            // the in-band marker receiver's 129-clock delay.
                            quiet[k] <= 11'd160;
                            unmute[k] <= 1;
                        end
                    end else agree <= 2'd0;
                end else if (full_search && clear_peak && delay_ok && large_change) begin
                    // A better distant peak: fade out before changing which sample
                    // the combiner sees. Reacquire on a fresh snapshot afterwards.
                    en[k] <= 0; positioned[k] <= 0; quiet[k] <= 11'd2047;
                    misses[k] <= 0; short_searches[k] <= 0;
                end else if (centre_ok || (peak_ok && delay_ok && !large_change)) begin
                    misses[k] <= 0;
                    short_searches[k] <= full_search ? 0 : short_searches[k] + 1'b1;
                    if (full_search && clear_peak && delay_ok && confirmed)
                        previous_delay[k] <= desired_delay[5:0];
                end else if (!ref_weak || bref) begin
                    misses[k] <= misses[k] + 1'b1;
                    if (misses[k] == 2) begin
                        en[k] <= 0; positioned[k] <= 0; quiet[k] <= 11'd2047;
                        misses[k] <= 0; short_searches[k] <= 0;
                    end
                end
            end
        end
    end
endmodule

// The 3-bit I/Q constellation needs only a 64-entry phase table. Taking a
// phase difference and removing its running mean rejects constant carrier
// error without attenuating the slower image modulation as much.
module align_fm_signature (
    input wire clk,
    input wire [7:0] raw,
    output wire signed [7:0] shape,
    output wire marker
);
    function [5:0] angle;
        input [5:0] iq;
        case (iq)
            6'd0: angle = 6'd8;
            6'd1: angle = 6'd13;
            6'd2: angle = 6'd14;
            6'd3: angle = 6'd15;
            6'd4: angle = 6'd49;
            6'd5: angle = 6'd50;
            6'd6: angle = 6'd51;
            6'd7: angle = 6'd56;
            6'd8: angle = 6'd3;
            6'd9: angle = 6'd8;
            6'd10: angle = 6'd10;
            6'd11: angle = 6'd12;
            6'd12: angle = 6'd52;
            6'd13: angle = 6'd54;
            6'd14: angle = 6'd56;
            6'd15: angle = 6'd61;
            6'd16: angle = 6'd2;
            6'd17: angle = 6'd6;
            6'd18: angle = 6'd8;
            6'd19: angle = 6'd10;
            6'd20: angle = 6'd54;
            6'd21: angle = 6'd56;
            6'd22: angle = 6'd58;
            6'd23: angle = 6'd62;
            6'd24: angle = 6'd1;
            6'd25: angle = 6'd4;
            6'd26: angle = 6'd6;
            6'd27: angle = 6'd8;
            6'd28: angle = 6'd56;
            6'd29: angle = 6'd58;
            6'd30: angle = 6'd60;
            6'd31: angle = 6'd63;
            6'd32: angle = 6'd31;
            6'd33: angle = 6'd28;
            6'd34: angle = 6'd26;
            6'd35: angle = 6'd24;
            6'd36: angle = 6'd40;
            6'd37: angle = 6'd38;
            6'd38: angle = 6'd36;
            6'd39: angle = 6'd33;
            6'd40: angle = 6'd30;
            6'd41: angle = 6'd26;
            6'd42: angle = 6'd24;
            6'd43: angle = 6'd22;
            6'd44: angle = 6'd42;
            6'd45: angle = 6'd40;
            6'd46: angle = 6'd38;
            6'd47: angle = 6'd34;
            6'd48: angle = 6'd29;
            6'd49: angle = 6'd24;
            6'd50: angle = 6'd22;
            6'd51: angle = 6'd20;
            6'd52: angle = 6'd44;
            6'd53: angle = 6'd42;
            6'd54: angle = 6'd40;
            6'd55: angle = 6'd35;
            6'd56: angle = 6'd24;
            6'd57: angle = 6'd19;
            6'd58: angle = 6'd18;
            6'd59: angle = 6'd17;
            6'd60: angle = 6'd47;
            6'd61: angle = 6'd46;
            6'd62: angle = 6'd45;
            default: angle = 6'd40;
        endcase
    endfunction
    reg [5:0] ph0 = 0, ph1 = 0, ph2 = 0;
    reg signed [5:0] d0 = 0, d1 = 0, d2 = 0, d3 = 0;
    reg signed [7:0] f0 = 0, f1 = 0, f2 = 0, f3 = 0;
    reg signed [9:0] smooth = 0;
    reg signed [15:0] mean = 0;
    reg [5:0] header_run = 0;
    // 600 clocks after a header, an LFSR (XNOR, from 0): MARKER_END is its state after 600 steps
    localparam [9:0] MARKER_END = 10'h2d4;
    reg [9:0] marker_left = MARKER_END;
    wire header_word = {raw[7:5], raw[3:1]} == 6'h38;
    wire header_held = header_run == 6'd48;
    wire signed [15:0] centred = $signed({{6{smooth[9]}}, smooth}) - (mean >>> 5);
    assign shape = centred[10:3];
    assign marker = header_held || marker_left != MARKER_END;
    always @(posedge clk) begin
        ph0 <= angle({raw[7:5], raw[3:1]}); ph1 <= ph0; ph2 <= ph1;
        d0 <= ph0 - ph2; d1 <= d0; d2 <= d1; d3 <= d2;
        f0 <= $signed({{2{d0[5]}}, d0}) + $signed({{2{d1[5]}}, d1}) +
              $signed({{2{d2[5]}}, d2}) + $signed({{2{d3[5]}}, d3});
        f1 <= f0; f2 <= f1; f3 <= f2;
        smooth <= $signed({{2{f0[7]}}, f0}) + $signed({{2{f1[7]}}, f1}) +
                     $signed({{2{f2[7]}}, f2}) + $signed({{2{f3[7]}}, f3});
        mean <= mean + centred;
        // Only the in-band marker header, not a steady video porch.
        if (!header_word) header_run <= 0;
        else if (!header_held) header_run <= header_run + 1'b1;
        if (header_held) marker_left <= 10'd0;
        else if (marker_left != MARKER_END) marker_left <= {marker_left[8:0], ~(marker_left[9] ^ marker_left[6])};
    end
endmodule

// A fast carrier witness only revokes a previously verified delay. In
// particular it does not make a delay eligible, since a shared carrier can
// correlate even at the wrong sample time. Both lanes are checked while
// the modulation matcher searches or verifies the other lane.
module align_carrier_valid (
    input wire clk, rst,
    input wire [1:0] a, b,   // I and Q sign bits
    output wire lost
);
    // The conjugate product of two quadrant vectors is one of +1, -1,
    // +j, -j after normalizing by two. Limit the integration to 32 samples
    // so a difference in carrier frequency has little time to rotate it.
    wire same_i = a[1] == b[1], same_q = a[0] == b[0];
    wire real_axis = same_i == same_q;
    wire signed [6:0] re = !real_axis ? 7'sd0 : same_i ? 7'sd1 : -7'sd1;
    wire signed [6:0] im = real_axis ? 7'sd0 : a[0] == b[1] ? 7'sd1 : -7'sd1;
    reg signed [6:0] xr, xi;
    reg [9:0] count;
    reg [10:0] mag_sum;
    reg started;
    reg [1:0] miss;
    wire [6:0] abs_r = xr[6] ? -xr : xr, abs_i = xi[6] ? -xi : xi;
    wire [6:0] magnitude = abs_r > abs_i ? abs_r + (abs_i >> 1) : abs_i + (abs_r >> 1);
    wire [10:0] total_mag = mag_sum + {4'd0, magnitude};
    // The largest possible sum is 1024. Revoke eligibility after three
    // consecutive weak windows. The FM matcher grants it independently.
    wire weak_carrier = total_mag <= 11'd384;
    assign lost = miss == 2'd3;

    always @(posedge clk) begin
        if (rst) begin
            count <= 0; started <= 0;
            xr <= 0; xi <= 0; mag_sum <= 0; miss <= 0;
        end else begin
            count <= count + 1'b1;
            if (count[4:0] == 0) begin
                xr <= re; xi <= im;
                if (count == 0) begin
                    if (started) miss <= weak_carrier ? miss + 1'b1 : 2'd0;
                    started <= 1;
                    mag_sum <= 0;
                end else mag_sum <= total_mag;
            end else begin
                xr <= xr + re;
                xi <= xi + im;
            end
        end
    end
endmodule

`default_nettype wire
