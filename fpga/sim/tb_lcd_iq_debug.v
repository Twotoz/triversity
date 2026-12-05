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

    integer output_file, bit_index, sent_bytes = 0, quiet_mark;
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
            sent_bytes = sent_bytes + 1;
        end
    end

    initial begin
        repeat (8) @(negedge clk_usb);
        rst_usb = 0; rst_iq = 0;
        // silent until the host opens the link (the BL616 bridge must be idle for JTAG)
        repeat (3000) @(negedge clk_usb);
        if (sent_bytes != 0) $fatal(1, "sent before the host opened the link");
        send("h"); send("c"); send("n"); send("t");
        wait (dut.capture_id == 2);
        if (force_source != 3 || noise_filter) $fatal(1, "USB control did not reach IQ clock");
        repeat (30000) @(negedge clk_usb);
        send("t");
        wait (dut.capture_id == 3);
        repeat (30000) @(negedge clk_usb);
        iq_run = 0;
        repeat (4200) @(negedge clk_usb);
        wait (!dut.sending && dut.bits_left == 0);   // between packets (15-bit byte slots)
        rst_usb = 1;
        repeat (4) @(negedge clk_usb); rst_usb = 0;
        send("k");
        repeat (100) @(negedge clk_usb);
        dut.beat_ticks = 999999;
        repeat (35000) @(negedge clk_usb);
        // "x" closes the link: the packet in flight ends, then nothing more
        send("x");
        wait (!dut.sending && dut.bits_left == 0);
        quiet_mark = sent_bytes;
        dut.beat_ticks = 999999;
        repeat (20000) @(negedge clk_usb);
        if (sent_bytes != quiet_mark) $fatal(1, "sent after the host closed the link");
        $fclose(output_file);
        $finish;
    end
    initial #4000000 $fatal(1, "diagnostic test timed out");
endmodule

module tb_lcd_iq_plain;
    reg clk = 0, rst = 1, fetched = 0, field_tog = 0;
    always #5 clk = !clk;
    wire fetch, de;
    wire [15:0] rgb;
    localparam [15:0] PIXEL = 16'h5ca7;
    lcd_out dut (.clk(clk), .rst(rst), .line_tog_a(1'b0), .line_info_a(9'd0),
        .field_tog_a(field_tog), .locked_a(1'b1), .pal_a(1'b0), .hmode(2'd1), .boot(1'b0),
        .lb_data(PIXEL), .osd_cell(12'hfff), .lcd_de(de),
        .lcd_r(rgb[15:11]), .lcd_g(rgb[10:5]), .lcd_b(rgb[4:0]),
        .hz90(2'd0), .sh_h(8'sd0), .sh_r(8'sd0), .sh_v(6'sd0),
        .fetch_tog(fetch), .fetch_done_a(fetched));
    always @(posedge clk) fetched <= fetch;

    integer column = 0, rows = 0;
    always @(negedge clk) if (!rst && !dut.video_stale) begin
        if (de) begin
            column = column + 1;
            if (rows >= 3 && column > 100 && column < 700 && rgb !== PIXEL)
                $fatal(1, "plain LCD pixel at column %0d was %h, want %h", column, rgb, PIXEL);
        end else if (column != 0) begin
            if (column != 800) $fatal(1, "LCD active width was %0d", column);
            column = 0;
            rows = rows + 1;
            if (rows == 6) $finish;
        end
    end
    initial begin
        repeat (8) @(negedge clk); rst = 0;
        repeat (10000) @(negedge clk); field_tog = 1;
    end
    initial #10000000 $fatal(1, "plain LCD produced no active rows");
endmodule
