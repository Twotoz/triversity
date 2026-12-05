// Buffered LCD diagnostic transport. The sample and line memories are frozen
// from capture_ready until the independent USB clock has sent their packet.
`default_nettype none
module lcd_iq_debug #(
    parameter integer USB_HZ = 33750000,
    parameter integer ADDR_BITS = 12,
    parameter integer PERIOD_BITS = 25,
    parameter [27:0] VERSION = 0
) (
    input wire clk_iq, rst_iq, clk_usb, rst_usb,
    input wire [2:0] clock_bits,
    input wire rx,
    output wire tx,
    output reg [1:0] force_source = 0,  // Mix, A, B, C
    output reg [1:0] kp_mode = 0,       // PLL gain: build default, 1/4, 1/2, adaptive
    output reg noise_filter = 1,
    input wire [31:0] iq_word,
    input wire [5:0] events,
    input wire line_tick,
    input wire [95:0] line_words,
    input wire [383:0] context_words,
    input wire [47:0] markers,
    input wire [2:0] marker_valid
);
    localparam integer IQ_WORDS = 1 << ADDR_BITS, PRE = IQ_WORDS / 2;
    localparam integer HEADER_BYTES = 128, LINE_BYTES = 32 * 16;
    localparam [15:0] CAPTURE_BYTES = HEADER_BYTES + LINE_BYTES + 4 * IQ_WORDS;
    localparam integer DIV = (USB_HZ + 500000) / 1000000;
    localparam integer DIV_BITS = $clog2(DIV);

    reg [31:0] iq_mem [0:IQ_WORDS-1];
    reg [127:0] line_mem [0:31];
    reg [ADDR_BITS-1:0] iq_write = 0, iq_start = 0;
    reg [ADDR_BITS-1:0] warm = 0, post_left = 0;
    reg [4:0] line_write = 0, line_start = 0;
    reg [5:0] line_fill = 0, saved_line_count = 0;
    reg [31:0] sample_tick = 0, capture_id = 0, trigger_tick = 0;
    reg [15:0] missed = 0, saved_missed = 0;
    reg [7:0] saved_event = 0;
    reg [4:0] saved_settings = 0;
    reg [383:0] saved_context, saved_receivers;
    reg capture_ready = 0, capture_ack = 0;
    (* async_reg = "true" *) reg [1:0] ack_iq = 0;
    (* async_reg = "true" *) reg [2:0] ready_usb = 0;
    always @(posedge clk_iq) ack_iq <= {ack_iq[0], capture_ack};
    always @(posedge clk_usb) ready_usb <= {ready_usb[1:0], capture_ready};
    wire writable = capture_ready == ack_iq[1] && !rst_iq;

    // Latest C5 marker values, tagged with the sample clock time when seen.
    wire [383:0] receivers;
    genvar c;
    generate for (c = 0; c < 3; c = c + 1) begin : c5
        reg [31:0] last_seen;
        reg [15:0] count;
        reg [7:0] gain, flags, channel, strength;
        reg [11:0] cn, gain_mode, settings;
        wire [15:0] marker = markers[c * 16 +: 16];
        always @(posedge clk_iq) begin
            if (rst_iq) begin
                last_seen <= 0; count <= 0; gain <= 0; flags <= 0; channel <= 0;
                strength <= 0; cn <= 0; gain_mode <= 0; settings <= 0;
            end else if (marker_valid[c]) begin
                last_seen <= sample_tick;
                count <= count + 1'b1;
                case (marker[15:12])
                    2: gain <= marker[7:0];
                    3: cn <= marker[11:0];
                    4: flags <= marker[7:0];
                    5: channel <= marker[7:0];
                    6: strength <= marker[7:0];
                    7: settings <= marker[11:0];
                    8: gain_mode <= marker[11:0];
                    default: ;
                endcase
            end
        end
        assign receivers[c * 128 +: 128] = {4'd0, settings, count,
                                             4'd0, gain_mode, 4'd0, cn,
                                             strength, channel, flags, gain, last_seen};
    end endgenerate

    // 1 Mbaud RX with a framed start and stop bit. USB settings stay
    // available for the IQ-domain synchronizer through a clock outage.
    (* async_reg = "true" *) reg [1:0] rx_sync = 2'b11;
    reg [DIV_BITS-1:0] rx_div = 0;
    reg [3:0] rx_state = 0;
    reg [7:0] rx_data;
    reg [1:0] usb_source = 0, usb_policy = 0;  // events, periodic, manual
    reg [1:0] usb_kp = 0;
    reg usb_filter = 1, usb_manual = 0;
    // The Tang's BL616 USB bridge hangs (until a USB replug) when JTAG loads a
    // bitstream while its UART is busy, and drops bytes above ~85 kB/s. So the
    // transmitter stays silent unless the host keeps the link open: every
    // received byte opens it for one second, "x" closes it at once.
    localparam integer LINK_TICKS = USB_HZ;
    reg [$clog2(LINK_TICKS + 1)-1:0] link_left = 0;
    wire link_open = link_left != 0;
    always @(posedge clk_usb) begin
        rx_sync <= {rx_sync[0], rx};
        if (rst_usb) link_left <= 0;
        else if (rx_state == 10 && rx_div == 0 && rx_sync[1])
            link_left <= rx_data == "x" ? 0 : LINK_TICKS[$clog2(LINK_TICKS + 1)-1:0];
        else if (link_open) link_left <= link_left - 1'b1;
        if (rst_usb) begin
            rx_state <= 0; rx_div <= 0; usb_source <= 0; usb_policy <= 0; usb_kp <= 0;
            usb_filter <= 1; usb_manual <= 0;
        end else if (rx_state == 0) begin
            if (!rx_sync[1]) begin rx_state <= 1; rx_div <= DIV / 2 - 1; end
        end else if (rx_div != 0) rx_div <= rx_div - 1'b1;
        else begin
            rx_div <= DIV - 1;
            rx_state <= rx_state + 1'b1;
            case (rx_state)
                1: if (rx_sync[1]) rx_state <= 0;
                10: begin
                    rx_state <= 0;
                    if (rx_sync[1]) case (rx_data)
                        "0": usb_kp <= 0;
                        "1": usb_kp <= 1;
                        "2": usb_kp <= 2;
                        "3": usb_kp <= 3;
                        "m": usb_source <= 0;
                        "a": usb_source <= 1;
                        "b": usb_source <= 2;
                        "c": usb_source <= 3;
                        "f": usb_filter <= 1;
                        "n": usb_filter <= 0;
                        "e": usb_policy <= 0;
                        "p": usb_policy <= 1;
                        "h": usb_policy <= 2;
                        "t": usb_manual <= ~usb_manual;
                        default: ;
                    endcase
                end
                default: rx_data <= {rx_sync[1], rx_data[7:1]};
            endcase
        end
    end
    // Adjacent source changes can cross both bits; wait for two equal
    // samples of the synchronized settings before applying the new word.
    (* async_reg = "true" *) reg [6:0] config_meta = 7'b0000100, config_iq = 7'b0000100;
    reg [6:0] config_previous = 7'b0000100;
    reg [1:0] policy = 0;
    (* async_reg = "true" *) reg [2:0] manual_iq = 0;
    reg manual_pending = 0;
    always @(posedge clk_iq) begin
        config_meta <= {usb_kp, usb_policy, usb_filter, usb_source};
        config_iq <= config_meta;
        config_previous <= config_iq;
        if (config_iq == config_previous) {kp_mode, policy, noise_filter, force_source} <= config_iq;
        manual_iq <= {manual_iq[1:0], usb_manual};
    end

    // Keep pre-trigger samples in a ring. Event and periodic captures share
    // the same history; the header includes any events missed while busy.
    wire [PERIOD_BITS-1:0] period = sample_tick[PERIOD_BITS-1:0];
    wire timed = policy != 2 && period == PRE;
    wire [5:0] automatic_events = policy == 0 ? events : 6'd0;
    wire [7:0] event_bits = {manual_pending, timed, automatic_events};
    wire start_capture = writable && !post_left && warm >= PRE && (|event_bits);
    wire [4:0] next_line_write = line_write + line_tick;
    wire [5:0] next_line_fill = line_fill == 32 ? 6'd32 : line_fill + line_tick;
    wire [31:0] line_gain = {line_words[85:84], line_words[89], line_words[65], line_words[95:92],
                             receivers[288 +: 8], receivers[160 +: 8], receivers[32 +: 8]};
    always @(posedge clk_iq) begin
        if (!rst_iq) sample_tick <= sample_tick + 1'b1;
        if (manual_iq[2] != manual_iq[1]) manual_pending <= 1;
        if (rst_iq && writable == 0) begin
            warm <= 0;
            post_left <= 0;
            line_fill <= 0;
        end else if (writable) begin
            iq_mem[iq_write] <= iq_word;
            iq_write <= iq_write + 1'b1;
            if (warm < PRE) warm <= warm + 1'b1;
            if (line_tick) begin
                line_mem[line_write] <= {line_gain, line_words[63:0], sample_tick};
                line_write <= next_line_write;
                line_fill <= next_line_fill;
            end
            if (start_capture) begin
                iq_start <= iq_write - PRE[ADDR_BITS-1:0];
                trigger_tick <= sample_tick;
                saved_event <= event_bits;
                saved_settings <= {kp_mode, force_source, noise_filter};
                saved_context <= context_words;
                saved_receivers <= receivers;
                saved_missed <= missed;
                post_left <= PRE - 1;
                manual_pending <= manual_iq[2] != manual_iq[1];
            end else if (post_left != 0) begin
                post_left <= post_left - 1'b1;
                if (post_left == 1) begin
                    saved_line_count <= next_line_fill;
                    line_start <= next_line_write - next_line_fill[4:0];
                    capture_id <= capture_id + 1'b1;
                    capture_ready <= ~capture_ready;
                    warm <= 0;
                    line_fill <= 0;
                end
            end
        end
        if (!rst_iq && |automatic_events && !start_capture && missed != 16'hffff)
            missed <= missed + 1'b1;
    end

    // Independent clock presence and heartbeat, including when A has no clock.
    (* async_reg = "true" *) reg [2:0] clock_meta, clock_usb, clock_previous;
    reg [11:0] clock_idle [0:2];
    reg [2:0] clock_alive;
    integer n;
    always @(posedge clk_usb) begin
        clock_meta <= clock_bits;
        clock_usb <= clock_meta;
        clock_previous <= clock_usb;
        for (n = 0; n < 3; n = n + 1) begin
            if (rst_usb) begin clock_alive[n] <= 0; clock_idle[n] <= 0; end
            else if (clock_usb[n] != clock_previous[n]) begin clock_alive[n] <= 1; clock_idle[n] <= 0; end
            else if (&clock_idle[n]) clock_alive[n] <= 0;
            else clock_idle[n] <= clock_idle[n] + 1'b1;
        end
    end

    // A5 5A 44 31, packet kind, LE payload length, payload and CRC-16/CCITT.
    // CRC covers kind, length and payload. The host can resync after a USB
    // disconnect without accepting a partial capture.
    reg [31:0] beat_id = 0;
    reg [23:0] beat_ticks = 0;
    reg beat_due = 1;
    reg [95:0] beat_payload;
    reg sending = 0, capture_packet = 0;
    reg [15:0] byte_index = 0, crc = 16'hffff;
    reg [9:0] sh = 10'h3ff;
    reg [3:0] bits_left = 0;
    reg [DIV_BITS-1:0] tx_div = 0;
    assign tx = sh[0];
    wire [15:0] length = capture_packet ? CAPTURE_BYTES : 16'd12;
    wire [15:0] payload_index = byte_index - 16'd7;
    wire [15:0] line_index = payload_index - HEADER_BYTES;
    wire [15:0] sample_index = payload_index - HEADER_BYTES - LINE_BYTES;
    reg [31:0] read_iq;
    reg [127:0] read_line;
    wire [ADDR_BITS-1:0] iq_read = iq_start + sample_index[ADDR_BITS+1:2];
    wire [4:0] line_read = line_start + line_index[8:4];
    always @(posedge clk_usb) begin
        read_iq <= iq_mem[iq_read];
        read_line <= line_mem[line_read];
    end
    wire [1023:0] header = {96'd0, {27'd0, saved_settings},
                           saved_receivers, saved_context,
                           2'd0, saved_event, saved_line_count, saved_missed,
                           trigger_tick - PRE, trigger_tick, capture_id};
    reg [7:0] next_byte;
    always @* begin
        case (byte_index)
            0: next_byte = 8'ha5;
            1: next_byte = 8'h5a;
            2: next_byte = "D";
            3: next_byte = "1";
            4: next_byte = {7'd0, capture_packet};
            5: next_byte = length[7:0];
            6: next_byte = length[15:8];
            default: begin
                if (payload_index == length) next_byte = crc[7:0];
                else if (payload_index == length + 1'b1) next_byte = crc[15:8];
                else if (!capture_packet) next_byte = beat_payload[{payload_index[3:0], 3'b000} +: 8];
                else if (payload_index < HEADER_BYTES) next_byte = header[{payload_index[6:0], 3'b000} +: 8];
                else if (line_index < LINE_BYTES)
                    next_byte = {1'b0, line_index[8:4]} < saved_line_count ?
                                read_line[{line_index[3:0], 3'b000} +: 8] : 8'd0;
                else next_byte = read_iq[{sample_index[1:0], 3'b000} +: 8];
            end
        endcase
    end
    function automatic [15:0] crc_byte;
        input [15:0] old_crc;
        input [7:0] byte_data;
        integer bit_no;
        begin
            crc_byte = old_crc ^ {byte_data, 8'd0};
            for (bit_no = 0; bit_no < 8; bit_no = bit_no + 1)
                crc_byte = (crc_byte << 1) ^ (crc_byte[15] ? 16'h1021 : 16'd0);
        end
    endfunction
    always @(posedge clk_usb) begin
        if (rst_usb) begin
            // An unacknowledged snapshot remains frozen for retransmission.
            sending <= 0; sh <= 10'h3ff; bits_left <= 0; tx_div <= 0;
            beat_due <= 1; beat_ticks <= 0; beat_id <= 0;
        end else begin
            if (beat_ticks == USB_HZ / 4 - 1) begin beat_ticks <= 0; beat_due <= 1; end
            else beat_ticks <= beat_ticks + 1'b1;
            if (bits_left != 0) begin
                if (tx_div == DIV - 1) begin
                    tx_div <= 0;
                    sh <= {1'b1, sh[9:1]};
                    bits_left <= bits_left - 1'b1;
                end else tx_div <= tx_div + 1'b1;
            end else if (sending) begin
                // start, 8 data, stop and 5 idle bit times: ~66 kB/s at 1 Mbaud
                sh <= {1'b1, next_byte, 1'b0};
                bits_left <= 4'd15;
                tx_div <= 0;   // full-length start bit, also after a reset mid-byte
                if (byte_index >= 4 && byte_index < length + 16'd7) crc <= crc_byte(crc, next_byte);
                byte_index <= byte_index + 1'b1;
                if (byte_index == length + 16'd8) begin
                    sending <= 0;
                    if (capture_packet) capture_ack <= ready_usb[2];
                end
            end else if (link_open && (beat_due || capture_ack != ready_usb[2])) begin
                sending <= 1;
                capture_packet <= !beat_due;
                byte_index <= 0;
                crc <= 16'hffff;
                if (beat_due) begin
                    beat_due <= 0;
                    beat_id <= beat_id + 1'b1;
                    beat_payload <= {22'd0, usb_kp, usb_policy, usb_filter, usb_source, clock_alive, beat_id, 4'd0, VERSION};
                end
            end
        end
    end
endmodule
`default_nettype wire
