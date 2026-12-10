`timescale 1ns/1ps
// CRC-16/IBM-3740 (a.k.a. CRC-16/CCITT-FALSE):
//   poly 0x1021, init 0xFFFF, refin=false, refout=false, xorout=0x0000.
// MSB-first, one data byte per call, fully combinational.
module crc16_ibm3740 (
    input  wire [15:0] crc_in,
    input  wire [7:0]  data_in,
    output wire [15:0] crc_out
);
    function [15:0] step;
        input [15:0] c;
        input [7:0]  d;
        integer i;
        reg [15:0] x;
        begin
            x = c;
            for (i = 0; i < 8; i = i + 1)
                x = {x[14:0], 1'b0} ^ (16'h1021 & {16{x[15] ^ d[7-i]}});
            step = x;
        end
    endfunction

    assign crc_out = step(crc_in, data_in);
endmodule
