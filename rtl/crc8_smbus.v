`timescale 1ns/1ps
// CRC-8/SMBUS: poly 0x07, init 0x00, refin=false, refout=false, xorout=0x00.
// MSB-first, one data byte per call, fully combinational.
module crc8_smbus (
    input  wire [7:0] crc_in,
    input  wire [7:0] data_in,
    output wire [7:0] crc_out
);
    function [7:0] step;
        input [7:0] c;
        input [7:0] d;
        integer i;
        reg [7:0] x;
        begin
            x = c;
            for (i = 0; i < 8; i = i + 1)
                x = {x[6:0], 1'b0} ^ (8'h07 & {8{x[7] ^ d[7-i]}});
            step = x;
        end
    endfunction

    assign crc_out = step(crc_in, data_in);
endmodule
