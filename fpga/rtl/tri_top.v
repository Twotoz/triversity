// Triversity: FPGA top level, Sipeed Tang Nano 20K (GW2AR-LV18QN88C8/I7).
// Three XIAO ESP32-C5 with c5/ send the top three bits of their I and Q
// plus their 40 MHz PARLIO RX clock (D0..D6, README wiring table); the FPGA
// aligns them, combines them before demodulation (mrc3_core.v), demodulates,
// and shows the picture in colour on the 800x480 RGB LCD with an OSD menu.
// Clock domains: the IQ/video path on C5 A's clock (clk_a, 40 MHz), the LCD,
// menu and link on a PLL clock from the 27 MHz crystal (33.75 MHz), so the
// menu and screen keep running without C5 A.
// Buttons: S1 (pin 88) DOWN, S2 (pin 87) SELECT (held: close), so the menu works without
// C5 A's buttons (with the Exit item); the menu buttons on C5 A
// arrive as markers. Menu Record records to the TF card (dvr.v, in the DVR=1 build).
// Adapted from the Tripleversity work in C5VRX
// (https://github.com/Twotoz/C5VRX, hardware_experiments/tang9k_dual).
`default_nettype none
`ifdef TRI_HQDVR
`define TRI_SDRAM
`endif
`ifdef TRI_HDMI90
`define TRI_SDRAM
`define TRI_FBUF
`endif
`ifdef TRI_LCDBUF
`define TRI_SDRAM
`define TRI_FBUF
`endif
// Build options (fpga/build.sh sets them): TRI_HQDVR the HQ DVR, TRI_NO_C without
// C5 C, TRI_LIVEUI the live-view OSD (hq_ui.v) instead of the menu, TRI_SEGFONT
// 7-segment glyphs from logic, TRI_HMAPCALC the aspect column map computed,
// TRI_HDMI90 (with TRI_HDMI, without TRI_HQDVR) HDMI at ~90 Hz from a field buffer in the SDRAM,
// TRI_LCDBUF (LCD, without TRI_HQDVR) the LCD on fixed timing from the same buffer, ~3 ms behind the camera
module tri_top (
    input  wire       xtal,          // 27 MHz
    input  wire       key_s1,        // Tang S1, active high (pressed = 1): DOWN (menu)
    input  wire       key_s2,        // Tang S2, active high: SELECT
    input  wire       a_clk, b_clk, c_clk,
    input  wire [6:1] a_d, b_d, c_d, // XIAO pads D1..D6
    output wire       link_tx,       // to D10 of all three C5s (inverted UART)
    output wire       log_tx,        // live status to the PC: the Tang Nano's USB serial (log_uart.v)
`ifdef TRI_LCD_IQ_DEBUG
    input wire        log_rx,        // diagnostic controls from the USB serial bridge
`endif
`ifdef TRI_HDMI
    output wire       tmds_clk_p, tmds_clk_n, tmds_d0_p, tmds_d0_n, tmds_d1_p, tmds_d1_n, tmds_d2_p, tmds_d2_n,
`else
    output wire       lcd_clk, lcd_de, lcd_hs, lcd_vs, lcd_bl,
    output wire [4:0] lcd_r,
    output wire [5:0] lcd_g,
    output wire [4:0] lcd_b,
`endif
    output wire       sd_cs, sd_sck, sd_mosi,   // TF card, SPI mode (DVR)
    input  wire       sd_miso
`ifdef TRI_SDRAM
    ,                                           // the GW2AR's built-in SDRAM (field buffers of the HQ DVR / the 90 Hz output)
    output wire        O_sdram_clk, O_sdram_cke, O_sdram_cs_n, O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [3:0]  O_sdram_dqm,
    inout  wire [31:0] IO_sdram_dq
`endif
);
    // the C5 clocks on the global clock network (BUFG)
    wire a_gclk, b_gclk, c_gclk;
    BUFG u_ga (.I(a_clk), .O(a_gclk));
    BUFG u_gb (.I(b_clk), .O(b_gclk));
    BUFG u_gc (.I(c_clk), .O(c_gclk));
    // pads -> raw word {I sign, I2, I1, Q sign, Q2, Q1} = {D3, D4, D5, D1, D2, D6}
    function [5:0] word; input [6:1] d; word = {d[3], d[4], d[5], d[1], d[2], d[6]}; endfunction
    function [7:0] nib; input [5:0] r; nib = {r[5:3], 1'b0, r[2:0], 1'b0}; endfunction   // align_b's nibbles
    // ---- LCD clock: 27 MHz * 5 / 4 = 33.75 MHz (VCO 540 MHz) ----
    wire clk_lcd, pll_lock;
`ifdef TRI_HDMIBUF
    // HDMI from the field buffer at the standard 480p60 / 576p50 timing: the HDMI clock below
    localparam UI_HZ = 27000000;
    wire clk_tmds;
    rPLL #(.FCLKIN("27"), .IDIV_SEL(0), .FBDIV_SEL(4), .ODIV_SEL(4), .DEVICE("GW2AR-18C")) u_pll (
        .CLKIN(xtal), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0), .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0), .CLKOUT(clk_tmds), .LOCK(pll_lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3());
    CLKDIV #(.DIV_MODE("5")) u_pdiv (.CLKOUT(clk_lcd), .HCLKIN(clk_tmds), .RESETN(pll_lock), .CALIB(1'b0));
