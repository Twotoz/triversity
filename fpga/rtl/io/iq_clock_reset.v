// Receiver A owns the IQ and SDRAM clock. A power cycle stops it, so only
// the independent display clock can detect the outage and rearm their POR.
`default_nettype none
module iq_clock_reset (
    input wire clk_iq, clk_ui,
    output wire rst
);
    reg [5:0] heartbeat = 0;
    always @(posedge clk_iq) heartbeat <= heartbeat + 1'b1;

    (* async_reg = "true" *) reg [2:0] heartbeat_ui = 0;
    reg [13:0] idle = 0;
    reg missing = 1'b1;
    always @(posedge clk_ui) begin
        heartbeat_ui <= {heartbeat_ui[1:0], heartbeat[5]};
        if (heartbeat_ui[2] != heartbeat_ui[1]) begin
            idle <= 0;
            missing <= 1'b0;
        end else if (&idle) missing <= 1'b1;
        else idle <= idle + 1'b1;
    end

    // Assert with the IQ clock stopped; release only on clean IQ edges.
    (* async_reg = "true" *) reg [1:0] recover = 2'b11;
    always @(posedge clk_iq or posedge missing) begin
        if (missing) recover <= 2'b11;
        else recover <= {recover[0], 1'b0};
    end
    reg [11:0] por = 0;
    always @(posedge clk_iq) begin
        if (recover[1]) por <= 0;
        else if (!por[11]) por <= por + 12'd1;
    end
    assign rst = recover[1] || !por[11];
endmodule
`default_nettype wire
