`timescale 1ns/1ps
// ============================================================================
//  hazard_unit.v  -  load-use hazard detection
//
//  A load executes only in pipeline 0. Its data is available only at the end of MEM.
//  If an instruction in the ID stage needs the register that a load in EX will write,
//  that instruction must wait one cycle:
//     * slot-0 instruction affected -> ID stall (front-end freezes, a bubble goes to EX)
//     * slot-1 instruction affected -> it is not issued (it goes to the hold register)
//  The forwarding network (forwarding_unit.v) solves all other data hazards.
// ============================================================================
module hazard_unit (
    input  wire        ex_ld_valid,     // valid load (rd != x0) in the EX stage of pipeline 0
    input  wire [4:0]  ex_ld_rd,
    input  wire        c0_uses_rs1,
    input  wire        c0_uses_rs2,
    input  wire [4:0]  c0_rs1,
    input  wire [4:0]  c0_rs2,
    input  wire        c1_uses_rs1,
    input  wire        c1_uses_rs2,
    input  wire [4:0]  c1_rs1,
    input  wire [4:0]  c1_rs2,
    output wire        haz0,
    output wire        haz1
);
    assign haz0 = ex_ld_valid & ((c0_uses_rs1 & (c0_rs1 == ex_ld_rd)) | (c0_uses_rs2 & (c0_rs2 == ex_ld_rd)));
    assign haz1 = ex_ld_valid & ((c1_uses_rs1 & (c1_rs1 == ex_ld_rd)) | (c1_uses_rs2 & (c1_rs2 == ex_ld_rd)));
endmodule