`elsif TRI_HDMI90
    // 90 Hz HDMI: 27 MHz * 9 = 243 MHz TMDS bit clock (VCO 972 MHz; both edges: 486 Mbit/s), / 5 = 48.6 MHz pixels
    localparam UI_HZ = 48600000;
    wire clk_tmds;
    rPLL #(.FCLKIN("27"), .IDIV_SEL(0), .FBDIV_SEL(8), .ODIV_SEL(4), .DEVICE("GW2AR-18C")) u_pll (
        .CLKIN(xtal), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0), .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0), .CLKOUT(clk_tmds), .LOCK(pll_lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3());
    CLKDIV #(.DIV_MODE("5")) u_pdiv (.CLKOUT(clk_lcd), .HCLKIN(clk_tmds), .RESETN(pll_lock), .CALIB(1'b0));
`elsif TRI_HDMI
    // HDMI: 27 MHz * 5 = 135 MHz TMDS bit clock (both edges: 270 Mbit/s), / 5 = the 27 MHz pixel clock
    localparam UI_HZ = 27000000;
    wire clk_tmds;
    rPLL #(.FCLKIN("27"), .IDIV_SEL(0), .FBDIV_SEL(4), .ODIV_SEL(4), .DEVICE("GW2AR-18C")) u_pll (
        .CLKIN(xtal), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0), .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0), .CLKOUT(clk_tmds), .LOCK(pll_lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3());
    CLKDIV #(.DIV_MODE("5")) u_pdiv (.CLKOUT(clk_lcd), .HCLKIN(clk_tmds), .RESETN(pll_lock), .CALIB(1'b0));
`else
    localparam UI_HZ = 33750000;
    rPLL #(.FCLKIN("27"), .IDIV_SEL(3), .FBDIV_SEL(4), .ODIV_SEL(16), .DEVICE("GW2AR-18C")) u_pll (
        .CLKIN(xtal), .CLKFB(1'b0), .RESET(1'b0), .RESET_P(1'b0), .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .PSDA(4'd0), .DUTYDA(4'd0), .FDLY(4'd0), .CLKOUT(clk_lcd), .LOCK(pll_lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3());
`endif
    // ---- capture on each C5's own clock ----
    // The pads are registered in the I/O cells (IDDR, both edges) and the cleaner
    // edge is picked per C5 (iq_cap.v): a fabric flip-flop let the six bits take
    // different routes, and on the board part of the samples mixed two IQ words.
    wire [5:0] cap_a, cap_b, cap_c; reg [5:0] ra;
    wire [2:0] cap_edge;
    iq_cap u_capa (.clk(a_gclk), .d(word(a_d)), .q(cap_a), .sel(cap_edge[0]), .jumps0(), .jumps1());
    iq_cap u_capb (.clk(b_gclk), .d(word(b_d)), .q(cap_b), .sel(cap_edge[1]), .jumps0(), .jumps1());
    iq_cap u_capc (.clk(c_gclk), .d(word(c_d)), .q(cap_c), .sel(cap_edge[2]), .jumps0(), .jumps1());
    always @(posedge a_gclk) ra <= cap_a;
    // ---- resets ----
    wire rst;
    iq_clock_reset u_iq_reset (.clk_iq(a_gclk), .clk_ui(clk_lcd), .rst(rst));
    reg [1:0] bl2 = 2'b00; reg [15:0] porl = 16'd0;
    wire rst_l = ~porl[15];
    always @(posedge clk_lcd) begin
        bl2 <= {bl2[0], pll_lock};
        if (!bl2[1]) porl <= 16'd0; else if (!porl[15]) porl <= porl + 16'd1;
    end
    // ---- alignment of B and C to A ----
    wire [7:0] a_al1, a_al2, b_al, c_al;
    wire       en_b, en_c, b_alive, c_alive, ref_lost, ref_weak, ref_b;
    wire [5:0] lag_b, lag_c;
