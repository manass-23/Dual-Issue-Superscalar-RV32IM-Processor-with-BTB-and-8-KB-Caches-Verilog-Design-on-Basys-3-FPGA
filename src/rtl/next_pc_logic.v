`timescale 1ns/1ps
// ============================================================================
//  next_pc_logic.v  -  Next-PC logic of the IF stage (paper section III-D, Fig. 4)
//
//  Selects the next fetch address: recovery PC, held PC, predicted target, PC+4 or PC+8.
//  Priority (highest first):
//    1. redirect    : branch misprediction recovery or ECALL/EBREAK (from the EX stage)
//    2. hold        : ID stage stalled, or the instruction memory/cache is not ready -> keep PC
//    3. pred0_taken : the instruction in fetch slot 0 is a predicted-taken branch -> its target
//    4. rollback    : the IIU puts the second instruction of the ID pair into the hold register.
//       or !v1        Next cycle the ID stage uses only slot 0 of the new pair, so only ONE
//                     fetched instruction is used -> next PC = PC+4.
//                     The same applies when the fetch gives only one instruction (v1 = 0).
//    5. pred1_taken : the instruction in fetch slot 1 is a predicted-taken branch -> its target
//    6. otherwise   : both instructions are used -> PC+8
//  Items 4 and 6 are the "rollback" / "PC+4 or PC+8" mechanism of the paper (Table I).
// ============================================================================
module next_pc_logic (
    input  wire [31:0] pc,
    input  wire        redirect,
    input  wire [31:0] redirect_pc,
    input  wire        hold,
    input  wire        pred0_taken,
    input  wire [31:0] pred0_target,
    input  wire        pred1_taken,
    input  wire [31:0] pred1_target,
    input  wire        v1,
    input  wire        rollback,
    output reg  [31:0] pc_next
);
    always @* begin
        if (redirect)              pc_next = redirect_pc;
        else if (hold)             pc_next = pc;
        else if (pred0_taken)      pc_next = pred0_target;
        else if (rollback || !v1)  pc_next = pc + 32'd4;
        else if (pred1_taken)      pc_next = pred1_target;
        else                       pc_next = pc + 32'd8;
    end
endmodule
