`timescale 1ns/1ps
// ============================================================================
//  decode_stage.v  -  ID stage of the dual-issue core
//
//    candidate selection  : c0 = hold register (if valid) else IF/ID slot 0
//                           c1 = IF/ID slot 0 (if hold valid, slot 1 is dropped and re-fetched)
//                                else IF/ID slot 1
//    two decoders         : decoder.v x2
//    Instruction Issuing Unit (iiu.v) : dependency checker + load-use hazard unit + issue decision
//    hold register        : hold_register.v
//    register file        : regfile.v (4 read ports, 2 write ports driven by the WB stage)
//  Outputs are the decoded instructions + operand values for pipeline 0 (lane A) and
//  pipeline 1 (lane B); lane A is always the OLDER instruction.
// ============================================================================
module decode_stage #(
    parameter HAS_M       = 1,
    parameter DUAL_ISSUE  = 1,
    parameter RUNTIME_DUAL = 0
) (
    input wire single_issue,
    input  wire        clk,
    input  wire        rst,
    input  wire        adv,
    input  wire        flush,
    // IF/ID register
    input  wire        p_v0,
    input  wire        p_v1,
    input  wire [31:0] p_pc,
    input  wire [31:0] p_inst0,
    input  wire [31:0] p_inst1,
    input  wire        p_pt0,
    input  wire        p_pt1,
    input  wire [31:0] p_ptgt0,
    input  wire [31:0] p_ptgt1,
    // load in EX
    input  wire        ex_ld_valid,
    input  wire [4:0]  ex_ld_rd,
    // write-back ports
    input  wire        wb_we_a,
    input  wire [4:0]  wb_rd_a,
    input  wire [31:0] wb_data_a,
    input  wire        wb_we_b,
    input  wire [4:0]  wb_rd_b,
    input  wire [31:0] wb_data_b,
    // debug register read
    input  wire [4:0]  dbg_addr,
    output wire [31:0] dbg_data,
    // issue control
    output wire        issue_a,
    output wire        issue_b,
    output wire        stall,
    output wire        rollback,
    output wire        hold_valid,
    // ---------------- lane A (pipeline 0) ----------------
    output wire [31:0] a_pc,
    output wire [31:0] a_inst,
    output wire        a_pt,
    output wire [31:0] a_ptgt,
    output wire [4:0]  a_rs1,
    output wire [4:0]  a_rs2,
    output wire [4:0]  a_rd,
    output wire [31:0] a_rs1_val,
    output wire [31:0] a_rs2_val,
    output wire [31:0] a_imm,
    output wire [3:0]  a_alu_op,
    output wire [1:0]  a_a_sel,
    output wire        a_b_sel,
    output wire [2:0]  a_funct3,
    output wire        a_writes_rd,
    output wire        a_is_load,
    output wire        a_is_store,
    output wire        a_is_branch,
    output wire        a_is_jal,
    output wire        a_is_jalr,
    output wire        a_is_system,
    output wire        a_is_muldiv,
    // ---------------- lane B (pipeline 1) ----------------
    output wire [31:0] b_pc,
    output wire [31:0] b_inst,
    output wire        b_pt,
    output wire [31:0] b_ptgt,
    output wire [4:0]  b_rs1,
    output wire [4:0]  b_rs2,
    output wire [4:0]  b_rd,
    output wire [31:0] b_rs1_val,
    output wire [31:0] b_rs2_val,
    output wire [31:0] b_imm,
    output wire [3:0]  b_alu_op,
    output wire [1:0]  b_a_sel,
    output wire        b_b_sel,
    output wire [2:0]  b_funct3,
    output wire        b_writes_rd,
    output wire        b_is_load,
    output wire        b_is_store,
    output wire        b_is_branch,
    output wire        b_is_jal,
    output wire        b_is_jalr,
    output wire        b_is_system,
    output wire        b_is_muldiv,
    // statistics
    output wire        ev_raw,
    output wire        ev_waw,
    output wire        ev_struct,
    output wire        ev_lane
);
    // ---- hold register state --------------------------------------------------------
    wire        hold_v, hold_pt;
    wire [31:0] hold_inst, hold_pc, hold_ptgt;
    assign hold_valid = hold_v;

    // ---- candidate selection ---------------------------------------------------------
    wire        c0_v    = hold_v | p_v0;
    wire [31:0] c0_inst = hold_v ? hold_inst : p_inst0;
    wire [31:0] c0_pc   = hold_v ? hold_pc   : p_pc;
    wire        c0_pt   = hold_v ? hold_pt   : p_pt0;
    wire [31:0] c0_ptgt = hold_v ? hold_ptgt : p_ptgt0;

    wire        c1_v    = hold_v ? p_v0    : p_v1;
    wire [31:0] c1_inst = hold_v ? p_inst0 : p_inst1;
    wire [31:0] c1_pc   = hold_v ? p_pc    : (p_pc + 32'd4);
    wire        c1_pt   = hold_v ? p_pt0   : p_pt1;
    wire [31:0] c1_ptgt = hold_v ? p_ptgt0 : p_ptgt1;

    // ---- decoders -----------------------------------------------------------------------
    wire [2:0]  d0_funct3, d1_funct3;
    wire        d0_uses_rs1, d0_uses_rs2, d0_writes, d0_load, d0_store, d0_branch, d0_jal, d0_jalr, d0_system, d0_muldiv, d0_lane_b, d0_illegal;
    wire        d1_uses_rs1, d1_uses_rs2, d1_writes, d1_load, d1_store, d1_branch, d1_jal, d1_jalr, d1_system, d1_muldiv, d1_lane_b, d1_illegal;

    decoder #(.HAS_M(HAS_M)) u_dec0 (
        .inst(c0_inst), .rs1(a_rs1), .rs2(a_rs2), .rd(a_rd), .funct3(d0_funct3), .imm(a_imm),
        .alu_op(a_alu_op), .a_sel(a_a_sel), .b_sel(a_b_sel),
        .uses_rs1(d0_uses_rs1), .uses_rs2(d0_uses_rs2), .writes_rd(d0_writes),
        .is_load(d0_load), .is_store(d0_store), .is_branch(d0_branch), .is_jal(d0_jal), .is_jalr(d0_jalr),
        .is_system(d0_system), .is_muldiv(d0_muldiv), .lane_b_ok(d0_lane_b), .illegal(d0_illegal)
    );
    decoder #(.HAS_M(HAS_M)) u_dec1 (
        .inst(c1_inst), .rs1(b_rs1), .rs2(b_rs2), .rd(b_rd), .funct3(d1_funct3), .imm(b_imm),
        .alu_op(b_alu_op), .a_sel(b_a_sel), .b_sel(b_b_sel),
        .uses_rs1(d1_uses_rs1), .uses_rs2(d1_uses_rs2), .writes_rd(d1_writes),
        .is_load(d1_load), .is_store(d1_store), .is_branch(d1_branch), .is_jal(d1_jal), .is_jalr(d1_jalr),
        .is_system(d1_system), .is_muldiv(d1_muldiv), .lane_b_ok(d1_lane_b), .illegal(d1_illegal)
    );

    // ---- Instruction Issuing Unit ---------------------------------------------------------
    wire hold_load;
    iiu #(.DUAL_ISSUE(DUAL_ISSUE), .RUNTIME_DUAL(RUNTIME_DUAL)) u_iiu (
        .single_issue(single_issue),
        .c0_v(c0_v), .c1_v(c1_v),
        .c0_uses_rs1(d0_uses_rs1), .c0_uses_rs2(d0_uses_rs2), .c0_rs1(a_rs1), .c0_rs2(a_rs2),
        .c0_writes_rd(d0_writes), .c0_rd(a_rd), .c0_is_load(d0_load), .c0_is_store(d0_store), .c0_is_system(d0_system),
        .c1_uses_rs1(d1_uses_rs1), .c1_uses_rs2(d1_uses_rs2), .c1_rs1(b_rs1), .c1_rs2(b_rs2),
        .c1_writes_rd(d1_writes), .c1_rd(b_rd), .c1_is_store(d1_store), .c1_lane_b_ok(d1_lane_b),
        .ex_ld_valid(ex_ld_valid), .ex_ld_rd(ex_ld_rd),
        .issue_a(issue_a), .issue_b(issue_b), .stall(stall), .hold_load(hold_load),
        .ev_raw(ev_raw), .ev_waw(ev_waw), .ev_struct(ev_struct), .ev_lane(ev_lane)
    );
    assign rollback = hold_load;

    // ---- hold register -----------------------------------------------------------------------
    hold_register u_hold (
        .clk(clk), .rst(rst), .adv(adv), .stall(stall), .flush(flush), .load(hold_load),
        .d_inst(c1_inst), .d_pc(c1_pc), .d_pt(c1_pt), .d_ptgt(c1_ptgt),
        .q_valid(hold_v), .q_inst(hold_inst), .q_pc(hold_pc), .q_pt(hold_pt), .q_ptgt(hold_ptgt)
    );

    // ---- register file (reads in ID, writes from WB) ------------------------------------------
    regfile u_rf (
        .clk(clk), .rst(rst),
        .a_ra1(a_rs1), .a_ra2(a_rs2), .b_ra1(b_rs1), .b_ra2(b_rs2),
        .a_rd1(a_rs1_val), .a_rd2(a_rs2_val), .b_rd1(b_rs1_val), .b_rd2(b_rs2_val),
        .we_a(wb_we_a), .wa_a(wb_rd_a), .wd_a(wb_data_a),
        .we_b(wb_we_b), .wa_b(wb_rd_b), .wd_b(wb_data_b),
        .dbg_addr(dbg_addr), .dbg_data(dbg_data)
    );

    // ---- lane outputs ---------------------------------------------------------------------------
    assign a_pc = c0_pc;   assign a_inst = c0_inst;   assign a_pt = c0_pt;   assign a_ptgt = c0_ptgt;
    assign b_pc = c1_pc;   assign b_inst = c1_inst;   assign b_pt = c1_pt;   assign b_ptgt = c1_ptgt;

    assign a_funct3 = d0_funct3;   assign b_funct3 = d1_funct3;
    assign a_writes_rd = d0_writes; assign b_writes_rd = d1_writes;
    assign a_is_load = d0_load;     assign b_is_load = d1_load;
    assign a_is_store = d0_store;   assign b_is_store = d1_store;
    assign a_is_branch = d0_branch; assign b_is_branch = d1_branch;
    assign a_is_jal = d0_jal;       assign b_is_jal = d1_jal;
    assign a_is_jalr = d0_jalr;     assign b_is_jalr = d1_jalr;
    assign a_is_system = d0_system; assign b_is_system = d1_system;
    assign a_is_muldiv = d0_muldiv; assign b_is_muldiv = d1_muldiv;
endmodule