`ifdef TRI_NO_C
    // the HQ DVR build fuses two C5s (Diversity): C5 C's logic makes room for the JPEG encoder
    align_b u_alb (.clk_b(b_gclk), .raw_b_in(nib(cap_b)), .clk_a(a_gclk), .rst_a(rst), .ref_lost(ref_lost), .raw_a(nib(ra)),
                   .raw_a_d(a_al1), .raw_b(b_al), .en_b(en_b), .b_alive(b_alive), .lag(lag_b));
    assign a_al2 = 8'd0; assign c_al = 8'd0; assign en_c = 1'b0; assign c_alive = 1'b0;
    assign lag_c = 6'd0;
`else
    // one alignment engine shared by B and C (align_bc.v)
    align_bc u_albc (.clk_b(b_gclk), .clk_c(c_gclk), .raw_b_in(nib(cap_b)), .raw_c_in(nib(cap_c)), .clk_a(a_gclk), .rst_a(rst),
                     .ref_lost(ref_lost), .ref_weak(ref_weak), .ref_b(ref_b), .raw_a(nib(ra)), .raw_a_d(a_al1), .raw_b(b_al), .raw_c(c_al), .en_b(en_b), .en_c(en_c),
                     .b_alive(b_alive), .c_alive(c_alive), .lag_b(lag_b), .lag_c(lag_c));
    assign a_al2 = a_al1;
`endif
    // ---- markers: detect, decode, delay the IQ past them ----
    wire [5:0]  a_m, b_m, c_m;
    wire        va, vb, vc, ev_a, ev_b, ev_c;
    wire [15:0] pl_a, pl_b, pl_c;
    marker_rx u_mka (.clk(a_gclk), .rst(rst), .raw({a_al1[7:5], a_al1[3:1]}), .raw_d(a_m), .valid_d(va), .ev(ev_a), .payload(pl_a), .count());
    marker_rx u_mkb (.clk(a_gclk), .rst(rst), .raw({b_al[7:5], b_al[3:1]}),   .raw_d(b_m), .valid_d(vb), .ev(ev_b), .payload(pl_b), .count());
`ifdef TRI_NO_C
    assign c_m = 6'd0; assign vc = 1'b0; assign ev_c = 1'b0; assign pl_c = 16'd0;
`else
    marker_rx u_mkc (.clk(a_gclk), .rst(rst), .raw({c_al[7:5], c_al[3:1]}),   .raw_d(c_m), .valid_d(vc), .ev(ev_c), .payload(pl_c), .count());
`endif
`ifdef TRI_LITE
    // LCD-TRIDVR: only C5 A's markers reach the UI (its three buttons, the channel at start-up):
    // no per-C5 queue, so C5 B and C's payload decode is left out. Their IQ delay and valid flags stay.
    reg        mk_tog = 1'b0; reg [1:0] mk_src = 2'd3; reg [15:0] mk_pl = 16'd0;
    always @(posedge a_gclk) begin
        if (rst) begin mk_tog <= 1'b0; mk_src <= 2'd3; mk_pl <= 16'd0; end
        else if (ev_a) begin mk_tog <= ~mk_tog; mk_src <= 2'd0; mk_pl <= pl_a; end
    end
`else
    reg        mk_tog = 1'b0; reg [1:0] mk_src = 2'd3; reg [15:0] mk_pl = 16'd0;
    // Queue one outstanding marker per C5. Simultaneous acknowledgements
    // must survive, with enough spacing for the toggle crossing into clk_lcd.
    reg [2:0] mk_pending;
    reg [15:0] mk_hold [0:2];
    reg [2:0] mk_wait;
    wire [1:0] mk_next = mk_pending[0] ? 2'd0 : mk_pending[1] ? 2'd1 : 2'd2;
    wire mk_send = mk_wait == 0 && |mk_pending;
    wire [2:0] mk_new = {ev_c, ev_b, ev_a};
    always @(posedge a_gclk) begin
        if (rst) begin
            mk_pending <= 3'd0; mk_wait <= 3'd0; mk_tog <= 1'b0; mk_src <= 2'd3; mk_pl <= 16'd0;
        end else begin
            mk_pending <= (mk_pending & ~(mk_send ? 3'b001 << mk_next : 3'b000)) | mk_new;
            if (ev_a) mk_hold[0] <= pl_a;
            if (ev_b) mk_hold[1] <= pl_b;
            if (ev_c) mk_hold[2] <= pl_c;
            if (mk_wait != 0) mk_wait <= mk_wait - 1'b1;
            if (mk_send) begin
                mk_wait <= 3'd7; mk_tog <= ~mk_tog; mk_src <= mk_next; mk_pl <= mk_hold[mk_next];
            end
        end
    end
