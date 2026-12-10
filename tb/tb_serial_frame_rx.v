`timescale 1ns/1ps
//=============================================================================
// tb_serial_frame_rx
//
// Self-checking testbench.  Reference CRC models and expected results are
// computed here (not by the RTL CRC modules); frames are constructed locally
// at run time - no recorded serial capture is replayed.
//
// Frame layout used by the stimulus:
//   SOF(0xA5) SEQ TYPE LEN PAYLOAD... CRC... EOF(0x5A)
//
// SOF is the only reserved byte value: it is the resynchronisation marker.
// 0x5A is allowed in payload/CRC because EOF is only significant at its own
// position.  The generator therefore re-rolls payload byte 0 if any other
// byte of the frame would collide with 0xA5.
//=============================================================================
module tb_serial_frame_rx;

    localparam [7:0] SOF  = 8'hA5;
    localparam [7:0] EOFB = 8'h5A;
    localparam [7:0] TA   = 8'h01;
    localparam [7:0] TB   = 8'h02;

    localparam [2:0] E_OK    = 3'd0,
                     E_TRUNC = 3'd1,
                     E_CRC   = 3'd2,
                     E_EOF   = 3'd3,
                     E_TYPE  = 3'd4,
                     E_LEN   = 3'd5;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg          rst_n    = 1'b0;
    reg          in_valid = 1'b0;
    reg  [7:0]   in_byte  = 8'hXX;
    wire         in_ready;
    reg          out_ready = 1'b1;
    wire         out_valid;
    wire [7:0]   out_seq, out_type, out_len;
    wire [2:0]   out_err;
    wire [511:0] out_payload;

    serial_frame_rx dut (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_byte(in_byte), .in_ready(in_ready),
        .out_valid(out_valid), .out_ready(out_ready),
        .out_seq(out_seq), .out_type(out_type), .out_len(out_len),
        .out_err(out_err), .out_payload(out_payload)
    );

    //------------------------------------------------------------------
    // State
    //------------------------------------------------------------------
    reg  [7:0]   pay [0:63];
    reg  [7:0]   wire_bytes [0:95];
    integer      errors;
    integer      checked;

    reg  [7:0]   e_seq  [0:63];
    reg  [7:0]   e_type [0:63];
    reg  [7:0]   e_len  [0:63];
    reg  [2:0]   e_err  [0:63];
    reg  [511:0] e_pay  [0:63];
    integer      e_n, e_wr, e_rd;

    integer      k;
    reg          chk_en;

    task fail;
        input [1023:0] msg;
        begin
            errors = errors + 1;
            $display("FAIL @%0t: %0s", $time, msg);
        end
    endtask

    //------------------------------------------------------------------
    // Reference CRC models (independent bitwise implementations).
    //------------------------------------------------------------------
    function [7:0] ref_crc8;
        input [7:0] t;
        input [7:0] n;
        integer j, b;
        reg [7:0] c, d;
        begin
            c = 8'h00;
            d = t;
            for (b = 7; b >= 0; b = b - 1)
                c = {c[6:0], 1'b0} ^ (8'h07 & {8{c[7] ^ d[b]}});
            d = n;
            for (b = 7; b >= 0; b = b - 1)
                c = {c[6:0], 1'b0} ^ (8'h07 & {8{c[7] ^ d[b]}});
            for (j = 0; j < n; j = j + 1) begin
                d = pay[j];
                for (b = 7; b >= 0; b = b - 1)
                    c = {c[6:0], 1'b0} ^ (8'h07 & {8{c[7] ^ d[b]}});
            end
            ref_crc8 = c;
        end
    endfunction

    function [15:0] ref_crc16;
        input [7:0] t;
        input [7:0] n;
        integer j, b;
        reg [15:0] c;
        reg [7:0] d;
        begin
            c = 16'hFFFF;
            d = t;
            for (b = 7; b >= 0; b = b - 1)
                c = {c[14:0], 1'b0} ^ (16'h1021 & {16{c[15] ^ d[b]}});
            d = n;
            for (b = 7; b >= 0; b = b - 1)
                c = {c[14:0], 1'b0} ^ (16'h1021 & {16{c[15] ^ d[b]}});
            for (j = 0; j < n; j = j + 1) begin
                d = pay[j];
                for (b = 7; b >= 0; b = b - 1)
                    c = {c[14:0], 1'b0} ^ (16'h1021 & {16{c[15] ^ d[b]}});
            end
            ref_crc16 = c;
        end
    endfunction

    //------------------------------------------------------------------
    // Expected-result queue
    //------------------------------------------------------------------
    task expect_frame;
        input [7:0] s;
        input [7:0] t;
        input integer n;
        input [2:0] e;
        integer j;
        reg [511:0] pv;
        begin
            pv = 512'd0;
            for (j = 0; j < 64; j = j + 1)
                pv[j*8 +: 8] = pay[j];
            e_seq [e_wr] = s;
            e_type[e_wr] = t;
            e_len [e_wr] = n[7:0];
            e_err [e_wr] = e;
            e_pay [e_wr] = pv;
            e_wr = e_wr + 1;
            e_n  = e_n + 1;
        end
    endtask

    // Checker: sample every consumed result and compare against the queue.
    always @(posedge clk) begin
        if (rst_n && chk_en && out_valid && out_ready) begin
            if (e_n == 0) begin
                fail("unexpected result");
                $display("  got seq=%02h type=%02h len=%0d err=%0d",
                         out_seq, out_type, out_len, out_err);
            end else begin
                checked = checked + 1;
                if (out_seq !== e_seq[e_rd]) begin
                    fail("seq mismatch");
                    $display("  exp %02h got %02h", e_seq[e_rd], out_seq);
                end
                if (out_type !== e_type[e_rd]) begin
                    fail("type mismatch");
                    $display("  exp %02h got %02h", e_type[e_rd], out_type);
                end
                if (out_len !== e_len[e_rd]) begin
                    fail("len mismatch");
                    $display("  exp %0d got %0d", e_len[e_rd], out_len);
                end
                if (out_err !== e_err[e_rd]) begin
                    fail("err mismatch");
                    $display("  exp %0d got %0d", e_err[e_rd], out_err);
                end
                for (k = 0; k < e_len[e_rd]; k = k + 1) begin
                    if (out_payload[k*8 +: 8] !== e_pay[e_rd][k*8 +: 8]) begin
                        fail("payload mismatch");
                        $display("  byte %0d exp %02h got %02h", k,
                                 e_pay[e_rd][k*8 +: 8],
                                 out_payload[k*8 +: 8]);
                    end
                end
                e_rd = e_rd + 1;
                e_n  = e_n - 1;
            end
        end
    end

    //------------------------------------------------------------------
    // Stimulus helpers
    //------------------------------------------------------------------
    task load_pay;
        input integer n;
        input integer seed;
        integer j;
        reg [7:0] v;
        begin
            for (j = 0; j < n; j = j + 1) begin
                if (j % 4 == 0)
                    v = 8'h00;                  // explicit zero bytes
                else
                    v = ((j * 7 + seed) & 8'hFF);
                if (v == 8'hA5)                     // reserved marker
                    v = 8'h00;
                pay[j] = v;
            end
        end
    endtask

    // bad_kind: 0 good, 1 corrupt CRC, 2 EOF byte 0x00, 3 invalid TYPE
    //           (frame stops after TYPE), 4 LEN > 64 (stops after LEN),
    //           5 truncate after at most 3 payload bytes.
    task build_frame;
        input [7:0]   typ;
        input [7:0]   seq;
        input [7:0]   n;
        input integer bad_kind;
        output integer nbytes;
        integer j;
        reg [15:0] c16;
        reg [7:0]  c8;
        begin
            wire_bytes[0] = SOF;
            wire_bytes[1] = seq;
            wire_bytes[2] = (bad_kind == 3) ? 8'h07 : typ;
            wire_bytes[3] = (bad_kind == 4) ? 8'd65 : n;
            for (j = 0; j < n; j = j + 1)
                wire_bytes[4 + j] = pay[j];

            if (bad_kind == 3) begin
                nbytes = 3;
            end else if (bad_kind == 4) begin
                nbytes = 4;
            end else if (bad_kind == 5) begin
                nbytes = 4 + ((n < 3) ? n : 3);
            end else if (typ == TA) begin
                c8 = ref_crc8(typ, n);
                if (bad_kind == 1) c8 = c8 ^ 8'h01;
                wire_bytes[4 + n] = c8;
                wire_bytes[5 + n] = (bad_kind == 2) ? 8'h00 : EOFB;
                nbytes = 6 + n;
            end else begin
                c16 = ref_crc16(typ, n);
                if (bad_kind == 1) c16 = c16 ^ 16'h0001;
                wire_bytes[4 + n] = c16[7:0];
                wire_bytes[5 + n] = c16[15:8];
                wire_bytes[6 + n] = (bad_kind == 2) ? 8'h00 : EOFB;
                nbytes = 7 + n;
            end
        end
    endtask

    function integer frame_has_sof;
        input integer nbytes;
        integer j;
        reg hit;
        begin
            hit = 0;
            for (j = 1; j < nbytes; j = j + 1)
                if (wire_bytes[j] == SOF) hit = 1;
            frame_has_sof = hit;
        end
    endfunction

    // Build a frame that is unambiguous on the wire (no 0xA5 outside the
    // SOF).  Payload byte 0 is re-rolled until the CRC bytes are also safe.
    task build_safe;
        input [7:0]   typ;
        input [7:0]   seq;
        input integer n;
        input integer bad_kind;
        output integer nbytes;
        integer tries;
        begin
            build_frame(typ, seq, n[7:0], bad_kind, nbytes);
            tries = 0;
            while (frame_has_sof(nbytes) && tries < 256) begin
                if (n == 0) begin
                    fail("cannot encode empty frame without 0xA5");
                    tries = 256;
                end else begin
                    pay[0] = pay[0] + 8'h01;
                    if (pay[0] == SOF) pay[0] = pay[0] + 8'h01;
                    build_frame(typ, seq, n[7:0], bad_kind, nbytes);
                    tries = tries + 1;
                end
            end
            if (frame_has_sof(nbytes))
                fail("frame still contains reserved byte");
        end
    endtask

    // Present nbytes from wire_bytes[] from index start.  All handshaking is
    // resolved at falling edges, so in_valid/in_ready/out_ready are stable
    // before every rising edge and the DUT and checker cannot disagree.
    // byte_gap inserts idle cycles between bytes.
    task drive_bytes;
        input integer start;
        input integer nbytes;
        input integer byte_gap;
        integer j;
        begin
            j = 0;
            while (j < nbytes) begin
                @(negedge clk);
                in_valid = 1'b1;
                in_byte  = wire_bytes[start + j];
                while (!in_ready) @(negedge clk);
                @(posedge clk);                  // byte accepted here
                j = j + 1;
                if (byte_gap > 0 && j < nbytes) begin
                    @(negedge clk);
                    in_valid = 1'b0;
                    in_byte  = 8'hXX;
                    repeat (byte_gap) @(negedge clk);
                end
            end
        end
    endtask

    task end_stream;
        begin
            @(negedge clk);
            in_valid = 1'b0;
            in_byte  = 8'hXX;
        end
    endtask

    // Build, queue the expectation, and send a whole frame.
    task qsend;
        input [7:0]   typ;
        input [7:0]   seq;
        input integer n;
        input integer bad_kind;
        input integer byte_gap;
        integer nb, exp_len;
        reg [7:0] exp_type;
        reg [2:0] exp_err;
        begin
            build_safe(typ, seq, n, bad_kind, nb);
            exp_type = (bad_kind == 3) ? 8'h07 : typ;
            case (bad_kind)
                0: begin exp_len = n;                 exp_err = E_OK;    end
                1: begin exp_len = n;                 exp_err = E_CRC;   end
                2: begin exp_len = n;                 exp_err = E_EOF;   end
                3: begin exp_len = 0;                 exp_err = E_TYPE;  end
                4: begin exp_len = 0;                 exp_err = E_LEN;   end
                default: begin exp_len = (n < 3) ? n : 3; exp_err = E_TRUNC; end
            endcase
            expect_frame(seq, exp_type, exp_len, exp_err);
            drive_bytes(0, nb, byte_gap);
            end_stream;
        end
    endtask

    task drain;
        input integer max_cycles;
        integer c;
        begin
            c = 0;
            while ((e_n != 0 || out_valid) && c < max_cycles) begin
                @(posedge clk);
                c = c + 1;
            end
            if (e_n != 0) begin
                fail("timeout: results missing");
                $display("  %0d expected results never arrived", e_n);
                e_n = 0;
            end
            repeat (3) @(posedge clk);
        end
    endtask

    //=========================================================================
    // Tests
    //=========================================================================
    task t_alternating_types;
        integer j, np;
        begin
            $display("-- t_alternating_types");
            for (j = 0; j < 8; j = j + 1) begin
                np = 2 + (j % 4);
                load_pay(np, 8'h10 + j);
                qsend((j % 2) ? TB : TA, 8'h40 + j, np, 0, 0);
            end
            drain(400);
        end
    endtask

    task t_crc_bad_then_good;
        begin
            $display("-- t_crc_bad_then_good");
            load_pay(3, 8'h20);
            pay[0] = 8'h00; pay[2] = 8'h00;
            qsend(TA, 8'h20, 3, 1, 0);            // bad CRC
            load_pay(2, 8'h30);
            pay[0] = 8'h00;
            qsend(TB, 8'h21, 2, 0, 0);            // good, immediately after
            drain(200);
        end
    endtask

    task t_bad_eof_then_good;
        begin
            $display("-- t_bad_eof_then_good");
            load_pay(1, 8'h40);
            pay[0] = 8'h00;
            qsend(TA, 8'h22, 1, 2, 0);            // EOF byte is 0x00
            load_pay(1, 8'h50);
            pay[0] = 8'h00;
            qsend(TB, 8'h23, 1, 0, 0);
            drain(200);
        end
    endtask

    // Truncated frame: cut after 3 of 4 payload bytes.  The replacement
    // SOF is presented in the very next byte slot.  The error names the old
    // sequence number, and the new frame is received intact.
    task t_trunc_then_next;
        integer nb, cut;
        begin
            $display("-- t_trunc_then_next");
            load_pay(4, 8'h60);
            pay[0] = 8'h00;
            build_safe(TA, 8'h30, 4, 0, nb);
            cut = 4 + 3;                          // SOF SEQ TYPE LEN + 3
            expect_frame(8'h30, TA, 3, E_TRUNC);  // old frame, truncation
            drive_bytes(0, cut, 0);               // no trailing gap
            load_pay(2, 8'h70);
            pay[0] = 8'h00;
            qsend(TB, 8'h31, 2, 0, 0);            // next slot: SOF
            drain(200);
        end
    endtask

    task t_bad_type_len;
        begin
            $display("-- t_bad_type_len");
            load_pay(2, 8'h80);
            qsend(TA, 8'h32, 2, 3, 0);            // invalid TYPE
            load_pay(2, 8'h90);
            pay[0] = 8'h00;
            qsend(TB, 8'h33, 2, 0, 0);
            load_pay(2, 8'hA0);
            qsend(TA, 8'h34, 2, 4, 0);            // LEN > 64
            load_pay(1, 8'hB0);
            pay[0] = 8'h00;
            qsend(TA, 8'h35, 1, 0, 0);
            drain(300);
        end
    endtask

    // A new SOF in the very byte slot after SEQ: the old frame had received
    // only its sequence byte, so it is the one that must be named.  This is
    // the "error points at the old frame number" boundary case.
    task t_trunc_after_seq;
        integer nb;
        begin
            $display("-- t_trunc_after_seq");
            load_pay(2, 8'hF0);
            pay[0] = 8'h00;
            build_safe(TB, 8'h36, 2, 0, nb);
            expect_frame(8'h36, TB, 0, E_TRUNC);  // only SEQ was received
            drive_bytes(0, 2, 0);                 // SOF + SEQ
            load_pay(1, 8'hF8);
            pay[0] = 8'h00;
            qsend(TA, 8'h37, 1, 0, 0);            // SOF in the next slot
            drain(200);
        end
    endtask

    // Idle cycles between bytes (in_valid low) and an all-zero payload.
    task t_idle_and_zeros;
        begin
            $display("-- t_idle_and_zeros");
            pay[0] = 8'h00; pay[1] = 8'h00;
            pay[2] = 8'h00; pay[3] = 8'h00;
            qsend(TB, 8'h60, 4, 0, 3);
            pay[0] = 8'h00;
            qsend(TA, 8'h61, 1, 0, 2);
            drain(300);
        end
    endtask

    // 0x5A is legitimate payload data (EOF only matters in its own slot).
    task t_payload_5a;
        begin
            $display("-- t_payload_5a");
            pay[0] = 8'h00; pay[1] = 8'h5A;
            pay[2] = 8'h5A; pay[3] = 8'h00;
            qsend(TA, 8'h62, 4, 0, 0);
            pay[0] = 8'h5A; pay[1] = 8'h00;
            qsend(TB, 8'h63, 2, 0, 0);
            drain(200);
        end
    endtask

    // A stalled result must not cause a flush, and the next frame must be
    // accepted.  The bad frame is sent without its final EOF byte; the
    // receiver has already reported the CRC error and returned to hunting.
    task t_no_flush_on_error;
        integer nb;
        begin
            $display("-- t_no_flush_on_error");
            set_out_ready(1'b0);                  // stall the result port
            load_pay(2, 8'hC0);
            pay[0] = 8'h00;
            qsend(TA, 8'h70, 2, 0, 0);            // occupies slot 0
            load_pay(2, 8'hD0);
            pay[0] = 8'h00;
            build_safe(TB, 8'h71, 2, 1, nb);
            expect_frame(8'h71, TB, 2, E_CRC);
            drive_bytes(0, nb - 1, 0);            // through CRC, omit EOF
            end_stream;
            set_out_ready(1'b1);
            drain(300);
            load_pay(1, 8'hE0);
            pay[0] = 8'h00;
            qsend(TA, 8'h72, 1, 0, 0);
            drain(200);
        end
    endtask

    // Wait for one falling edge, then change out_ready.  Callers must be
    // between rising edges (i.e. not inside drive_bytes), so the new value
    // is next sampled by both DUT and checker on the same rising edge.
    task set_out_ready;
        input v;
        begin
            @(negedge clk);
            out_ready = v;
        end
    endtask

    // drive_bytes variant that auto-releases the downstream: when in_ready
    // is seen low (both result slots full) it raises out_ready after
    // release_after stall checks.  Returns saw_stall = 1 if a stall occurred.
    task drive_bytes_release;
        input integer start;
        input integer nbytes;
        input integer release_after;
        output integer saw_stall;
        integer j, left;
        begin
            saw_stall = 0;
            left      = release_after;
            j = 0;
            while (j < nbytes) begin
                @(negedge clk);
                in_valid = 1'b1;
                in_byte  = wire_bytes[start + j];
                while (!in_ready) begin
                    saw_stall = 1;
                    if (left > 0) begin
                        left = left - 1;
                        if (left == 0)
                            out_ready = 1'b1;   // between edges
                    end
                    @(negedge clk);
                end
                @(posedge clk);
                j = j + 1;
            end
        end
    endtask

    // Two 64-byte frames fill both slots while the downstream stalls; a
    // third frame must be throttled by in_ready, then everything drains.
    task t_max_payload_stall;
        integer nb, stalled;
        begin
            $display("-- t_max_payload_stall");
            set_out_ready(1'b0);
            load_pay(64, 8'h01);
            qsend(TA, 8'h50, 64, 0, 0);
            load_pay(64, 8'h02);
            qsend(TB, 8'h51, 64, 0, 0);

            if (in_ready !== 1'b0)
                fail("in_ready did not fall with both slots full");

            load_pay(64, 8'h03);
            build_safe(TA, 8'h52, 64, 0, nb);
            expect_frame(8'h52, TA, 64, E_OK);
            drive_bytes_release(0, nb, 15, stalled);
            end_stream;
            if (!stalled)
                fail("third frame was not throttled by in_ready");

            drain(800);
            if (in_ready !== 1'b1)
                fail("in_ready did not recover after draining");
        end
    endtask

    //=========================================================================
    // Main
    //=========================================================================
    initial begin
        errors  = 0;
        checked = 0;
        chk_en  = 1'b0;
        e_n = 0; e_wr = 0; e_rd = 0;

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);
        chk_en = 1'b1;

        t_alternating_types();
        t_crc_bad_then_good();
        t_bad_eof_then_good();
        t_trunc_then_next();
        t_trunc_after_seq();
        t_bad_type_len();
        t_idle_and_zeros();
        t_payload_5a();
        t_no_flush_on_error();
        t_max_payload_stall();

        chk_en = 1'b0;
        repeat (10) @(posedge clk);
        if (e_n != 0) fail("expected-results queue not empty at end");
        if (out_valid) fail("unexpected pending result at end");

        if (errors == 0)
            $display("TEST PASSED: %0d results checked", checked);
        else
            $display("TEST FAILED: %0d errors, %0d results checked",
                     errors, checked);
        $finish;
    end

    // Global watchdog so a deadlock cannot hang the simulator.
    initial begin
        repeat (400000) @(posedge clk);
        $display("GLOBAL TIMEOUT at %0t", $time);
        $finish;
    end

endmodule
