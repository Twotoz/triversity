// C5VRX by Twotoz and the C5VRX contributors: TANG9K_DUAL vectoring CORDIC.
// Angle of (x, y) in 2^-16 turns, bit-exact with mrc_model.cordic_angle:
// a 180-degree pre-rotation for x < 0, then N shift-add steps (arithmetic
// shifts). Fully pipelined: one result per clock, latency N + 1.
`default_nettype none
module cordic_angle #(
    parameter W = 18,             // input width; |x|,|y| < 2^(W-3) keeps the gain growth inside
    parameter N = 10              // steps (mrc_model.CORDIC_ITERS)
) (
    input  wire                clk,
    input  wire signed [W-1:0] x_in,
    input  wire signed [W-1:0] y_in,
    output wire        [15:0]  ang
);
`include "tables.vh"
    reg signed [W-1:0] xs [0:N];
    reg signed [W-1:0] ys [0:N];
    wire               pos [0:N];

    // 180-degree pre-rotation for x < 0: 0 - v or 0 + v on one carry chain
    wire neg = x_in[W-1];
    wire [W-1:0] x0, y0;
    addsub #(W) u_x0 (.a({W{1'b0}}), .b(x_in), .sub(neg), .y(x0));
    addsub #(W) u_y0 (.a({W{1'b0}}), .b(y_in), .sub(neg), .y(y0));
    always @(posedge clk) begin
        xs[0] <= x0;
        ys[0] <= y0;
    end

    genvar i;
    generate
        for (i = 0; i < N; i = i + 1) begin : step
            assign pos[i] = ys[i] > 0;
            wire signed [W-1:0] ysh = ys[i] >>> i, xsh = xs[i] >>> i;
            // x + y, y - x (positive) or x - y, y + x (non-positive).
            wire [W-1:0] xn, yn;
            addsub #(W) u_x (.a(xs[i]), .b(ysh), .sub(~pos[i]), .y(xn));
            addsub #(W) u_y (.a(ys[i]), .b(xsh), .sub(pos[i]), .y(yn));
            always @(posedge clk) begin
                xs[i+1] <= xn;
                ys[i+1] <= yn;
            end
        end
    endgenerate

    generate
        if (N == 10) begin : grouped_angle
            // The vectoring decisions do not depend on the angle sum. Use
            // two five-bit lookups of the same signed atan terms, then add
            // once on the last vectoring clock.
            function [15:0] angle_sum;
                input [4:0] direction;
                input integer offset;
                integer k;
                begin
                    angle_sum = 16'd0;
                    for (k = 0; k < 5; k = k + 1)
                        if (direction[4-k]) angle_sum = angle_sum + atan_lut(offset + k);
                        else angle_sum = angle_sum - atan_lut(offset + k);
                end
            endfunction
            (* ram_style = "logic" *) reg [15:0] leading [0:31];
            (* ram_style = "logic" *) reg [10:0] trailing [0:31];  // signed sum in [-631, 631]
            integer j;
            initial for (j = 0; j < 32; j = j + 1) begin
                leading[j] = angle_sum(j[4:0], 0);
                trailing[j] = angle_sum(j[4:0], 5);
            end
            wire [3:0] direction [0:9];
            assign direction[0] = 4'd0;
            assign direction[5] = 4'd0;
            reg [4:0] quadrant;
            reg [15:0] prefix [5:9];
            reg [15:0] result;
            for (i = 0; i < 4; i = i + 1) begin : collect
                reg [3:0] lead_bits, trail_bits;
                always @(posedge clk) begin
                    lead_bits <= {direction[i][2:0], pos[i]};
                    trail_bits <= {direction[i+5][2:0], pos[i+5]};
                    prefix[i+6] <= prefix[i+5];
                end
                assign direction[i+1] = lead_bits;
                assign direction[i+6] = trail_bits;
            end
            wire [10:0] suffix = trailing[{direction[9], pos[9]}];
            always @(posedge clk) begin
                quadrant <= {quadrant[3:0], neg};
                prefix[5] <= leading[{direction[4], pos[4]}] ^ {quadrant[4], 15'd0};
                result <= prefix[9] + {{5{suffix[10]}}, suffix};
            end
            assign ang = result;
        end else begin : serial_angle_sum
            reg [15:0] phase [0:N];
            always @(posedge clk) phase[0] <= {neg, 15'd0};
            for (i = 0; i < N; i = i + 1) begin : step
                wire [15:0] next_phase;
                addsub #(16) u_a (.a(phase[i]), .b(atan_lut(i)), .sub(~pos[i]), .y(next_phase));
                always @(posedge clk) phase[i+1] <= next_phase;
            end
            assign ang = phase[N];
        end
    endgenerate
endmodule
`default_nettype wire
