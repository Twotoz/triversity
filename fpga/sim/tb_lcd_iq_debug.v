`timescale 1ns/1ps
module tb_lcd_iq_debug;
    localparam DIV = 4;
    reg clk_usb = 0, clk_iq = 0, iq_run = 1, rst_usb = 1, rst_iq = 1, rx = 1;
    always #3 clk_usb = !clk_usb;
    always #5 if (iq_run) clk_iq = !clk_iq;
    wire tx;
    wire [1:0] force_source;
    wire noise_filter;
    wire [31:0] tick = dut.sample_tick;
    reg [5:0] other_clock = 0;
    always @(posedge clk_usb) other_clock <= other_clock + 1'b1;
    lcd_iq_debug #(.USB_HZ(4000000), .ADDR_BITS(4), .PERIOD_BITS(8), .VERSION(28'h123abcd)) dut (
        .clk_iq(clk_iq), .rst_iq(rst_iq), .clk_usb(clk_usb), .rst_usb(rst_usb),
        .clock_bits({other_clock[4], other_clock[3], tick[3]}), .rx(rx), .tx(tx),
        .force_source(force_source), .noise_filter(noise_filter), .iq_word(tick),
        .events(6'd0), .line_tick(tick[1:0] == 2),
        .line_words({32'h12100000, 32'hff332211, 32'h38220123}),
        .context_words({352'd0, 32'habc12345}),
        .markers({16'h2037, 16'h2036, 16'h2035}), .marker_valid(tick == 5 ? 3'b111 : 3'b000)
    );

    task send;
        input [7:0] ch;
        integer i;
        begin
            @(negedge clk_usb); rx = 0;
            repeat (DIV) @(negedge clk_usb);
            for (i = 0; i < 8; i = i + 1) begin
                rx = ch[i];
                repeat (DIV) @(negedge clk_usb);
            end
            rx = 1;
            repeat (DIV) @(negedge clk_usb);
        end
    endtask

    integer output_file, bit_index;
    reg [7:0] received;
    initial begin
        output_file = $fopen("lcd_iq_debug.bin", "wb");
        forever begin
            @(negedge tx);
            repeat (DIV / 2) @(negedge clk_usb);
            if (tx !== 0) $fatal(1, "UART start bit");
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                repeat (DIV) @(negedge clk_usb);
                received[bit_index] = tx;
            end
            repeat (DIV) @(negedge clk_usb);
            if (tx !== 1) $fatal(1, "UART stop bit");
            $fwrite(output_file, "%c", received);
        end
    end

    initial begin
        repeat (8) @(negedge clk_usb);
        rst_usb = 0; rst_iq = 0;
        send("h"); send("c"); send("n"); send("t");
        wait (dut.capture_id == 2);
        if (force_source != 3 || noise_filter) $fatal(1, "USB control did not reach IQ clock");
        repeat (30000) @(negedge clk_usb);
        iq_run = 0;
        repeat (4200) @(negedge clk_usb);
        dut.beat_ticks = 999999;
        repeat (1000) @(negedge clk_usb);
        $fclose(output_file);
        $finish;
    end
    initial #1000000 $fatal(1, "diagnostic test timed out");
endmodule
