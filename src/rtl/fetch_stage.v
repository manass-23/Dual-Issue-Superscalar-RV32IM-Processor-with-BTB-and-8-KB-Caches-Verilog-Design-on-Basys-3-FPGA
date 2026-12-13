`timescale 1ns/1ps
// ============================================================================
//  fetch_stage.v  -  IF stage of the dual-issue core
//
//  * PC register
//  * dual instruction fetch: the instruction memory (or the I-cache) gives the words at PC
//    and PC+4 in the same cycle (paper Fig. 2). imem_v1 = 0 means that only the first word
//    is available (for example, PC points to the last word of a cache block).
//  * branch prediction for both fetched instructions (bpu.v)
//  * next-PC logic (next_pc_logic.v)
//  The fetched pair (valid bits, instructions, predictions) is combinational.
//  The IF/ID pipeline register is in superscalar_core.v.
// ============================================================================
module fetch_stage #(
    parameter RESET_PC  = 32'h00000000,
    parameter USE_BPU   = 1,
    parameter BTB_IDX_W = 4
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        adv,
    // control from later stages
    input  wire        redirect,
    input  wire [31:0] redirect_pc,
    input  wire        stall,            // ID stage load-use stall
    input  wire        rollback,         // IIU: second instruction was put in the hold register
    input  wire        halt_fetch,       // stop fetching (ECALL/EBREAK reached EX)
    // predictor training (from EX)
    input  wire        bpu_upd_en,
    input  wire [31:0] bpu_upd_pc,
    input  wire        bpu_upd_taken,
    input  wire [31:0] bpu_upd_target,
    input  wire        bpu_upd_uncond,
    // instruction memory / I-cache port
    output wire        imem_req,
    output wire [31:0] imem_pc,
    input  wire [31:0] imem_inst0,
    input  wire [31:0] imem_inst1,
    input  wire        imem_ready,
    input  wire        imem_v1,
    // fetched pair
    output wire        f_v0,
    output wire        f_v1,
    output wire [31:0] f_pc,
    output wire [31:0] f_inst0,
    output wire [31:0] f_inst1,
    output wire        f_pt0,
    output wire        f_pt1,
    output wire [31:0] f_ptgt0,
    output wire [31:0] f_ptgt1,
    output wire [31:0] pc_out
);
    reg  [31:0] pc;
    wire [31:0] pc_next;
    wire [31:0] pc_p4 = pc + 32'd4;

    assign imem_pc  = pc;
    assign imem_req = ~halt_fetch;
    assign pc_out   = pc;

    // ---- branch prediction (two lookups) ---------------------------------------------
    wire        t0, t1;
    wire [31:0] g0, g1;
    generate
        if (USE_BPU != 0) begin : g_bpu
            bpu #(.IDX_W(BTB_IDX_W)) u_bpu (
                .clk(clk), .rst(rst),
                .pc0(pc), .pc1(pc_p4),
                .pred_taken0(t0), .pred_target0(g0),
                .pred_taken1(t1), .pred_target1(g1),
                .upd_en(bpu_upd_en), .upd_pc(bpu_upd_pc), .upd_taken(bpu_upd_taken),
                .upd_target(bpu_upd_target), .upd_uncond(bpu_upd_uncond)
            );
        end else begin : g_nobpu
            assign t0 = 1'b0;
            assign g0 = 32'd0;
            assign t1 = 1'b0;
            assign g1 = 32'd0;
        end
    endgenerate

    // ---- the fetched pair ---------------------------------------------------------------
    wire fetch_ok = imem_ready & ~halt_fetch;

    assign f_v0    = fetch_ok;
    assign f_pt0   = t0 & f_v0;
    assign f_v1    = fetch_ok & imem_v1 & ~f_pt0;     // after a predicted-taken branch the next word is wrong-path
    assign f_pt1   = t1 & f_v1;
    assign f_pc    = pc;
    assign f_inst0 = imem_inst0;
    assign f_inst1 = imem_inst1;
    assign f_ptgt0 = g0;
    assign f_ptgt1 = g1;

    // ---- next PC --------------------------------------------------------------------------
    next_pc_logic u_npc (
        .pc(pc),
        .redirect(redirect), .redirect_pc(redirect_pc),
        .hold(stall | ~fetch_ok),
        .pred0_taken(f_pt0), .pred0_target(g0),
        .pred1_taken(f_pt1), .pred1_target(g1),
        .v1(f_v1), .rollback(rollback),
        .pc_next(pc_next)
    );

    always @(posedge clk) begin
        if (rst)      pc <= RESET_PC;
        else if (adv) pc <= pc_next;
    end
endmodule
