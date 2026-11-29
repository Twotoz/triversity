// The screen clock survives a C5 power cut. Re-arm the video POR without
// disturbing its clock, and let short IQ clock interruptions pass.
`timescale 1ns/1ps
module tb_iq_clock_reset;
    reg source_clk = 0, clk_ui = 0, powered = 1;
    wire clk_iq = source_clk && powered;
    wire rst;
    always #12.5 source_clk = ~source_clk;
    always #14.815 clk_ui = ~clk_ui;
    iq_clock_reset dut (.clk_iq(clk_iq), .clk_ui(clk_ui), .rst(rst));

    initial begin
        #100;
        if (rst !== 1) $fatal(1, "IQ POR not asserted at boot");
        #60000;
        if (rst !== 0) $fatal(1, "IQ POR did not complete");

        @(negedge source_clk) powered = 0;
        #100000;
        if (rst !== 0) $fatal(1, "short clock pause rearmed POR");
        @(negedge source_clk) powered = 1;
        #10000;

        @(negedge source_clk) powered = 0;
        #510000;
        if (rst !== 1) $fatal(1, "IQ POR was not rearmed with clock stopped");
        @(negedge source_clk) powered = 1;
        repeat (2000) @(negedge source_clk);
        if (rst !== 1) $fatal(1, "IQ POR released before the restart wait");
        repeat (120) @(negedge source_clk);
        if (rst !== 0) $fatal(1, "IQ POR stayed asserted after clock recovery");

        @(negedge source_clk) powered = 0;
        #510000;
        if (rst !== 1) $fatal(1, "second power cut did not rearm POR");
        @(negedge source_clk) powered = 1;
        #60000;
        if (rst !== 0) $fatal(1, "second power cut did not recover");
        $display("IQ clock restart PASS");
        $finish;
    end
endmodule