`endif
    // ---- Signal page switches (menu, LCD clock) into the IQ clock: {noise filter, -, -, adapt, -, keep lock} ----
    wire [5:0] sg_l; reg [5:0] sg_m, sg_a;
    assign sg_l[1] = 1'b0; assign sg_l[4:3] = 2'd0;
    always @(posedge a_gclk) begin sg_m <= sg_l; sg_a <= sg_m; end
    // ---- combine and demodulate ----
    wire       dvr_l, lg_l;
    wire [1:0] mode_l;                     // 0 Single (A), 1 Diversity (A+B), 2 Triversity (menu)
    reg  [3:0] mode_s;
    always @(posedge a_gclk) mode_s <= {mode_s[1:0], mode_l};
    wire       use_b = mode_s[3:2] != 2'd0, use_c = mode_s[3:2] == 2'd2;
    wire [5:0] code;
    wire [23:0] lg_w; wire [1:0] ans_lev;
`ifdef TRI_LCD_IQ_DEBUG
    wire [1:0] trace_force, trace_code_source, trace_kp;
    wire [31:0] trace_quality, trace_rq, trace_burst, trace_colour, trace_position, trace_buffer;
    wire trace_line_tick, trace_filter;
`endif
`ifdef TRI_NO_C
    mrc3_core #(.HAS_C(0), .FAILOVER(1)) u_core (
`else
    mrc3_core #(.FAILOVER(1)) u_core (
`endif
                      .clk(a_gclk), .rst(rst), .raw_a(a_m), .raw_b(b_m), .raw_c(c_m),
                      .en_b(en_b & b_alive & use_b), .en_c(en_c & c_alive & use_c),
                      .avail_b(b_alive & use_b), .avail_c(c_alive & use_c), .va(va), .vb(vb), .vc(vc), .code(code), .ref_lost(ref_lost), .ref_weak(ref_weak), .ref_b(ref_b), .wts(lg_w)
`ifdef TRI_LCD_IQ_DEBUG
                      , .trace_force(trace_force), .trace_kp(trace_kp), .trace_quality(trace_quality), .trace_rq(trace_rq),
                        .trace_code_source(trace_code_source)
`endif
                      );
    // ---- video timing and line capture ----
    wire        wr_en, line_tog, field_tog, pal, locked;
    wire [10:0] wr_addr; wire [15:0] wr_data; wire [7:0] wr_gray; wire [8:0] line_info; wire line_skip; wire [15:0] sync_q; wire wide, fields_real; wire [6:0] fps_real, fps_pred; wire [15:0] gain_k8;
    wire        d_valid, d_fstart, d_parity; wire [9:0] d_x; wire [8:0] d_line; wire [7:0] d_y, d_cb, d_cr;
`ifdef TRI_IQTRACE
    wire [31:0] field_trace;
`endif
    vid_sync u_vs (.clk(a_gclk), .rst(rst), .code(code), .keep_lock(sg_a[0]), .adapt(sg_a[2]), .ans(sg_a[5]), .ans_lev(ans_lev), .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data), .wr_gray(wr_gray),
                   .line_tog(line_tog), .line_info(line_info), .line_skip(line_skip), .field_tog(field_tog), .pal(pal), .locked(locked), .sync_q(sync_q), .wide(wide), .fields_real(fields_real), .fps_real(fps_real), .fps_pred(fps_pred), .gain_k8(gain_k8),
                   .d_valid(d_valid), .d_x(d_x), .d_line(d_line), .d_y(d_y), .d_cb(d_cb), .d_cr(d_cr), .d_fstart(d_fstart), .d_parity(d_parity)
