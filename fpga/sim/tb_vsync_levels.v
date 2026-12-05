// Check slicer headroom and the displayed video filters.
`timescale 1ns/1ps
module tb_vsync_levels;
    reg clk = 0, rst = 1;
    always #12.5 clk = ~clk;
    reg [5:0] code = 6'd25;
    reg ans = 0;
    reg [9:0] y;
    reg signed [9:0] u, v;
    wire locked;
    vid_sync dut (.clk(clk), .rst(rst), .code(code), .keep_lock(1'b0),
                  .adapt(1'b0), .ans(ans), .locked(locked));

    integer line, sample;
    initial begin
        repeat (64) @(negedge clk);
        rst = 0;
        for (line = 0; line < 64; line = line + 1) begin
            for (sample = 0; sample < 2542; sample = sample + 1) begin
                // Sync tip near 256 in the slicer's units, porch near 288.
                code = sample < 184 ? 6'd32 : sample < 360 ? 6'd36 : 6'd40;
                @(negedge clk);
            end
        end
        if (!locked || !dut.lev_n[4] || int'(dut.tip) + int'(dut.porch) < 512)
            $fatal(1, "high-level sync failed: locked=%b levels=%0d tip=%0d porch=%0d slice=%0d",
                   locked, dut.lev_n, dut.tip, dut.porch, dut.slice);
        $display("PASS: locked at tip=%0d porch=%0d slice=%0d", dut.tip, dut.porch, dut.slice);

        force dut.cug = u;
        force dut.cvg = v;
        force dut.pal = 1'b0;
        force dut.colour_muted = 1'b0;
        u = 10'sd100;
        v = -10'sd100;
        #1;
        if (dut.show_u !== u || dut.show_v !== v) $fatal(1, "Noise filter off is not a bypass");
        ans = 1;
        repeat (160) @(negedge clk);
        if (dut.show_u !== 10'sd96 || dut.show_v !== -10'sd96)
            $fatal(1, "settled colour U=%0d V=%0d", dut.show_u, dut.show_v);
        u = 10'sd3;
        v = -10'sd3;
        repeat (160) @(negedge clk);
        if (dut.show_u !== 10'sd0 || dut.show_v !== 10'sd0) $fatal(1, "coring failed");
        u = 10'sd24;
        v = -10'sd24;
        repeat (160) begin
            u = -u;
            v = -v;
            @(negedge clk);
            if (dut.show_u !== 10'sd0 || dut.show_v !== 10'sd0) $fatal(1, "neutral pixel picked up colour noise");
        end
        u = 10'sd100;
        v = -10'sd100;
        repeat (160) @(negedge clk);
        force dut.colour_muted = 1'b1;
        #1;
        if (dut.show_u !== 10'sd0 || dut.show_v !== 10'sd0) $fatal(1, "mute leaked filter history");
        @(negedge clk);
        force dut.colour_muted = 1'b0;
        #1;
        if (dut.show_u !== 10'sd0 || dut.show_v !== 10'sd0) $fatal(1, "stale colour after mute");
        force dut.pal = 1'b1;
        #1;
        if (dut.show_u !== u || dut.show_v !== v) $fatal(1, "PAL is not a bypass");
        $display("PASS: NTSC chroma settles, cores near neutral, and clears on mute; PAL and Off bypass");

        force dut.ny = y;
        force dut.nlev = 0;
        y = 10'd1023;
        wait (dut.luma_fir === 1'b1);
        repeat (12) @(negedge clk);
        if (dut.pixel_y !== 10'd1023) $fatal(1, "luma FIR lost DC gain at full scale");
        y = 10'd512;
        repeat (12) @(negedge clk);
        y = 10'd712;
        u = 10'sd120;
        for (sample = 0; sample <= 8; sample = sample + 1) begin
            #1;
            case (sample)
                0, 8: if (dut.pixel_y !== 10'd562) $fatal(1, "luma FIR outer tap");
                4: if (dut.pixel_y !== 10'd612) $fatal(1, "luma FIR center tap");
                default: if (dut.pixel_y !== 10'd512) $fatal(1, "unexpected luma tap");
            endcase
            if (dut.conceal_y !== (sample == 4 ? 10'd712 : 10'd512))
                $fatal(1, "concealment must see the original center sample");
            if (dut.pixel_u !== (sample == 4 ? 10'sd120 : 10'sd100))
                $fatal(1, "chroma misaligned to luma");
            @(negedge clk);
            y = 10'd512;
            u = 10'sd100;
        end
        // A 5 MHz ripple changes sign every four clocks. The FIR should
        // cancel it completely on this otherwise flat luma patch.
        for (sample = 0; sample < 32; sample = sample + 1) begin
            y = sample[2] ? 10'd480 : 10'd544;
            #1;
            if (sample >= 8 && dut.pixel_y !== 10'd512) $fatal(1, "5 MHz ripple survived");
            @(negedge clk);
        end
        force dut.nlev = 2'd1;
        wait (dut.luma_fir === 1'b0);
        #1;
        if (dut.pixel_y !== y || dut.pixel_delay !== 0) $fatal(1, "existing ANS smoothing must bypass the FIR");
        force dut.nlev = 0;
        wait (dut.luma_fir === 1'b1);
        ans = 0;
        wait (dut.luma_fir === 1'b0);
        #1;
        if (dut.pixel_y !== y || dut.pixel_delay !== 0) $fatal(1, "Noise filter off is not a luma bypass");
        $display("PASS: luma impulse, chroma alignment, DC gain, ripple rejection and both bypasses");
        $finish;
    end
endmodule
