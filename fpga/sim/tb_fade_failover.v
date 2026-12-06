`timescale 1ns/1ps
module tb_fade_failover;
    parameter FAILOVER = 1;
    reg clk = 0, rst = 1;
    reg [20:0] stimulus [0:524287], sample = 0;
    wire [7:0] a, b, c;
    wire en_b, en_c, alive_b, alive_c, ref_lost, ref_weak, ref_b;
    wire [5:0] code;
    wire [2:0] valid = sample[20:18];
    integer k, n;
    always #12.5 clk = ~clk;

    function [7:0] nib;
        input [5:0] r;
        nib = {r[5:3], 1'b0, r[2:0], 1'b0};
    endfunction
    align_bc align (.clk_a(clk), .clk_b(clk), .clk_c(clk), .rst_a(rst),
                    .ref_lost(ref_lost), .ref_weak(ref_weak), .ref_b(ref_b), .raw_a(nib(sample[5:0])),
                    .raw_b_in(nib(sample[11:6])), .raw_c_in(nib(sample[17:12])),
                    .raw_a_d(a), .raw_b(b), .raw_c(c), .en_b(en_b), .en_c(en_c),
                    .b_alive(alive_b), .c_alive(alive_c), .lag_b(), .lag_c());
    mrc3_core #(.FAILOVER(FAILOVER)) dut (
        .clk(clk), .rst(rst), .raw_a({a[7:5], a[3:1]}),
        .raw_b({b[7:5], b[3:1]}), .raw_c({c[7:5], c[3:1]}),
        .en_b(en_b), .en_c(en_c), .avail_b(alive_b), .avail_c(alive_c),
        .va(valid[0]), .vb(valid[1]), .vc(valid[2]),
        .code(code), .ref_lost(ref_lost), .ref_weak(ref_weak), .ref_b(ref_b), .wts());
    initial if (!$test$plusargs("marker_backup")) begin
        if (!$value$plusargs("n=%d", n)) $fatal(1, "missing sample count");
        $readmemh("fade.hex", stimulus, 0, n - 1);
        repeat (4) @(negedge clk);
        rst = 0;
        for (k = 0; k < n; k = k + 1) begin
            sample = stimulus[k];
            @(negedge clk);
            $display("%03x", {en_c, en_b, dut.source4, code});
        end
        $finish;
    end

    generate if (FAILOVER) begin : marker_backup
        task check_source;
            input [1:0] expected;
            input [255:0] scenario;
            begin
                @(negedge clk);
                if (dut.source4 !== expected || dut.valid4 !== 1'b1)
                    $fatal(1, "%0s: expected valid source %0d, got %0d (valid=%b)",
                           scenario, expected, dut.source4, dut.valid4);
            end
        endtask

        initial if ($test$plusargs("marker_backup")) begin
            repeat (4) @(negedge clk);
            rst = 0;
            // Hold the quality and alignment decisions at the marker boundary.
            force dut.v3 = 3'b110;
            force dut.good = 3'b111;
            force dut.a_worse = 1'b0;
            force alive_b = 1'b1;
            force alive_c = 1'b1;

            force en_b = 1'b1;
            force en_c = 1'b0;
            force dut.mix.w_b = 8'd64;
            force dut.mix.w_c = 8'd0;
            force dut.iq_usable = 3'b101;
            check_source(2'd2, "rejected B, unaligned C");

            force dut.iq_usable = 3'b111;
            check_source(2'd0, "aligned B carries the mix");

            force dut.mix.w_b = 8'd0;
            force dut.good = 3'b101;
            check_source(2'd2, "aligned B has zero weight");

            force en_b = 1'b0;
            force en_c = 1'b1;
            force dut.mix.w_c = 8'd64;
            force dut.good = 3'b111;
            force dut.iq_usable = 3'b011;
            check_source(2'd1, "rejected C, unaligned B");

            force dut.v3 = 3'b111;
            @(negedge clk);
            check_source(2'd0, "A resumes after the marker");
            $display("PASS: marker backup selection");
            $finish;
        end
    end endgenerate
endmodule