`ifdef TRI_IQTRACE
                   , .field_trace(field_trace)
`endif
`ifdef TRI_LCD_IQ_DEBUG
                   , .trace_line_tick(trace_line_tick), .trace_position(trace_position),
                     .trace_burst(trace_burst), .trace_colour(trace_colour)
`endif
                   );
    // ---- DVR: every second field to TRIDVR.BIN on the TF card (MODE DVR) ----
    wire [1:0] dvr_state;
`ifdef TRI_HQDVR
    // HQ DVR: every field as a 720-wide colour JPEG (dvr_hq.v, HQDVR=1 fpga/build.sh)
    localparam HAS_DVR = 1;
    // link log (menu Record: On / Log): the newest marker values per C5 (C/N,
    // flags bits 0..3, signal; fpga_link.h types 3, 4, 6) and the receiver's state
`ifdef TRI_LITE
    // no link log in this build (the UI never asks for it): the record's data are constant
    wire [135:0] lg_data = 136'd0;
`else
    reg [23:0] mkv [0:2];                  // per C5 {signal 8, flags 4, C/N 12}
    integer mi; initial for (mi = 0; mi < 3; mi = mi + 1) mkv[mi] = 24'd0;
    wire [2:0]  mk_ev = {ev_c, ev_b, ev_a};
    wire [15:0] mk_p [0:2]; assign mk_p[0] = pl_a; assign mk_p[1] = pl_b; assign mk_p[2] = pl_c;
    always @(posedge a_gclk) for (mi = 0; mi < 3; mi = mi + 1) if (mk_ev[mi]) case (mk_p[mi][15:12])
        4'd3: mkv[mi][11:0]  <= mk_p[mi][11:0];
        4'd4: mkv[mi][15:12] <= mk_p[mi][3:0];
        4'd6: mkv[mi][23:16] <= mk_p[mi][7:0];
        default: ;
    endcase
    reg [5:0] ch_m, ch_a; always @(posedge a_gclk) begin ch_m <= channel; ch_a <= ch_m; end
    wire [135:0] lg_data = {mkv[2], mkv[1], mkv[0],                            // bytes 8 .. 16
                            mode_s[3:2], sg_a,                                 // 7: mode, Signal switches
                            ans_lev, ch_a,                                     // 6: noise level, channel
                            sync_q,                                            // 4, 5
                            fields_real, 1'b1, c_alive, b_alive, en_c, en_b, locked, pal, // 3: flags (bit 6: Rescue PLL, always)
                            lg_w};                                             // 0 .. 2: weights A, B, C
`endif
    dvr_hq u_dvr (.clk(a_gclk), .rst(rst), .rec(dvr_l), .lg(lg_l), .lg_data(lg_data), .d_valid(d_valid), .d_x(d_x), .d_line(d_line), .d_y(d_y), .d_cb(d_cb),
                  .d_cr(d_cr), .d_fstart(d_fstart), .d_parity(d_parity), .pal(pal), .sd_cs(sd_cs), .sd_sck(sd_sck), .sd_mosi(sd_mosi),
                  .sd_miso(sd_miso), .state(dvr_state), .qi(), .fields(), .dropped(),
                  .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_ras_n(O_sdram_ras_n),
                  .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba),
                  .O_sdram_dqm(O_sdram_dqm), .IO_sdram_dq(IO_sdram_dq));
`elsif TRI_DVR
    localparam HAS_DVR = 1;
    dvr u_dvr (.clk(a_gclk), .rst(rst), .rec(dvr_l), .px_we(wr_en), .px_addr(wr_addr), .px_data(wr_gray),
               .field_tog(field_tog), .pal(pal), .sd_cs(sd_cs), .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso),
               .state(dvr_state), .frames(), .dropped());
`else
    // the default build leaves the DVR out (logic for the colour decoder): DVR=1 fpga/build.sh
    localparam HAS_DVR = 0;
    assign sd_cs = 1'b1; assign sd_sck = 1'b0; assign sd_mosi = 1'b1; assign dvr_state = 2'd0;
