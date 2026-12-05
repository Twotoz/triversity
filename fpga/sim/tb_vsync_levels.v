// Check slicer headroom and the NTSC output chroma filter.
`timescale 1ns/1ps
module tb_vsync_levels;
    reg clk = 0, rst = 1;
    always #12.5 clk = ~clk;
    reg [5:0] code = 6'd25;
    reg ans = 0;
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
        $finish;
    end
endmodule
