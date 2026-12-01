// Triversity: chroma.v alone on recorded codes and line counter; outputs of
// clocks K0..K1 to out.txt (run_chroma_tb.py compares with hw_decode).
`timescale 1ns/1ps
module tb_chroma;
    reg clk = 0, rst = 1;
    always #12.5 clk = ~clk;
    reg [5:0]  code = 0; reg [11:0] hc = 12'd1; reg pal = 0, line_sync = 1, vhold = 0;
    reg [5:0] next_code;
    reg [14:0] next_timing;
    wire [9:0] y8u; wire signed [9:0] ug, vg;
    chroma u_c (.clk(clk), .rst(rst), .code(code), .hc(hc), .pal(pal), .line_sync(line_sync), .vhold(vhold), .y8u(y8u), .ug(ug), .vg(vg));
    integer n, k0, k1, f, fc, fh, cyc = 0;
    initial begin
        if (!$value$plusargs("n=%d", n)) n = 1000;
        if (!$value$plusargs("k0=%d", k0)) k0 = 0;
        if (!$value$plusargs("k1=%d", k1)) k1 = 1000;
        fc = $fopen("code.hex", "r"); fh = $fopen("hcpal.hex", "r");
        f = $fopen("out.txt", "w");
        #100 rst = 0;
    end
    always @(posedge clk) if (!rst) begin
        if (cyc < n) begin
            if ($fscanf(fc, "%h", next_code) != 1 || $fscanf(fh, "%h", next_timing) != 1)
                $fatal(1, "truncated chroma stimulus at clock %0d", cyc);
            code <= next_code; {vhold, line_sync, pal, hc} <= next_timing;
        end
        cyc <= cyc + 1;
        // outputs now belong to the cycle with inputs cyc - 1
        if (cyc - 1 >= k0 && cyc - 1 < k1) $fwrite(f, "%0d %0d %0d %0d\n", cyc - 1, y8u, ug, vg);
        if (cyc == n) begin $fclose(f); $finish; end
    end
endmodule