`endif
    wire [10:0] lb_raddr; wire [15:0] lb_rdata;
`ifdef TRI_FBUF
    // 90 Hz HDMI / buffered LCD: every field into the SDRAM, the display reads the newest one or
    // races the one coming in (fbuf.v)
    wire fb_frame, fb_fetch, fb_done; wire [8:0] fb_line; wire signed [7:0] sh_h, sh_r; wire signed [5:0] sh_v;
`ifdef TRI_LCDBUF
    fbuf #(.WPL(400), .RACE_N(24), .RACE_P(24), .SMOOTH(0)) u_fb (.clk(a_gclk),
               .mode_p(2'd1),                                      // Camera: frames locked to the fields
`else
    // HDMI90: Free / Camera; Smooth (motion.v) is left out, the build did not place (LUT4 85 %)
    fbuf #(.SMOOTH(0)) u_fb (.clk(a_gclk), .mode_p(hz90),
`endif
               .rst(rst), .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data), .line_tog(line_tog), .line_info(line_info), .line_skip(line_skip), .locked(locked),
               .field_tog(field_tog), .pal(pal), .sh_h(sh_h), .sh_r(sh_r), .sh_v(sh_v), .frame_tog_p(fb_frame), .fetch_tog_p(fb_fetch), .fetch_line_p(fb_line), .fetch_done(fb_done),
               .rclk(clk_lcd), .raddr(lb_raddr), .rdata(lb_rdata),
               .O_sdram_clk(O_sdram_clk), .O_sdram_cke(O_sdram_cke), .O_sdram_cs_n(O_sdram_cs_n), .O_sdram_ras_n(O_sdram_ras_n),
               .O_sdram_cas_n(O_sdram_cas_n), .O_sdram_wen_n(O_sdram_wen_n), .O_sdram_addr(O_sdram_addr), .O_sdram_ba(O_sdram_ba),
               .O_sdram_dqm(O_sdram_dqm), .IO_sdram_dq(IO_sdram_dq)
`ifdef TRI_LCD_IQ_DEBUG
               , .trace_buffer(trace_buffer)
`endif
               );
`else
    linebuf u_lb (.wclk(a_gclk), .we(wr_en), .waddr(wr_addr), .wdata(wr_data), .rclk(clk_lcd), .raddr(lb_raddr), .rdata(lb_rdata));
`endif
    // ---- OSD cell RAM {bg, fg, glyph} (menu writes, lcd_out reads) ----
    reg  [11:0] osd [0:2047];
    wire        osd_we; wire [10:0] osd_waddr, osd_raddr; wire [11:0] osd_wdata; reg [11:0] osd_rdata;
    always @(posedge clk_lcd) begin if (osd_we) osd[osd_waddr] <= osd_wdata; osd_rdata <= osd[osd_raddr]; end
    // ---- menu and link ----
    wire o_de, o_hs, o_vs; wire [4:0] o_r, o_b; wire [5:0] o_g; wire [7:0] px_r, px_g, px_b; wire bl_pwm;
    wire [1:0] hmode, hz90; wire boot;
    wire [5:0] channel; wire link_on, g_set, a_set, afc, s_set; wire [2:0] gain_model, menu_t; wire [7:0] f_seq, menu_s;
`ifdef TRI_LCD_IQ_DEBUG
    // Keep the receiver settings already stored by the C5s. The debug
    // controls select only the FPGA's video source and luma noise filter.
    assign mode_l = 2'd2;
    assign {sg_l[5], sg_l[2], sg_l[0]} = {trace_filter, 1'b1, 1'b1};
    assign {dvr_l, lg_l, hmode, hz90, boot, bl_pwm} = {2'd0, 2'd1, 2'd0, 1'b0, 1'b1};
    assign osd_we = 1'b0;
    assign osd_waddr = 0;
    assign osd_wdata = 0;
    assign link_tx = 1'b0;     // inverted UART idle
`else
`ifdef TRI_LIVEUI
    hq_ui #(.CLK_HZ(UI_HZ)) u_menu (
`else
    menu #(.HAS_DVR(HAS_DVR), .CLK_HZ(UI_HZ)) u_menu (
`endif
                 .clk(clk_lcd), .rst(rst_l), .mk_tog_a(mk_tog), .mk_src_a(mk_src), .mk_pl_a(mk_pl), .s1_n(~key_s1), .s2_n(~key_s2),
                 .locked_a(locked), .pal_a(pal), .sync_q_a(sync_q), .dvr_state_a(dvr_state), .wide_a(wide),
                 .mix_w_a(lg_w), .mix_fo_a(ref_lost),
                 .osd_we(osd_we), .osd_waddr(osd_waddr), .osd_wdata(osd_wdata),
                 .dvr(dvr_l), .lg(lg_l), .mode(mode_l), .hmode(hmode), .channel(channel), .link_on(link_on), .g_set(g_set), .a_set(a_set),
                 .gain_model(gain_model), .afc(afc), .f_seq(f_seq), .klock(sg_l[0]), .async_on(sg_l[2]), .nfilt(sg_l[5]), .menu_s(menu_s), .menu_t(menu_t), .s_set(s_set), .hz90(hz90), .boot(boot),
                 .bl_pwm(bl_pwm));
    link_tx #(.CLK_HZ(UI_HZ)) u_link (.clk(clk_lcd), .rst(rst_l), .on(link_on), .channel(channel), .g_set(g_set), .gain_model(gain_model),
                    .a_set(a_set), .afc(afc), .f_seq(f_seq), .s_set(s_set), .menu_s(menu_s), .menu_t(menu_t), .tx(link_tx));
