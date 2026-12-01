// Exercise NTSC tracking with a clock offset, one wrong burst, and a real
// phase step that affects both the burst and picture.
`timescale 1ns/1ps
module tb_chroma_burst;
    reg clk = 0, rst = 1;
    always #12.5 clk = ~clk;
    reg [5:0] code = 0;
    reg [11:0] hc = 0;
    wire signed [9:0] u, v;
    integer ppm, clocks = 0, line = 0, sum_u = 0, sum_v = 0;
    integer ref_u, ref_v;
    real phase, phase_step, value, hue_error;

    chroma dut (.clk(clk), .rst(rst), .code(code), .hc(hc), .pal(1'b0),
                .line_sync(1'b1), .vhold(1'b0), .y8u(), .ug(u), .vg(v));

    initial begin
        if (!$value$plusargs("ppm=%d", ppm)) ppm = 100;
        repeat (8) @(negedge clk);
        rst = 0;
    end

    always @(posedge clk) if (!rst && hc == 312) begin
        if (line == 140 || line == 150 || line == 151) begin
            if (dut.reject_phase !== 1'b1 || dut.track !== 1'b0)
                $fatal(1, "line %0d: unconfirmed NTSC phase step was accepted", line);
        end
        if (line == 152 || line == 216) begin
            if (dut.track !== 1'b1)
                $fatal(1, "line %0d: NTSC phase reacquisition failed", line);
        end
    end

    always @(negedge clk) if (!rst) begin
        if (hc >= 700 && hc < 1600) begin
            sum_u = sum_u + $signed(u);
            sum_v = sum_v + $signed(v);
        end
        if (hc == 2541) begin
            if (line == 110) begin
                ref_u = sum_u; ref_v = sum_v;
                if (sum_u == 0 && sum_v == 0) $fatal(1, "clean NTSC has no colour");
            end
            if ((line > 110 && line <= 141) ||
                (line >= 184 && line <= 205) || line >= 250) begin
                if (sum_u == 0 && sum_v == 0) $fatal(1, "line %0d lost colour", line);
                hue_error = $atan2(1.0 * sum_v * ref_u - 1.0 * sum_u * ref_v,
                                   1.0 * sum_u * ref_u + 1.0 * sum_v * ref_v);
                if (hue_error < -0.05236 || hue_error > 0.05236)
                    $fatal(1, "line %0d: hue error %f radians", line, hue_error);
            end
            if (((line >= 145 && line < 149) || (line >= 206 && line < 216)) && (sum_u != 0 || sum_v != 0))
                $fatal(1, "line %0d: colour present before reliable bursts returned", line);
            hc = 0; line = line + 1; sum_u = 0; sum_v = 0;
        end else hc = hc + 1'b1;

        clocks = clocks + 1;
        phase_step = line >= 216 ? 3.141592653589793 :
                     line >= 150 ? 1.570796326794897 : 0.0;
        phase = 6.283185307179586 * (3.5795454545454545 / 40.0) *
                (1.0 + ppm * 1e-6) * clocks + phase_step;
        value = 20.0;
        if (hc >= 216 && hc < 320 && line != 145 && !(line >= 206 && line < 216))
            value = 20.0 - 8.0 * $sin(phase + (line == 140 ? 1.570796326794897 : 0.0));
        else if (hc >= 380 && hc < 2300)
            value = 32.0 + 8.0 * $sin(phase + 0.785398163397448);
        code = $rtoi(value + 0.5);
        if (line == 260) begin
            $display("NTSC burst recovery PASS at %0d ppm", ppm);
            $finish;
        end
    end
endmodule
