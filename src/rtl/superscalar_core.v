`timescale 1ns/1ps
// ============================================================================
//  superscalar_core.v  -  32-bit, dual-pipeline, in-order superscalar RV32I(M) core
//                         (paper Fig. 1: 5-stage two-way in-order superscalar pipeline)
//
//        IF            ID                 EX                MEM            WB
//   +----------+  +-----------+      +-----------+      +---------+   +---------+
//   | PC, BPU  |  | decoders  |      | fwd + ALU0|      |  LSU    |   | regfile |
//   | dual     |->| IIU, hold |->A,B | branch,M  |->A,B | 1 access|-> | 2 ports |
//   | fetch    |  | regfile rd|      | fwd + ALU1|      | per cyc |   |         |
//   +----------+  +-----------+      +-----------+      +---------+   +---------+
//      IF/ID reg     ID/EX regs (A,B)    EX/MEM regs (A,B)   MEM/WB regs (A,B)
//
//  Pipeline 0 (lane A) always carries the OLDER instruction of the issued pair and can execute
//  every instruction.  Pipeline 1 (lane B) carries the younger one and executes only simple
//  integer instructions and stores.
//
//  'adv' is the pipeline-advance signal: every register of the core changes only when adv = 1.
//  It is 0 while the divider is running, while the data memory is not ready, after the core has
//  halted, or while the external run_en (single-step) input is low.
// ============================================================================
`include "rv32_defs.vh"

