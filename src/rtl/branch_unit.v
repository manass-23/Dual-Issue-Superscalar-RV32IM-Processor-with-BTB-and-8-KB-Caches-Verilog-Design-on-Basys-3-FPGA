`timescale 1ns/1ps
// ============================================================================
//  branch_unit.v  -  branch / jump resolution and misprediction detection (EX stage, pipeline 0)
//
//    taken      : actual direction (BEQ/BNE/BLT/BGE/BLTU/BGEU condition, JAL and JALR always taken)
//    target     : actual target address (PC+imm for branches and JAL, (rs1+imm)&~1 for JALR)
//    next_pc    : the address that must be fetched after this instruction = "recovery PC"
//    mispredict : prediction made in IF (pred_taken/pred_target) differs from reality.
//                 It is evaluated for every valid instruction of pipeline 0, so a wrongly
//                 predicted non-branch is also repaired.
// ============================================================================
module branch_unit (
    input  wire        valid,
    input  wire        is_branch,
    input  wire        is_jal,
    input  wire        is_jalr,
    input  wire [2:0]  funct3,
    input  wire [31:0] pc,
    input  wire [31:0] imm,
    input  wire [31:0] rs1,
    input  wire [31:0] rs2,
    input  wire        pred_taken,
    input  wire [31:0] pred_target,
    output wire        is_ctrl,
    output wire        taken,
    output wire [31:0] target,
    output wire [31:0] next_pc,
    output wire        mispredict
);
    wire eq  = (rs1 == rs2);
    wire lt  = ($signed(rs1) < $signed(rs2));
    wire ltu = (rs1 < rs2);

    reg cond;
    always @* begin
        case (funct3)
            3'b000:  cond = eq;
            3'b001:  cond = ~eq;
            3'b100:  cond = lt;
            3'b101:  cond = ~lt;
            3'b110:  cond = ltu;
            3'b111:  cond = ~ltu;
            default: cond = 1'b0;
        endcase
    end

    wire [31:0] br_target = pc + imm;
    wire [31:0] jr_target = (rs1 + imm) & 32'hFFFFFFFE;

    assign is_ctrl = is_branch | is_jal | is_jalr;
    assign taken   = is_jal | is_jalr | (is_branch & cond);
    assign target  = is_jalr ? jr_target : br_target;
    assign next_pc = taken ? target : (pc + 32'd4);

    assign mispredict = valid & ((taken != pred_taken) | (taken & pred_taken & (target != pred_target)));
endmodule
