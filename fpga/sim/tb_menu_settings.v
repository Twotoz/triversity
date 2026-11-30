// Triversity: the menu's stored settings (menu.v, c5/main/fpga_link.h).
// Marker 7 loads Keep lock, Adaptive sync, Noise filter, Logo, Aspect, Mode and
// Brightness once and arms the 'S' / 'T' link frames (s_set); a marker 7
// without stored settings only arms them; a second marker 7 is ignored.
// Marker 8 loads the Direct Gain model and AFC without arming 'G' / 'A'.
// python fpga/sim/run_menu_settings_tb.py
`timescale 1ns/1ps
module tb_menu_settings;
    reg clk = 0; always #14.815 clk = ~clk;
    reg rst = 1, mk_tog = 0; reg [1:0] mk_src = 2'd0; reg [15:0] mk_pl = 16'd0;
    wire [7:0] menu_s; wire [2:0] menu_t, gain_model; wire s_set, g_set, a_set, afc, klock, async_on, nfilt; wire [1:0] mode;
    menu #(.CLK_HZ(1000000)) u (.clk(clk), .rst(rst), .mk_tog_a(mk_tog), .mk_src_a(mk_src), .mk_pl_a(mk_pl), .s1_n(1'b1), .s2_n(1'b1),
        .locked_a(1'b1), .pal_a(1'b0), .sync_q_a(16'd0), .dvr_state_a(2'd0), .wide_a(1'b0),
        .osd_we(), .osd_waddr(), .osd_wdata(), .dvr(), .lg(), .mode(mode), .hmode(), .channel(), .link_on(),
        .g_set(g_set), .a_set(a_set), .gain_model(gain_model), .afc(afc), .f_seq(), .klock(klock), .async_on(async_on),
        .nfilt(nfilt), .menu_s(menu_s), .menu_t(menu_t), .s_set(s_set), .hz90(), .boot(), .bl_pwm());
    task mark; input [1:0] src; input [15:0] pl; begin
        @(negedge clk); mk_src = src; mk_pl = pl; repeat (4) @(negedge clk); mk_tog = ~mk_tog; repeat (20) @(negedge clk);
    end endtask
    localparam [4:0] UP = 5'b00001, SELECT = 5'b00010, DOWN = 5'b00100, LONG = 5'b10000;
    task press; input [4:0] button; begin
        mark(2'd0, {4'd1, 7'd0, button});
    end endtask
    integer errs = 0;
    task want; input cond; input [8*48-1:0] what; begin
        if (!cond) begin errs = errs + 1; $display("FAIL %0s: s=%h t=%0d s_set=%b model=%0d afc=%b g_set=%b", what, menu_s, menu_t, s_set, gain_model, afc, g_set); end
    end endtask
    initial begin
        repeat (10) @(negedge clk); rst = 0; repeat (10) @(negedge clk);
        want(menu_s == 8'hBF && menu_t == 3'd7 && !s_set, "defaults, frames not armed");
        // stored: mode 1 (Diversity), aspect 0 (4:3), logo 0, noise filter 1, adaptive 0, keep lock 1; brightness 3
        mark(2'd1, {4'd7, 1'b1, 3'd3, 2'd1, 2'd0, 1'b0, 1'b1, 1'b0, 1'b1});
        want(menu_s == 8'b01_00_0101 && menu_t == 3'd3 && s_set, "marker 7 loaded and armed");
        want(klock && !async_on && nfilt && mode == 2'd1, "the switches follow");
        mark(2'd0, {4'd7, 1'b1, 3'd7, 8'hFF});
        want(menu_s == 8'b01_00_0101 && menu_t == 3'd3, "a second marker 7 is ignored");
        // Ultra, AFC off: shown, 'G' / 'A' not armed (the C5 already has them)
        mark(2'd0, {4'd8, 9'd0, 1'b0, 2'd1});
        want(gain_model == 3'd5 && !afc && !g_set && !a_set, "marker 8 loaded, G / A not armed");
        mark(2'd0, {4'd8, 9'd0, 1'b1, 2'd2});
        want(gain_model == 3'd5 && !afc, "a second marker 8 is ignored");
        // a fresh C5 (nothing stored): marker 7 without bit 11 only arms the frames
        rst = 1; repeat (5) @(negedge clk); rst = 0; repeat (10) @(negedge clk);
        mark(2'd2, {4'd7, 1'b0, 3'd0, 8'h00});
        want(menu_s == 8'hBF && menu_t == 3'd7 && s_set, "nothing stored: defaults kept, armed");
        // Use only UP / DOWN markers from the C5. Wake the boot timer without
        // simulating the whole one-second splash.
        force u.boot_ms = 12'd1000;
        repeat (1100) @(negedge clk);
        release u.boot_ms;
        want(!u.boot && !u.open, "live view before the first hold");
        press(DOWN | LONG);
        want(u.open && u.page == u.ROOT && u.cursor == 0 && !u.edit, "hold down opens menu");
        want(u.slide_shift == 6 && u.slide_from_right, "opening starts right slide");
        want(u.pane == u.TUNE, "channel folder previews its options");
        press(UP);
        want(u.cursor == 6, "up wraps to the last row");
        press(DOWN);
        press(DOWN | LONG);
        want(u.page == u.TUNE && !u.edit, "hold down opens the channel folder");
        press(DOWN | LONG);
        want(u.edit && u.channel == 8, "hold down edits the channel");
        press(UP);
        want(u.channel == 9, "short up changes the value");
        press(UP | LONG);
        want(u.open && !u.edit && u.channel == 9, "hold up leaves live edit");
        press(UP | LONG);
        repeat (2) press(DOWN);
        want(u.page == u.ROOT && u.pane == u.SIGNAL, "Signal previews in the next column");
        press(DOWN | LONG);
        want(u.page == u.SIGNAL && u.cursor == 0 && u.root_cursor == 2, "Signal holds parent focus");
        want(u.slide_shift == 6 && u.slide_from_right, "enter slides in from the right");
        wait (u.slide_panel && u.scan_from_right && u.scan_shift == 6 && u.rc == u.PANEL_LEFT); @(negedge clk);
        want(u.panel_gap, "right slide clips at the leading edge");
        wait (u.slide_panel && u.rc == u.PANEL_LEFT + 7); @(negedge clk);
        want(!u.panel_gap && u.pane_addr == u.template_addr - 6, "right slide translates the template");
        press(DOWN | LONG);
        want(!klock && u.page == u.SIGNAL, "hold down toggles Keep lock");
        press(UP | LONG);
        want(u.open && u.page == u.ROOT && u.cursor == 2, "hold up restores the parent row");
        want(u.slide_shift == 6 && !u.slide_from_right, "back reverses the slide");
        wait (u.slide_panel && !u.scan_from_right && u.scan_shift == 6 && u.rc == u.PANEL_RIGHT); @(negedge clk);
        want(u.panel_gap, "left slide clips at the trailing edge");
        force u.ms = 1'b1;
        repeat (16) @(negedge clk);
        want(u.slide_shift == 4, "slide starts easing");
        repeat (64) @(negedge clk);
        release u.ms;
        want(u.slide_shift == 0, "slide returns to its original columns");
        press(UP | LONG);
        want(!u.open && u.channel == 9, "hold up closes without changing channel");
        press(UP | LONG);
        want(!u.open && u.channel == 9, "hold up in live view does not retune");
        press(SELECT);
        want(u.open && u.page == u.ROOT && u.cursor == 0, "select opens the menu");
        press(SELECT);
        want(u.page == u.TUNE, "select opens the focused folder");
        press(SELECT);
        want(u.edit, "select activates the focused item");
        press(SELECT | LONG);
        want(!u.open && !u.edit, "hold select closes from edit mode");
        if (errs == 0) $display("PASS"); else $display("FAIL (%0d)", errs);
        $finish;
    end
endmodule
