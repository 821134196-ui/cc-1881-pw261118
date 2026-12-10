`timescale 1ns/1ps
//=============================================================================
// serial_frame_rx
//
// Byte-serial framed receiver with two 64-byte-deep result slots.
//
// Wire format (all bytes are raw):
//
//   SOF (0xA5)
//   SEQ
//   TYPE            (0x01 = A, 0x02 = B)
//   LEN             (0..64 payload bytes)
//   PAYLOAD[0..LEN-1]
//   CRC             A: 1 byte  (CRC-8/SMBUS)
//                   B: 2 bytes (CRC-16/IBM-3740, low byte first)
//   EOF (0x5A)
//
// Both CRCs start from their named init values and cover TYPE, LEN and
// PAYLOAD in wire order.  SEQ, SOF, EOF and the CRC bytes are not covered.
//
// SOF is the only resynchronisation marker.  It may appear at any byte
// boundary; if a frame is in flight, that (old) frame is reported as
// truncated and the new frame starts on the very next byte slot.  SOF is
// therefore reserved and must not appear in SEQ/TYPE/LEN/PAYLOAD/CRC.
// EOF is only meaningful at its own position, so 0x5A is allowed as data.
//
// in_valid == 0 is an idle byte slot, not a received 0x00.  A frame pauses
// across idle cycles; a real 0x00 with in_valid == 1 is payload data.
//
// Results go to a 2-entry register FIFO holding the full payload plus
// header.  While the downstream stalls one result, reception of the next
// frame continues.  in_ready falls only when both slots are occupied and
// nothing is consumed in this cycle; an error never flushes the queue.
//
// Error codes: 0=OK, 1=TRUNC, 2=CRC, 3=EOF, 4=TYPE, 5=LEN.
// out_seq is always the sequence number of the frame that produced the
// result (the old frame, for a truncated one).  out_len is the number of
// payload bytes actually stored; bytes beyond it are stale.  An ERR_LEN
// result stores no payload (len 0).  A frame cut before its sequence byte
// was received has no reportable number and is silently replaced.
//=============================================================================
module serial_frame_rx #(
    parameter [7:0] SOF_BYTE = 8'hA5,
    parameter [7:0] EOF_BYTE = 8'h5A,
    parameter [7:0] TYPE_A   = 8'h01,
    parameter [7:0] TYPE_B   = 8'h02
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         in_valid,
    input  wire [7:0]   in_byte,
    output wire         in_ready,

    output wire         out_valid,
    input  wire         out_ready,
    output wire [7:0]   out_seq,
    output wire [7:0]   out_type,
    output wire [7:0]   out_len,
    output wire [2:0]   out_err,
    output wire [511:0] out_payload
);

    localparam [2:0] ERR_NONE  = 3'd0;
    localparam [2:0] ERR_TRUNC = 3'd1;
    localparam [2:0] ERR_CRC   = 3'd2;
    localparam [2:0] ERR_EOF   = 3'd3;
    localparam [2:0] ERR_TYPE  = 3'd4;
    localparam [2:0] ERR_LEN   = 3'd5;

    localparam [3:0] S_HUNT   = 4'd0;
    localparam [3:0] S_SEQ    = 4'd1;
    localparam [3:0] S_TYPE   = 4'd2;
    localparam [3:0] S_LEN    = 4'd3;
    localparam [3:0] S_PAY    = 4'd4;
    localparam [3:0] S_CRC_A  = 4'd5;
    localparam [3:0] S_CRC_B0 = 4'd6;
    localparam [3:0] S_CRC_B1 = 4'd7;
    localparam [3:0] S_EOF    = 4'd8;

    reg  [3:0]   state;
    reg  [7:0]   seq_reg;
    reg  [7:0]   type_reg;
    reg  [7:0]   len_reg;
    reg  [6:0]   idx;          // payload bytes stored so far, 0..64
    reg  [7:0]   crc8_acc;
    reg  [15:0]  crc16_acc;
    reg  [7:0]   crc16_lo;
    reg  [511:0] pay_buf;      // payload of the frame being received

    // 2-entry result FIFO.
    reg  [511:0] m_pay  [0:1];
    reg  [7:0]   m_seq  [0:1];
    reg  [7:0]   m_type [0:1];
    reg  [7:0]   m_len  [0:1];
    reg  [2:0]   m_err  [0:1];
    reg  [1:0]   count;
    reg          rd_ptr;
    reg          wr_ptr;

    // Control produced by the byte-boundary decoder.
    reg          push;
    reg  [7:0]   push_seq;
    reg  [7:0]   push_type;
    reg  [7:0]   push_len;
    reg  [2:0]   push_err;
    reg          ld_seq;
    reg          ld_type;
    reg          ld_len;
    reg          clr_idx;
    reg          inc_idx;
    reg          crc_init;
    reg          crc8_upd;
    reg          crc16_upd;
    reg          crc_lo_ld;
    reg          pay_we;
    reg  [3:0]   nstate;

    wire         pop        = out_valid && out_ready;
    wire [1:0]   count_plus = count + (push ? 2'd1 : 2'd0);
    wire [1:0]   count_next = pop ? (count_plus - 2'd1) : count_plus;
    wire         byte_fire  = in_valid && in_ready;
    wire [7:0]   crc8_nxt;
    wire [15:0]  crc16_nxt;

    assign out_valid   = (count != 2'd0);
    assign out_seq     = m_seq [rd_ptr];
    assign out_type    = m_type[rd_ptr];
    assign out_len     = m_len [rd_ptr];
    assign out_err     = m_err [rd_ptr];
    assign out_payload = m_pay [rd_ptr];

    // Ready unless both result slots are full and none is consumed.
    assign in_ready = (count != 2'd2) || pop;

    crc8_smbus u_crc8 (
        .crc_in  (crc8_acc),
        .data_in (in_byte),
        .crc_out (crc8_nxt)
    );

    crc16_ibm3740 u_crc16 (
        .crc_in  (crc16_acc),
        .data_in (in_byte),
        .crc_out (crc16_nxt)
    );

    //------------------------------------------------------------------
    // Byte-boundary decoder.  Uses the byte presented this cycle only.
    //------------------------------------------------------------------
    always @(*) begin
        nstate    = state;
        push      = 1'b0;
        push_seq  = seq_reg;
        push_type = type_reg;
        push_len  = {1'b0, idx};
        push_err  = ERR_NONE;
        ld_seq    = 1'b0;
        ld_type   = 1'b0;
        ld_len    = 1'b0;
        clr_idx   = 1'b0;
        inc_idx   = 1'b0;
        crc_init  = 1'b0;
        crc8_upd  = 1'b0;
        crc16_upd = 1'b0;
        crc_lo_ld = 1'b0;
        pay_we    = 1'b0;

        if (byte_fire) begin
            if (in_byte == SOF_BYTE) begin
                // Resynchronise here.  Report the old frame only if its
                // sequence byte had already been received.
                if ((state != S_HUNT) && (state != S_SEQ)) begin
                    push     = 1'b1;
                    push_err = ERR_TRUNC;
                end
                nstate   = S_SEQ;
                clr_idx  = 1'b1;
                crc_init = 1'b1;
            end else begin
                case (state)
                    S_HUNT: nstate = S_HUNT;

                    S_SEQ: begin
                        ld_seq = 1'b1;
                        nstate = S_TYPE;
                    end

                    S_TYPE: begin
                        if ((in_byte == TYPE_A) || (in_byte == TYPE_B)) begin
                            ld_type   = 1'b1;
                            crc8_upd  = 1'b1;
                            crc16_upd = 1'b1;
                            nstate    = S_LEN;
                        end else begin
                            ld_type   = 1'b1;
                            push      = 1'b1;
                            push_type = in_byte;
                            push_err  = ERR_TYPE;
                            nstate    = S_HUNT;
                        end
                    end

                    S_LEN: begin
                        if (in_byte > 8'd64) begin
                            // Nothing is stored for an over-long frame.
                            push      = 1'b1;
                            push_len  = 8'd0;
                            push_err  = ERR_LEN;
                            nstate    = S_HUNT;
                        end else begin
                            ld_len    = 1'b1;
                            clr_idx   = 1'b1;
                            crc8_upd  = 1'b1;
                            crc16_upd = 1'b1;
                            nstate    = (in_byte == 8'd0)
                                        ? ((type_reg == TYPE_B) ? S_CRC_B0 : S_CRC_A)
                                        : S_PAY;
                        end
                    end

                    S_PAY: begin
                        pay_we    = 1'b1;
                        inc_idx   = 1'b1;
                        crc8_upd  = 1'b1;
                        crc16_upd = 1'b1;
                        nstate    = ({1'b0, idx} + 9'd1 == {1'b0, len_reg})
                                    ? ((type_reg == TYPE_B) ? S_CRC_B0 : S_CRC_A)
                                    : S_PAY;
                    end

                    S_CRC_A: begin
                        if (in_byte != crc8_acc) begin
                            push     = 1'b1;
                            push_err = ERR_CRC;
                            nstate   = S_HUNT;
                        end else begin
                            nstate = S_EOF;
                        end
                    end

                    S_CRC_B0: begin
                        crc_lo_ld = 1'b1;
                        nstate    = S_CRC_B1;
                    end

                    S_CRC_B1: begin
                        if ({in_byte, crc16_lo} != crc16_acc) begin
                            push     = 1'b1;
                            push_err = ERR_CRC;
                            nstate   = S_HUNT;
                        end else begin
                            nstate = S_EOF;
                        end
                    end

                    S_EOF: begin
                        push = 1'b1;
                        if (in_byte != EOF_BYTE)
                            push_err = ERR_EOF;
                        nstate = S_HUNT;
                    end

                    default: nstate = S_HUNT;
                endcase
            end
        end
    end

    //------------------------------------------------------------------
    // Datapath and result FIFO.  Nonblocking throughout: a push and a
    // pay_buf write can never target the same register in one cycle, and
    // a push in the pop cycle must read the old slot value.
    //------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            state     <= S_HUNT;
            seq_reg   <= 8'd0;
            type_reg  <= 8'd0;
            len_reg   <= 8'd0;
            idx       <= 7'd0;
            crc8_acc  <= 8'd0;
            crc16_acc <= 16'hFFFF;
            crc16_lo  <= 8'd0;
            count     <= 2'd0;
            rd_ptr    <= 1'b0;
            wr_ptr    <= 1'b0;
            pay_buf   <= 512'd0;
            m_pay[0]  <= 512'd0;
            m_pay[1]  <= 512'd0;
            m_seq[0]  <= 8'd0;
            m_seq[1]  <= 8'd0;
            m_type[0] <= 8'd0;
            m_type[1] <= 8'd0;
            m_len[0]  <= 8'd0;
            m_len[1]  <= 8'd0;
            m_err[0]  <= 3'd0;
            m_err[1]  <= 3'd0;
        end else begin
            state <= nstate;

            if (crc_init) begin
                crc8_acc  <= 8'd0;
                crc16_acc <= 16'hFFFF;
            end else begin
                if (crc8_upd)  crc8_acc  <= crc8_nxt;
                if (crc16_upd) crc16_acc <= crc16_nxt;
            end

            if (crc_lo_ld) crc16_lo <= in_byte;
            if (ld_seq)    seq_reg  <= in_byte;
            if (ld_type)   type_reg <= in_byte;
            if (ld_len)    len_reg  <= in_byte;

            if (clr_idx)      idx <= 7'd0;
            else if (inc_idx) idx <= idx + 7'd1;

            if (pay_we)
                pay_buf[{idx, 3'b000} +: 8] <= in_byte;

            if (push) begin
                m_pay [wr_ptr] <= pay_buf;
                m_seq [wr_ptr] <= push_seq;
                m_type[wr_ptr] <= push_type;
                m_len [wr_ptr] <= push_len;
                m_err [wr_ptr] <= push_err;
                wr_ptr         <= ~wr_ptr;
            end

            if (pop)
                rd_ptr <= ~rd_ptr;

            count <= count_next;
        end
    end

endmodule