module superscalar_core #(
    parameter RESET_PC   = 32'h00000000,
    parameter HAS_M      = 1,        // 1: RV32M (mul/div) in pipeline 0
    parameter DUAL_ISSUE = 1,
    parameter RUNTIME_DUAL = 0,        // 0: single-issue mode (for speed-up measurements)
    parameter USE_BPU    = 1,        // 0: no branch prediction (always predict not-taken)
    parameter BTB_IDX_W  = 4         // branch target buffer: 2**BTB_IDX_W entries
) (
    input wire single_issue,
    input  wire        clk,
    input  wire        rst,           // synchronous, active high
    input  wire        run_en,        // 1 = run, 0 = freeze the pipeline (single-step on the FPGA)
    // ---------------- instruction memory / I-cache port (dual fetch) ----------------
    output wire        imem_req,
    output wire [31:0] imem_pc,
    input  wire [31:0] imem_inst0,
    input  wire [31:0] imem_inst1,
    input  wire        imem_ready,
    input  wire        imem_v1,
    // ---------------- data memory / D-cache port ----------------
    output wire        dmem_re,
    output wire        dmem_we,
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wstrb,
    output wire        dmem_commit,
    input  wire [31:0] dmem_rdata,
    input  wire        dmem_ready,
    // ---------------- status / debug ----------------
    output wire        halted,
    output wire [31:0] dbg_pc,
    input  wire [4:0]  dbg_reg_addr,
    output wire [31:0] dbg_reg_data,
    output wire        dbg_issue_a,
    output wire        dbg_issue_b,
    output wire        dbg_stall,
    output wire        dbg_redirect,
    output wire        dbg_rollback,
    output wire        dbg_hold_valid,
    output wire        dbg_adv,
    output wire [31:0] dbg_id_inst_a,
    output wire [31:0] dbg_id_inst_b,
    output wire        dbg_raw,
    output wire        dbg_mispred,
    output wire        dbg_mem_busy,
    output wire        dbg_ex_busy,
    output wire [263:0] dbg_stage,
    output wire [11:0] dbg_forward,
    output wire [63:0] dbg_ex_results,
    output wire [1:0] dbg_fetch_valid,
    // ---------------- retirement / store trace (used by the testbench) ----------------
    output wire        ret_a_valid,
    output wire [31:0] ret_a_pc,
    output wire [31:0] ret_a_inst,
    output wire [4:0]  ret_a_rd,
    output wire [31:0] ret_a_data,
    output wire        ret_b_valid,
    output wire [31:0] ret_b_pc,
    output wire [31:0] ret_b_inst,
    output wire [4:0]  ret_b_rd,
    output wire [31:0] ret_b_data,
    output wire        st_valid,
    output wire [31:0] st_addr,
    output wire [31:0] st_data,
    output wire [2:0]  st_funct3,
    // ---------------- performance counters ----------------
    output wire [31:0] perf_cycles,
    output wire [31:0] perf_instret,
    output wire [31:0] perf_dual,
    output wire [31:0] perf_issue,
    output wire [31:0] perf_ldstall,
    output wire [31:0] perf_bubble,
    output wire [31:0] perf_exbusy,
    output wire [31:0] perf_membusy,
    output wire [31:0] perf_branch,
    output wire [31:0] perf_mispred,
    output wire [31:0] perf_icmiss,
    output wire [31:0] perf_dcmiss,
    output wire [31:0] perf_dcwb,
    // ---------------- memory-system events (from the caches, for the counters) ----------------
    input  wire        ev_icmiss,
    input  wire        ev_dcmiss,
    input  wire        ev_dcwb
);
    // ========================================================================
    //  global control
    // ========================================================================
    wire ex_busy;                 // divider running
    wire mem_busy;                // data memory not ready
    reg  halted_r;                // EBREAK/ECALL has retired
    reg  halt_pending;            // EBREAK/ECALL passed EX: stop fetching

    wire adv = run_en & ~halted_r & ~ex_busy & ~mem_busy;

    assign halted      = halted_r;
    assign dmem_commit = adv;

    // ========================================================================
    //  IF stage
    // ========================================================================
    wire        redirect;
    wire [31:0] redirect_pc;
    wire        halt_ex;
    wire        stall_id, rollback, issue_a, issue_b, hold_valid;

    wire        f_v0, f_v1, f_pt0, f_pt1;
    wire [31:0] f_pc, f_inst0, f_inst1, f_ptgt0, f_ptgt1;

    wire        x_bpu_upd_en, x_bpu_upd_taken, x_bpu_upd_uncond;
    wire [31:0] x_bpu_upd_pc, x_bpu_upd_target;

    fetch_stage #(.RESET_PC(RESET_PC), .USE_BPU(USE_BPU), .BTB_IDX_W(BTB_IDX_W)) u_if (
        .clk(clk), .rst(rst), .adv(adv),
        .redirect(redirect), .redirect_pc(redirect_pc),
        .stall(stall_id), .rollback(rollback), .halt_fetch(halt_pending),
        .bpu_upd_en(x_bpu_upd_en & adv), .bpu_upd_pc(x_bpu_upd_pc), .bpu_upd_taken(x_bpu_upd_taken),
        .bpu_upd_target(x_bpu_upd_target), .bpu_upd_uncond(x_bpu_upd_uncond),
        .imem_req(imem_req), .imem_pc(imem_pc), .imem_inst0(imem_inst0), .imem_inst1(imem_inst1),
        .imem_ready(imem_ready), .imem_v1(imem_v1),
        .f_v0(f_v0), .f_v1(f_v1), .f_pc(f_pc), .f_inst0(f_inst0), .f_inst1(f_inst1),
        .f_pt0(f_pt0), .f_pt1(f_pt1), .f_ptgt0(f_ptgt0), .f_ptgt1(f_ptgt1),
        .pc_out(dbg_pc)
    );

    // ---- pipeline flush control ----
    wire clr_ifid, clr_hold, clr_idex, clr_exmem_b;
    flush_unit u_flush (
        .redirect(redirect),
        .clr_ifid(clr_ifid), .clr_hold(clr_hold), .clr_idex(clr_idex), .clr_exmem_b(clr_exmem_b)
    );

    // ========================================================================
    //  IF/ID register   {v0, v1, pc, inst0, inst1, pt0, pt1, ptgt0, ptgt1}
    // ========================================================================
    localparam IFID_W = 164;
    wire [IFID_W-1:0] ifid_d = {f_v0, f_v1, f_pc, f_inst0, f_inst1, f_pt0, f_pt1, f_ptgt0, f_ptgt1};
    wire [IFID_W-1:0] ifid_q;

    pipe_reg #(.W(IFID_W)) u_ifid (
        .clk(clk), .rst(rst), .en(adv & (~stall_id | redirect)), .clr(clr_ifid), .d(ifid_d), .q(ifid_q)
    );

    wire        ifid_v0, ifid_v1, ifid_pt0, ifid_pt1;
    wire [31:0] ifid_pc, ifid_inst0, ifid_inst1, ifid_ptgt0, ifid_ptgt1;
    assign {ifid_v0, ifid_v1, ifid_pc, ifid_inst0, ifid_inst1, ifid_pt0, ifid_pt1, ifid_ptgt0, ifid_ptgt1} = ifid_q;

    // ========================================================================
    //  ID stage (instruction issuing unit + register file)
    // ========================================================================
    // decoded lane A
    wire [31:0] da_pc, da_inst, da_ptgt, da_rs1_val, da_rs2_val, da_imm;
    wire [4:0]  da_rs1, da_rs2, da_rd;
    wire [3:0]  da_alu_op;
    wire [1:0]  da_a_sel;
    wire [2:0]  da_funct3;
    wire        da_pt, da_b_sel, da_writes_rd, da_is_load, da_is_store, da_is_branch, da_is_jal, da_is_jalr, da_is_system, da_is_muldiv;
    // decoded lane B
    wire [31:0] db_pc, db_inst, db_ptgt, db_rs1_val, db_rs2_val, db_imm;
    wire [4:0]  db_rs1, db_rs2, db_rd;
    wire [3:0]  db_alu_op;
    wire [1:0]  db_a_sel;
    wire [2:0]  db_funct3;
    wire        db_pt, db_b_sel, db_writes_rd, db_is_load, db_is_store, db_is_branch, db_is_jal, db_is_jalr, db_is_system, db_is_muldiv;

    // ID/EX outputs (declared here, driven further down)
    wire        idex_a_valid, idex_b_valid;
    wire [31:0] idex_a_pc, idex_a_inst, idex_a_rs1_val, idex_a_rs2_val, idex_a_imm, idex_a_ptgt;
    wire [31:0] idex_b_pc, idex_b_inst, idex_b_rs1_val, idex_b_rs2_val, idex_b_imm, idex_b_ptgt;
    wire [4:0]  idex_a_rs1, idex_a_rs2, idex_a_rd, idex_b_rs1, idex_b_rs2, idex_b_rd;
    wire [3:0]  idex_a_alu_op, idex_b_alu_op;
    wire [1:0]  idex_a_a_sel, idex_b_a_sel;
    wire [2:0]  idex_a_funct3, idex_b_funct3;
    wire        idex_a_b_sel, idex_a_writes_rd, idex_a_is_load, idex_a_is_store, idex_a_is_branch, idex_a_is_jal, idex_a_is_jalr, idex_a_is_system, idex_a_is_muldiv, idex_a_pt;
    wire        idex_b_b_sel, idex_b_writes_rd, idex_b_is_load, idex_b_is_store, idex_b_is_branch, idex_b_is_jal, idex_b_is_jalr, idex_b_is_system, idex_b_is_muldiv, idex_b_pt;

    // write-back ports (driven by the WB stage below)
    wire        wb_we_a, wb_we_b;
    wire [4:0]  wb_rd_a, wb_rd_b;
    wire [31:0] wb_data_a, wb_data_b;

    wire        ev_raw, ev_waw, ev_struct, ev_lane;

    wire        ex_ld_valid = idex_a_valid & idex_a_is_load & idex_a_writes_rd;

    decode_stage #(.HAS_M(HAS_M), .DUAL_ISSUE(DUAL_ISSUE), .RUNTIME_DUAL(RUNTIME_DUAL)) u_id (
        .single_issue(single_issue),
        .clk(clk), .rst(rst), .adv(adv), .flush(clr_hold),
        .p_v0(ifid_v0), .p_v1(ifid_v1), .p_pc(ifid_pc), .p_inst0(ifid_inst0), .p_inst1(ifid_inst1),
        .p_pt0(ifid_pt0), .p_pt1(ifid_pt1), .p_ptgt0(ifid_ptgt0), .p_ptgt1(ifid_ptgt1),
        .ex_ld_valid(ex_ld_valid), .ex_ld_rd(idex_a_rd),
        .wb_we_a(wb_we_a), .wb_rd_a(wb_rd_a), .wb_data_a(wb_data_a),
        .wb_we_b(wb_we_b), .wb_rd_b(wb_rd_b), .wb_data_b(wb_data_b),
        .dbg_addr(dbg_reg_addr), .dbg_data(dbg_reg_data),
        .issue_a(issue_a), .issue_b(issue_b), .stall(stall_id), .rollback(rollback), .hold_valid(hold_valid),
        .a_pc(da_pc), .a_inst(da_inst), .a_pt(da_pt), .a_ptgt(da_ptgt),
        .a_rs1(da_rs1), .a_rs2(da_rs2), .a_rd(da_rd), .a_rs1_val(da_rs1_val), .a_rs2_val(da_rs2_val), .a_imm(da_imm),
        .a_alu_op(da_alu_op), .a_a_sel(da_a_sel), .a_b_sel(da_b_sel), .a_funct3(da_funct3), .a_writes_rd(da_writes_rd),
        .a_is_load(da_is_load), .a_is_store(da_is_store), .a_is_branch(da_is_branch), .a_is_jal(da_is_jal),
        .a_is_jalr(da_is_jalr), .a_is_system(da_is_system), .a_is_muldiv(da_is_muldiv),
        .b_pc(db_pc), .b_inst(db_inst), .b_pt(db_pt), .b_ptgt(db_ptgt),
        .b_rs1(db_rs1), .b_rs2(db_rs2), .b_rd(db_rd), .b_rs1_val(db_rs1_val), .b_rs2_val(db_rs2_val), .b_imm(db_imm),
        .b_alu_op(db_alu_op), .b_a_sel(db_a_sel), .b_b_sel(db_b_sel), .b_funct3(db_funct3), .b_writes_rd(db_writes_rd),
        .b_is_load(db_is_load), .b_is_store(db_is_store), .b_is_branch(db_is_branch), .b_is_jal(db_is_jal),
        .b_is_jalr(db_is_jalr), .b_is_system(db_is_system), .b_is_muldiv(db_is_muldiv),
        .ev_raw(ev_raw), .ev_waw(ev_waw), .ev_struct(ev_struct), .ev_lane(ev_lane)
    );

    // ========================================================================
    //  ID/EX registers (one per pipeline); 'valid' = issue decision of the IIU
    // ========================================================================
    localparam IDEX_W = 227;
    wire [IDEX_W-1:0] idex_a_d = {issue_a, da_pc, da_inst, da_rs1, da_rs2, da_rd, da_rs1_val, da_rs2_val, da_imm,
                                  da_alu_op, da_a_sel, da_b_sel, da_funct3, da_writes_rd, da_is_load, da_is_store,
                                  da_is_branch, da_is_jal, da_is_jalr, da_is_system, da_is_muldiv, da_pt, da_ptgt};
    wire [IDEX_W-1:0] idex_b_d = {issue_b, db_pc, db_inst, db_rs1, db_rs2, db_rd, db_rs1_val, db_rs2_val, db_imm,
                                  db_alu_op, db_a_sel, db_b_sel, db_funct3, db_writes_rd, db_is_load, db_is_store,
                                  db_is_branch, db_is_jal, db_is_jalr, db_is_system, db_is_muldiv, db_pt, db_ptgt};
    wire [IDEX_W-1:0] idex_a_q, idex_b_q;

    pipe_reg #(.W(IDEX_W)) u_idex_a (.clk(clk), .rst(rst), .en(adv), .clr(clr_idex), .d(idex_a_d), .q(idex_a_q));
    pipe_reg #(.W(IDEX_W)) u_idex_b (.clk(clk), .rst(rst), .en(adv), .clr(clr_idex), .d(idex_b_d), .q(idex_b_q));

    assign {idex_a_valid, idex_a_pc, idex_a_inst, idex_a_rs1, idex_a_rs2, idex_a_rd, idex_a_rs1_val, idex_a_rs2_val, idex_a_imm,
            idex_a_alu_op, idex_a_a_sel, idex_a_b_sel, idex_a_funct3, idex_a_writes_rd, idex_a_is_load, idex_a_is_store,
            idex_a_is_branch, idex_a_is_jal, idex_a_is_jalr, idex_a_is_system, idex_a_is_muldiv, idex_a_pt, idex_a_ptgt} = idex_a_q;
    assign {idex_b_valid, idex_b_pc, idex_b_inst, idex_b_rs1, idex_b_rs2, idex_b_rd, idex_b_rs1_val, idex_b_rs2_val, idex_b_imm,
            idex_b_alu_op, idex_b_a_sel, idex_b_b_sel, idex_b_funct3, idex_b_writes_rd, idex_b_is_load, idex_b_is_store,
            idex_b_is_branch, idex_b_is_jal, idex_b_is_jalr, idex_b_is_system, idex_b_is_muldiv, idex_b_pt, idex_b_ptgt} = idex_b_q;

    // ========================================================================
    //  EX stage
    // ========================================================================
    wire [31:0] ex_a_result, ex_a_store_data, ex_b_result, ex_b_store_data;
    wire        ex_ev_branch, ex_ev_mispredict;

    // forwarding sources (EX/MEM and MEM/WB, both pipelines)
    wire        exmem_a_valid, exmem_a_writes_rd, exmem_a_is_load, exmem_a_is_store, exmem_a_is_system;
    wire        exmem_b_valid, exmem_b_writes_rd, exmem_b_is_load, exmem_b_is_store, exmem_b_is_system;
    wire [4:0]  exmem_a_rd, exmem_b_rd;
    wire [2:0]  exmem_a_funct3, exmem_b_funct3;
    wire [31:0] exmem_a_pc, exmem_a_inst, exmem_a_result, exmem_a_store_data;
    wire [31:0] exmem_b_pc, exmem_b_inst, exmem_b_result, exmem_b_store_data;
    wire        memwb_a_valid, memwb_a_writes_rd, memwb_a_is_system;
    wire        memwb_b_valid, memwb_b_writes_rd, memwb_b_is_system;
    wire [4:0]  memwb_a_rd, memwb_b_rd;
    wire [31:0] memwb_a_pc, memwb_a_inst, memwb_a_wdata, memwb_b_pc, memwb_b_inst, memwb_b_wdata;

    wire xm_a_we = exmem_a_valid & exmem_a_writes_rd & ~exmem_a_is_load;   // loads cannot be forwarded from EX/MEM
    wire xm_b_we = exmem_b_valid & exmem_b_writes_rd;
    wire wf_a_we = memwb_a_valid & memwb_a_writes_rd;
    wire wf_b_we = memwb_b_valid & memwb_b_writes_rd;

    execute_stage #(.HAS_M(HAS_M)) u_ex (
        .clk(clk), .rst(rst), .adv(adv),
        .a_valid(idex_a_valid), .a_pc(idex_a_pc), .a_rs1(idex_a_rs1), .a_rs2(idex_a_rs2),
        .a_rs1_val(idex_a_rs1_val), .a_rs2_val(idex_a_rs2_val), .a_imm(idex_a_imm),
        .a_alu_op(idex_a_alu_op), .a_a_sel(idex_a_a_sel), .a_b_sel(idex_a_b_sel), .a_funct3(idex_a_funct3),
        .a_is_branch(idex_a_is_branch), .a_is_jal(idex_a_is_jal), .a_is_jalr(idex_a_is_jalr),
        .a_is_system(idex_a_is_system), .a_is_muldiv(idex_a_is_muldiv), .a_pt(idex_a_pt), .a_ptgt(idex_a_ptgt),
        .b_valid(idex_b_valid), .b_pc(idex_b_pc), .b_rs1(idex_b_rs1), .b_rs2(idex_b_rs2),
        .b_rs1_val(idex_b_rs1_val), .b_rs2_val(idex_b_rs2_val), .b_imm(idex_b_imm),
        .b_alu_op(idex_b_alu_op), .b_a_sel(idex_b_a_sel), .b_b_sel(idex_b_b_sel),
        .xm_a_we(xm_a_we), .xm_a_rd(exmem_a_rd), .xm_a_val(exmem_a_result),
        .xm_b_we(xm_b_we), .xm_b_rd(exmem_b_rd), .xm_b_val(exmem_b_result),
        .wb_a_we(wf_a_we), .wb_a_rd(memwb_a_rd), .wb_a_val(memwb_a_wdata),
        .wb_b_we(wf_b_we), .wb_b_rd(memwb_b_rd), .wb_b_val(memwb_b_wdata),
        .a_result(ex_a_result), .a_store_data(ex_a_store_data), .b_result(ex_b_result), .b_store_data(ex_b_store_data),
        .ex_busy(ex_busy),
        .redirect(redirect), .redirect_pc(redirect_pc), .halt_ex(halt_ex),
        .bpu_upd_en(x_bpu_upd_en), .bpu_upd_pc(x_bpu_upd_pc), .bpu_upd_taken(x_bpu_upd_taken),
        .bpu_upd_target(x_bpu_upd_target), .bpu_upd_uncond(x_bpu_upd_uncond),
        .ev_branch(ex_ev_branch), .ev_mispredict(ex_ev_mispredict), .dbg_forward(dbg_forward)
    );

    // ========================================================================
    //  EX/MEM registers.  Pipeline 1 is squashed when pipeline 0 mispredicts (clr_exmem_b).
    //  {valid, pc, inst, rd, writes_rd, is_load, is_store, is_system, funct3, result, store_data}
    // ========================================================================
    localparam EXMEM_W = 141;
    wire [EXMEM_W-1:0] exmem_a_d = {idex_a_valid, idex_a_pc, idex_a_inst, idex_a_rd, idex_a_writes_rd, idex_a_is_load,
                                    idex_a_is_store, idex_a_is_system, idex_a_funct3, ex_a_result, ex_a_store_data};
    wire [EXMEM_W-1:0] exmem_b_d = {idex_b_valid, idex_b_pc, idex_b_inst, idex_b_rd, idex_b_writes_rd, idex_b_is_load,
                                    idex_b_is_store, idex_b_is_system, idex_b_funct3, ex_b_result, ex_b_store_data};
    wire [EXMEM_W-1:0] exmem_a_q, exmem_b_q;

    pipe_reg #(.W(EXMEM_W)) u_exmem_a (.clk(clk), .rst(rst), .en(adv), .clr(1'b0),        .d(exmem_a_d), .q(exmem_a_q));
    pipe_reg #(.W(EXMEM_W)) u_exmem_b (.clk(clk), .rst(rst), .en(adv), .clr(clr_exmem_b), .d(exmem_b_d), .q(exmem_b_q));

    assign {exmem_a_valid, exmem_a_pc, exmem_a_inst, exmem_a_rd, exmem_a_writes_rd, exmem_a_is_load,
            exmem_a_is_store, exmem_a_is_system, exmem_a_funct3, exmem_a_result, exmem_a_store_data} = exmem_a_q;
    assign {exmem_b_valid, exmem_b_pc, exmem_b_inst, exmem_b_rd, exmem_b_writes_rd, exmem_b_is_load,
            exmem_b_is_store, exmem_b_is_system, exmem_b_funct3, exmem_b_result, exmem_b_store_data} = exmem_b_q;

    // ========================================================================
    //  MEM stage
    // ========================================================================
    wire [31:0] mem_a_wdata;
    wire        mem_is_store;
    wire [31:0] mem_addr, mem_store_data;
    wire [2:0]  mem_funct3;

    memory_stage u_mem (
        .a_valid(exmem_a_valid), .a_is_load(exmem_a_is_load), .a_is_store(exmem_a_is_store), .a_funct3(exmem_a_funct3),
        .a_result(exmem_a_result), .a_store_data(exmem_a_store_data),
        .b_valid(exmem_b_valid), .b_is_store(exmem_b_is_store), .b_funct3(exmem_b_funct3),
        .b_result(exmem_b_result), .b_store_data(exmem_b_store_data),
        .dmem_re(dmem_re), .dmem_we(dmem_we), .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb),
        .dmem_rdata(dmem_rdata), .dmem_ready(dmem_ready),
        .a_wdata(mem_a_wdata), .mem_busy(mem_busy),
        .mem_is_store(mem_is_store), .mem_addr(mem_addr), .mem_store_data(mem_store_data), .mem_funct3(mem_funct3)
    );

    // ========================================================================
    //  MEM/WB registers   {valid, pc, inst, rd, writes_rd, is_system, wdata}
    // ========================================================================
    localparam MEMWB_W = 104;
    wire [MEMWB_W-1:0] memwb_a_d = {exmem_a_valid, exmem_a_pc, exmem_a_inst, exmem_a_rd, exmem_a_writes_rd, exmem_a_is_system, mem_a_wdata};
    wire [MEMWB_W-1:0] memwb_b_d = {exmem_b_valid, exmem_b_pc, exmem_b_inst, exmem_b_rd, exmem_b_writes_rd, exmem_b_is_system, exmem_b_result};
    wire [MEMWB_W-1:0] memwb_a_q, memwb_b_q;

    pipe_reg #(.W(MEMWB_W)) u_memwb_a (.clk(clk), .rst(rst), .en(adv), .clr(1'b0), .d(memwb_a_d), .q(memwb_a_q));
    pipe_reg #(.W(MEMWB_W)) u_memwb_b (.clk(clk), .rst(rst), .en(adv), .clr(1'b0), .d(memwb_b_d), .q(memwb_b_q));

    assign {memwb_a_valid, memwb_a_pc, memwb_a_inst, memwb_a_rd, memwb_a_writes_rd, memwb_a_is_system, memwb_a_wdata} = memwb_a_q;
    assign {memwb_b_valid, memwb_b_pc, memwb_b_inst, memwb_b_rd, memwb_b_writes_rd, memwb_b_is_system, memwb_b_wdata} = memwb_b_q;

    // ========================================================================
    //  WB stage : two register-file write ports
    // ========================================================================
    assign wb_we_a   = adv & memwb_a_valid & memwb_a_writes_rd;
    assign wb_rd_a   = memwb_a_rd;
    assign wb_data_a = memwb_a_wdata;
    assign wb_we_b   = adv & memwb_b_valid & memwb_b_writes_rd;
    assign wb_rd_b   = memwb_b_rd;
    assign wb_data_b = memwb_b_wdata;

    // ========================================================================
    //  halt handling
    // ========================================================================
    always @(posedge clk) begin
        if (rst) begin
            halted_r     <= 1'b0;
            halt_pending <= 1'b0;
        end else begin
            if (adv & halt_ex)                                halt_pending <= 1'b1;
            if (adv & memwb_a_valid & memwb_a_is_system)      halted_r     <= 1'b1;
        end
    end

    // ========================================================================
    //  retirement trace / store trace (for the testbench; removed by synthesis when unused)
    // ========================================================================
    assign ret_a_valid = adv & memwb_a_valid;
    assign ret_a_pc    = memwb_a_pc;
    assign ret_a_inst  = memwb_a_inst;
    assign ret_a_rd    = memwb_a_writes_rd ? memwb_a_rd    : 5'd0;
    assign ret_a_data  = memwb_a_writes_rd ? memwb_a_wdata : 32'd0;
    assign ret_b_valid = adv & memwb_b_valid;
    assign ret_b_pc    = memwb_b_pc;
    assign ret_b_inst  = memwb_b_inst;
    assign ret_b_rd    = memwb_b_writes_rd ? memwb_b_rd    : 5'd0;
    assign ret_b_data  = memwb_b_writes_rd ? memwb_b_wdata : 32'd0;

    assign st_valid  = adv & mem_is_store;
    assign st_addr   = mem_addr;
    assign st_data   = mem_store_data;
    assign st_funct3 = mem_funct3;

    // ========================================================================
    //  performance counters  (CPI / IPC measurement)
    // ========================================================================
    wire ev_issue_a  = adv & issue_a;
    wire ev_dual     = adv & issue_a & issue_b;
    wire ev_ldstall  = adv & stall_id;
    wire ev_bubble   = adv & ~issue_a & ~stall_id;
    wire ev_exbusy   = run_en & ~halted_r & ex_busy;
    wire ev_membusy  = run_en & ~halted_r & mem_busy;
    wire ev_branch   = adv & ex_ev_branch;
    wire ev_mispred  = adv & ex_ev_mispredict;

    perf_counters u_perf (
        .clk(clk), .rst(rst), .running(~halted_r & run_en),
        .ev_ret_a(ret_a_valid), .ev_ret_b(ret_b_valid), .ev_issue_a(ev_issue_a), .ev_dual(ev_dual),
        .ev_ldstall(ev_ldstall), .ev_bubble(ev_bubble), .ev_exbusy(ev_exbusy), .ev_membusy(ev_membusy),
        .ev_branch(ev_branch), .ev_mispred(ev_mispred),
        .ev_icmiss(ev_icmiss), .ev_dcmiss(ev_dcmiss), .ev_dcwb(ev_dcwb),
        .cnt_cycles(perf_cycles), .cnt_instret(perf_instret), .cnt_dual(perf_dual), .cnt_issue(perf_issue),
        .cnt_ldstall(perf_ldstall), .cnt_bubble(perf_bubble), .cnt_exbusy(perf_exbusy), .cnt_membusy(perf_membusy),
        .cnt_branch(perf_branch), .cnt_mispred(perf_mispred),
        .cnt_icmiss(perf_icmiss), .cnt_dcmiss(perf_dcmiss), .cnt_dcwb(perf_dcwb)
    );

    assign dbg_issue_a  = ev_issue_a;
    assign dbg_issue_b  = ev_dual;
    assign dbg_stall    = ev_ldstall;
    assign dbg_redirect = redirect;
    assign dbg_rollback = rollback;
    assign dbg_hold_valid = hold_valid;
    assign dbg_adv = adv;
    assign dbg_id_inst_a = da_inst;
    assign dbg_id_inst_b = db_inst;
    assign dbg_raw = ev_raw;
    assign dbg_mispred = ev_mispred;
    assign dbg_mem_busy = mem_busy;
    assign dbg_ex_busy = ex_busy;
    // Eight 33-bit records, LSB first: ID A/B, EX A/B, MEM A/B, WB A/B.
    // ID valid = accepted issue; other valid bits = occupied stage, even while stalled.
    assign dbg_stage = {memwb_b_valid, memwb_b_pc, memwb_a_valid, memwb_a_pc,
                        exmem_b_valid, exmem_b_pc, exmem_a_valid, exmem_a_pc,
                        idex_b_valid, idex_b_pc, idex_a_valid, idex_a_pc,
                        ev_dual, db_pc, ev_issue_a, da_pc};
    assign dbg_fetch_valid = {f_v1, f_v0};
    assign dbg_ex_results = {ex_b_result, ex_a_result};

    // ========================================================================
    //  simulation-only sanity checks (ignored by synthesis)
    // ========================================================================
    // synthesis translate_off
    always @(posedge clk) begin
        if (!rst && adv) begin
            if (exmem_a_valid && (exmem_a_is_load || exmem_a_is_store) && exmem_b_valid && exmem_b_is_store)
                $display("ASSERT-FAIL @%0t: two data-memory operations in the MEM stage", $time);
            if (idex_b_valid && (idex_b_is_load || idex_b_is_branch || idex_b_is_jal || idex_b_is_jalr ||
                                 idex_b_is_system || idex_b_is_muldiv))
                $display("ASSERT-FAIL @%0t: pipeline-0-only instruction issued in pipeline 1 (pc=%08h)", $time, idex_b_pc);
            if (idex_a_valid && idex_b_valid && idex_a_writes_rd && idex_b_writes_rd && idex_a_rd == idex_b_rd)
                $display("ASSERT-FAIL @%0t: WAW pair issued together (pc=%08h)", $time, idex_a_pc);
        end
    end
    // synthesis translate_on
endmodule
