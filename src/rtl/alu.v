`timescale 1ns/1ps
// ============================================================================
//  alu.v  -  32-bit integer ALU.  Instantiated twice: ALU0 (pipeline 0) and ALU1 (pipeline 1).
// ============================================================================
`include "rv32_defs.vh"

module alu (
    input  wire [31:0] a,
    input  wire [31:0] b,
    input  wire [3:0]  op,
    output reg  [31:0] y
);
    wire [4:0] sh = b[4:0];

    always @* begin
        case (op)
            `ALU_ADD:  y = a + b;
            `ALU_SUB:  y = a - b;
            `ALU_SLL:  y = a << sh;
            `ALU_SLT:  y = {31'd0, ($signed(a) < $signed(b))};
            `ALU_SLTU: y = {31'd0, (a < b)};
            `ALU_XOR:  y = a ^ b;
            `ALU_SRL:  y = a >> sh;
            `ALU_SRA:  y = $signed(a) >>> sh;
            `ALU_OR:   y = a | b;
            `ALU_AND:  y = a & b;
            default:   y = a + b;
        endcase
    end
endmodule
