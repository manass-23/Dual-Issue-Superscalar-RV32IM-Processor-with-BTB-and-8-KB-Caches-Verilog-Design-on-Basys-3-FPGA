`timescale 1ns/1ps
// ============================================================================
//  execute_stage.v  -  EX stage of the dual-issue core (purely combinational)
//
//    4 x forwarding_unit : rs1/rs2 of pipeline 0 and pipeline 1
//    ALU0 / ALU1         : one integer ALU per pipeline
//    branch_unit         : pipeline 0 only - resolves branches/jumps, detects mispredictions,
//                          computes the recovery PC and trains the predictor
//    muldiv              : pipeline 0 only (optional, HAS_M)
//    ECALL/EBREAK        : detected here ('halt_ex'), flushes everything younger
// ============================================================================
`include "rv32_defs.vh"

module execute_stage #(
    parameter HAS_M = 1
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        adv,
    // ---------------- ID/EX register, pipeline 0 ----------------
    input  wire        a_valid,
    input  wire [31:0] a_pc,
    input  wire [4:0]  a_rs1,
    input  wire [4:0]  a_rs2,
    input  wire [31:0] a_rs1_val,
    input  wire [31:0] a_rs2_val,
    input  wire [31:0] a_imm,
    input  wire [3:0]  a_alu_op,
    input  wire [1:0]  a_a_sel,
    input  wire        a_b_sel,
    input  wire [2:0]  a_funct3,
    input  wire        a_is_branch,
    input  wire        a_is_jal,
    input  wire        a_is_jalr,
    input  wire        a_is_system,
    input  wire        a_is_muldiv,
    input  wire        a_pt,
    input  wire [31:0] a_ptgt,
    // ---------------- ID/EX register, pipeline 1 ----------------
    input  wire        b_valid,
    input  wire [31:0] b_pc,
    input  wire [4:0]  b_rs1,
    input  wire [4:0]  b_rs2,
    input  wire [31:0] b_rs1_val,
    input  wire [31:0] b_rs2_val,
    input  wire [31:0] b_imm,
    input  wire [3:0]  b_alu_op,
    input  wire [1:0]  b_a_sel,
    input  wire        b_b_sel,
    // ---------------- forwarding sources ----------------
    input  wire        xm_a_we, input wire [4:0] xm_a_rd, input wire [31:0] xm_a_val,
    input  wire        xm_b_we, input wire [4:0] xm_b_rd, input wire [31:0] xm_b_val,
    input  wire        wb_a_we, input wire [4:0] wb_a_rd, input wire [31:0] wb_a_val,
    input  wire        wb_b_we, input wire [4:0] wb_b_rd, input wire [31:0] wb_b_val,
    // ---------------- results ----------------
    output wire [31:0] a_result,
    output wire [31:0] a_store_data,
    output wire [31:0] b_result,
    output wire [31:0] b_store_data,
    output wire        ex_busy,
    // ---------------- branch resolution / recovery ----------------
    output wire        redirect,
    output wire [31:0] redirect_pc,
    output wire        halt_ex,
    output wire        bpu_upd_en,
    output wire [31:0] bpu_upd_pc,
    output wire        bpu_upd_taken,
    output wire [31:0] bpu_upd_target,
    output wire        bpu_upd_uncond,
    // statistics
    output wire        ev_branch,
    output wire        ev_mispredict,
    output wire [11:0] dbg_forward
);
    // ---------------------------------------------------------------- forwarding
    wire [31:0] a_op1, a_op2, b_op1, b_op2;
    wire [2:0]  src_a1, src_a2, src_b1, src_b2;

    forwarding_unit u_fwd_a1 (.rs(a_rs1), .rf_val(a_rs1_val),
        .xm_b_we(xm_b_we), .xm_b_rd(xm_b_rd), .xm_b_val(xm_b_val), .xm_a_we(xm_a_we), .xm_a_rd(xm_a_rd), .xm_a_val(xm_a_val),
        .wb_b_we(wb_b_we), .wb_b_rd(wb_b_rd), .wb_b_val(wb_b_val), .wb_a_we(wb_a_we), .wb_a_rd(wb_a_rd), .wb_a_val(wb_a_val),
        .val(a_op1), .src(src_a1));
    forwarding_unit u_fwd_a2 (.rs(a_rs2), .rf_val(a_rs2_val),
        .xm_b_we(xm_b_we), .xm_b_rd(xm_b_rd), .xm_b_val(xm_b_val), .xm_a_we(xm_a_we), .xm_a_rd(xm_a_rd), .xm_a_val(xm_a_val),
        .wb_b_we(wb_b_we), .wb_b_rd(wb_b_rd), .wb_b_val(wb_b_val), .wb_a_we(wb_a_we), .wb_a_rd(wb_a_rd), .wb_a_val(wb_a_val),
        .val(a_op2), .src(src_a2));
    forwarding_unit u_fwd_b1 (.rs(b_rs1), .rf_val(b_rs1_val),
        .xm_b_we(xm_b_we), .xm_b_rd(xm_b_rd), .xm_b_val(xm_b_val), .xm_a_we(xm_a_we), .xm_a_rd(xm_a_rd), .xm_a_val(xm_a_val),
        .wb_b_we(wb_b_we), .wb_b_rd(wb_b_rd), .wb_b_val(wb_b_val), .wb_a_we(wb_a_we), .wb_a_rd(wb_a_rd), .wb_a_val(wb_a_val),
        .val(b_op1), .src(src_b1));
    forwarding_unit u_fwd_b2 (.rs(b_rs2), .rf_val(b_rs2_val),
        .xm_b_we(xm_b_we), .xm_b_rd(xm_b_rd), .xm_b_val(xm_b_val), .xm_a_we(xm_a_we), .xm_a_rd(xm_a_rd), .xm_a_val(xm_a_val),
        .wb_b_we(wb_b_we), .wb_b_rd(wb_b_rd), .wb_b_val(wb_b_val), .wb_a_we(wb_a_we), .wb_a_rd(wb_a_rd), .wb_a_val(wb_a_val),
        .val(b_op2), .src(src_b2));

    assign dbg_forward = {src_b2, src_b1, src_a2, src_a1};

    // ---------------------------------------------------------------- ALU 0 / ALU 1
    wire [31:0] a_alu_a = (a_a_sel == `ASEL_PC) ? a_pc : (a_a_sel == `ASEL_ZERO) ? 32'd0 : a_op1;
    wire [31:0] a_alu_b = a_b_sel ? a_imm : a_op2;
    wire [31:0] a_alu_y;
    alu u_alu0 (.a(a_alu_a), .b(a_alu_b), .op(a_alu_op), .y(a_alu_y));

    wire [31:0] b_alu_a = (b_a_sel == `ASEL_PC) ? b_pc : (b_a_sel == `ASEL_ZERO) ? 32'd0 : b_op1;
    wire [31:0] b_alu_b = b_b_sel ? b_imm : b_op2;
    wire [31:0] b_alu_y;
    alu u_alu1 (.a(b_alu_a), .b(b_alu_b), .op(b_alu_op), .y(b_alu_y));

    // ---------------------------------------------------------------- M extension (pipeline 0)
    wire [31:0] md_result;
    generate
        if (HAS_M != 0) begin : g_m
            muldiv u_md (
                .clk(clk), .rst(rst), .adv(adv),
                .valid(a_valid & a_is_muldiv), .funct3(a_funct3),
                .a(a_op1), .b(a_op2),
                .busy(ex_busy), .result(md_result)
            );
        end else begin : g_nom
            assign ex_busy   = 1'b0;
            assign md_result = 32'd0;
        end
    endgenerate

    // ---------------------------------------------------------------- branch unit (pipeline 0)
    wire        br_taken, br_is_ctrl, br_mispredict;
    wire [31:0] br_target, br_next_pc;
    branch_unit u_br (
        .valid(a_valid), .is_branch(a_is_branch), .is_jal(a_is_jal), .is_jalr(a_is_jalr),
        .funct3(a_funct3), .pc(a_pc), .imm(a_imm), .rs1(a_op1), .rs2(a_op2),
        .pred_taken(a_pt), .pred_target(a_ptgt),
        .is_ctrl(br_is_ctrl), .taken(br_taken), .target(br_target),
        .next_pc(br_next_pc), .mispredict(br_mispredict)
    );

    // ---------------------------------------------------------------- results
    assign a_result     = (a_is_jal | a_is_jalr) ? (a_pc + 32'd4) :     // link address
                          a_is_muldiv            ? md_result      : a_alu_y;
    assign a_store_data = a_op2;
    assign b_result     = b_alu_y;
    assign b_store_data = b_op2;

    // ---------------------------------------------------------------- recovery / halt
    assign halt_ex     = a_valid & a_is_system;
    assign redirect    = br_mispredict | halt_ex;
    assign redirect_pc = halt_ex ? a_pc : br_next_pc;

    assign bpu_upd_en     = a_valid & br_is_ctrl;
    assign bpu_upd_pc     = a_pc;
    assign bpu_upd_taken  = br_taken;
    assign bpu_upd_target = br_target;
    assign bpu_upd_uncond = a_is_jal | a_is_jalr;

    assign ev_branch     = a_valid & br_is_ctrl;
    assign ev_mispredict = br_mispredict;
endmodule