`endif
`ifdef TRI_LCD_IQ_DEBUG
    reg [5:0] clock_a_count = 0, clock_b_count = 0, clock_c_count = 0;
    always @(posedge a_gclk) clock_a_count <= clock_a_count + 1'b1;
    always @(posedge b_gclk) clock_b_count <= clock_b_count + 1'b1;
    always @(posedge c_gclk) clock_c_count <= clock_c_count + 1'b1;
    (* async_reg = "true" *) reg [2:0] edge_meta, edge_sampled;
    always @(posedge a_gclk) begin edge_meta <= cap_edge; edge_sampled <= edge_meta; end
    wire [31:0] trace_mix = {locked, pal, en_c, en_b, ref_lost, ref_weak, trace_code_source, lg_w};
    wire [31:0] trace_align = {13'd0, c_alive, b_alive, vc, vb, edge_sampled, lag_c, lag_b};
    reg [7:0] trace_previous;
    wire [7:0] trace_state = {trace_quality[2:0], trace_code_source, en_c, en_b, locked};
    reg trace_last_mute, trace_last_phase, trace_last_conceal;
    always @(posedge a_gclk) begin
        trace_previous <= rst ? 8'd0 : trace_state;
        if (rst) begin trace_last_mute <= 1'b1; trace_last_phase <= 0; trace_last_conceal <= 0; end
        else if (trace_line_tick) begin
            trace_last_mute <= trace_burst[31];
            trace_last_phase <= trace_burst[27];
            trace_last_conceal <= trace_buffer[21];
        end
    end
    wire [5:0] trace_events = {
        trace_line_tick && trace_buffer[21] && !trace_last_conceal,
        trace_state[7:5] != trace_previous[7:5],
        trace_state[4:1] != trace_previous[4:1],
        trace_state[0] != trace_previous[0],
        trace_line_tick && trace_burst[27] != trace_last_phase,
        trace_line_tick && trace_burst[31] != trace_last_mute
    };
    lcd_iq_debug #(.USB_HZ(UI_HZ), .VERSION(`TRI_VERSION)) u_lcd_debug (
        .clk_iq(a_gclk), .rst_iq(rst), .clk_usb(clk_lcd), .rst_usb(rst_l),
        .clock_bits({clock_c_count[5], clock_b_count[5], clock_a_count[5]}),
        .rx(log_rx), .tx(log_tx), .force_source(trace_force), .kp_mode(trace_kp), .noise_filter(trace_filter),
        .iq_word({trace_code_source, code, c_alive, vc, c_m, b_alive, vb, b_m, 1'b1, va, a_m}),
        .events(trace_events), .line_tick(trace_line_tick),
        .line_words({trace_buffer, trace_mix, trace_burst}),
        .context_words({32'd0, field_trace, 32'd0, {gain_k8, sync_q}, trace_align,
                        trace_rq, trace_quality, trace_mix, trace_buffer, trace_colour, trace_burst, trace_position}),
        .markers({pl_c, pl_b, pl_a}), .marker_valid({ev_c, ev_b, ev_a})
    );
`elsif TRI_IQTRACE
    wire [2:0] trace_flags = {ref_lost, en_c & c_alive & use_c, en_b & b_alive & use_b};
    reg [2:0] trace_previous;
    always @(posedge a_gclk) trace_previous <= rst ? 3'd0 : trace_flags;
    iq_trace u_iq_trace (
        .clk(a_gclk), .rst(rst),
        .field_status(field_trace),
        .fusion_status({3'd0, trace_flags, mode_s[3:2], lg_w}),
        .trigger(trace_flags != trace_previous),
        .samples({ref_lost, vc, c_m, en_c & c_alive & use_c, vb, b_m,
                  en_b & b_alive & use_b, va, a_m}),
        .tx(log_tx)
    );
`elsif TRI_DEBUG
    log_uart #(.CLK_HZ(UI_HZ)) u_log (.clk(clk_lcd), .rst(rst_l), .mk_tog_a(mk_tog), .mk_src_a(mk_src), .mk_pl_a(mk_pl),
                    .locked_a(locked), .pal_a(pal), .fps_real_a(fps_real), .fps_pred_a(fps_pred), .k8_a(gain_k8),
                    .sync_q_a(sync_q), .tx(log_tx));
`else
    assign log_tx = 1'b1;
`endif
    // ---- LCD ----
    lcd_out u_lcd (.clk(clk_lcd), .rst(rst_l), .line_tog_a(line_tog), .line_info_a(line_info), .field_tog_a(field_tog),
                   .locked_a(locked), .pal_a(pal), .hmode(hmode), .boot(boot), .lb_addr(lb_raddr), .lb_data(lb_rdata),
                   .osd_addr(osd_raddr), .osd_cell(osd_rdata),
                   .lcd_de(o_de), .lcd_hs(o_hs), .lcd_vs(o_vs), .lcd_r(o_r), .lcd_g(o_g), .lcd_b(o_b),
                   .px_r(px_r), .px_g(px_g), .px_b(px_b)
`ifdef TRI_LCDBUF
                   , .hz90(2'd1), .sh_h(sh_h), .sh_r(sh_r), .sh_v(sh_v), .frame_tog(fb_frame), .fetch_tog(fb_fetch), .fetch_line(fb_line), .fetch_done_a(fb_done)
`elsif TRI_HDMIBUF
                   , .hz90(2'd0), .sh_h(sh_h), .sh_r(sh_r), .sh_v(sh_v), .frame_tog(fb_frame), .fetch_tog(fb_fetch), .fetch_line(fb_line)
`elsif TRI_HDMI90
                   , .hz90(hz90), .sh_h(sh_h), .sh_r(sh_r), .sh_v(sh_v), .frame_tog(fb_frame), .fetch_tog(fb_fetch), .fetch_line(fb_line)
`endif
                   );
`ifdef TRI_HDMI
    // ---- HDMI: TMDS (blue carries the syncs, active low) and the serialisers ----
    wire [9:0] s0, s1, s2;
    tmds_enc u_t0 (.clk(clk_lcd), .de(o_de), .d(px_b), .c({o_vs, o_hs}), .q(s0));
    tmds_enc u_t1 (.clk(clk_lcd), .de(o_de), .d(px_g), .c(2'b00), .q(s1));
    tmds_enc u_t2 (.clk(clk_lcd), .de(o_de), .d(px_r), .c(2'b00), .q(s2));
    hdmi_phy u_phy (.pclk(clk_lcd), .fclk(clk_tmds), .rst(rst_l), .s0(s0), .s1(s1), .s2(s2),
                    .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d0_p(tmds_d0_p), .tmds_d0_n(tmds_d0_n),
                    .tmds_d1_p(tmds_d1_p), .tmds_d1_n(tmds_d1_n), .tmds_d2_p(tmds_d2_p), .tmds_d2_n(tmds_d2_n));
`else
    assign lcd_clk = clk_lcd; assign lcd_de = o_de; assign lcd_hs = o_hs; assign lcd_vs = o_vs;
    assign lcd_r = o_r; assign lcd_g = o_g; assign lcd_b = o_b; assign lcd_bl = bl_pwm;
`endif
endmodule
`default_nettype wire
