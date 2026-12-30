// Triversity: capture of one C5's six IQ pads in the I/O cells, both clock edges,
// with the edge picked automatically.
// Each pad goes into an IDDR clocked by that C5's own sample clock, so every bit
// is registered at the pin with the same delay (a fabric flip-flop let the six
// bits take different routes: on the board a part of the samples mixed bits of
// two IQ words). The IDDR gives the pad as seen at both clock edges; per edge a
// counter takes the samples whose I and Q sign bits both flip (rare in a real
// FM signal: ~1 in 10^4 in a C5 snapshot, tens of percent when the edge falls in
// a data transition) over 2^16 clocks, and the edge with fewer is used. The
// choice changes only when the other edge is clearly better (fewer than half),
// so a noisy channel does not make it hop. One counter decides that: the chosen
// edge's flips less twice the other's, above 0 at the window's end. The window
// is an LFSR through all 2^16 states (XNOR, the all-ones state linked in).
`default_nettype none
module iq_cap (
    input  wire       clk,          // the C5's sample clock (pad)
    input  wire [5:0] d,            // word() order: {I sign, I2, I1, Q sign, Q2, Q1}
    output reg  [5:0] q,            // the chosen edge's sample, registered on clk
    output reg        sel           // 0: edge of Q0, 1: edge of Q1
);
    wire [5:0] q0, q1;
    genvar k;
    generate for (k = 0; k < 6; k = k + 1) begin : g
        IDDR u (.D(d[k]), .CLK(clk), .Q0(q0[k]), .Q1(q1[k]));
    end endgenerate
    reg [5:0] p0 = 6'd0, p1 = 6'd0, r0 = 6'd0, r1 = 6'd0;
    reg [15:0] win = 16'd0;
    reg signed [17:0] excess = 18'sd0;       // flips of the chosen edge - 2 x the other's
    wire flip0 = r0[5] != p0[5] && r0[2] != p0[2];
    wire flip1 = r1[5] != p1[5] && r1[2] != p1[2];
    wire chosen = sel ? flip1 : flip0, other = sel ? flip0 : flip1;
    initial sel = 1'b0;
    always @(posedge clk) begin
        r0 <= q0; r1 <= q1; p0 <= r0; p1 <= r1;
        q <= sel ? r1 : r0;
        win <= {win[14:0], ~(win[15] ^ win[14] ^ win[12] ^ win[3]) ^ (&win[14:0])};
        if (win == 16'd0) begin
            if (!excess[17] && excess[16:0] != 17'd0) sel <= ~sel;
            excess <= 18'sd0;
        end else excess <= excess + $signed({{17{other}}, chosen});   // 0, 1, -2, -1
    end
endmodule
`default_nettype wire
