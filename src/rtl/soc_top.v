`timescale 1ns/1ps
// ============================================================================
//  soc_top.v  -  processor system: core + memory system
//
//  USE_CACHE = 1 (default, the final design):
//
//      superscalar_core --IF (2 instr/cycle)--> icache (8 KB, 2-way) --+
//                       --MEM (1 access)------> dcache (8 KB, 2-way) --+--> mem_arbiter --> main_memory (64 KB BRAM)
//
//  USE_CACHE = 0 (basic memories, no caches; useful for debugging the pipeline):
//
//      superscalar_core --IF--> imem_dual (basic instruction memory, 2 read ports)
//                       --MEM-> dmem      (basic data memory)
//
//  Memory map (both configurations): one unified address space.
//      0x0000_0000 ... MEM_WORDS*4-1   code + data + stack   (default 64 KB, address 0x0001_0000 = stack top)
//      The memory repeats above MEM_WORDS*4 (upper address bits are ignored).
//      Reset PC = 0x0000_0000. Program image: one $readmemh file (MEM_FILE, or +PROG=<file>).
//
//  Parameters
//      HAS_M       1 = RV32M multiply/divide unit in pipeline 0
//      DUAL_ISSUE  0 = single-issue mode (reference for the speed-up measurement)
//      USE_BPU     branch prediction (BTB + 2-bit counters) on/off
//      BTB_IDX_W   BTB size = 2^BTB_IDX_W entries
//      USE_CACHE   1 = 8 KB I-cache + 8 KB D-cache + main memory, 0 = basic memories
//      ICACHE_SETS / DCACHE_SETS   sets per cache (128 -> 8 KB with 2 ways x 32-byte blocks)
//      MEM_WORDS   memory size in 32-bit words (power of two)
//      MEM_LAT     main-memory access time in cycles before the first word of a block
//      MEM_FILE    program image for $readmemh
//
//  'mem_flushed' = 1 after the core halted and the D-cache wrote all dirty blocks back
//  (always 1 without caches). The testbench reads main memory after this signal.
// ============================================================================
module soc_top #(
    parameter HAS_M       = 1,
    parameter HOST_LOAD = 0,
    parameter DUAL_ISSUE  = 1,
    parameter RUNTIME_DUAL = 0,
    parameter USE_BPU     = 1,
    parameter BTB_IDX_W   = 4,
    parameter USE_CACHE   = 1,
    parameter ICACHE_SETS = 128,
    parameter DCACHE_SETS = 128,
    parameter MEM_WORDS   = 16384,
    parameter MEM_LAT     = 2,
    parameter MEM_FILE    = "program.hex"
) (
    input wire single_issue,
    input wire host_we,
    input wire host_re,
    output wire [31:0] host_rdata,
    input wire [$clog2(MEM_WORDS)-1:0] host_addr,
    input wire [31:0] host_data,
    input  wire        clk,
    input  wire        rst,
    input  wire        run_en,
    output wire        halted,
    output wire        mem_flushed,
    // debug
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
    output wire        dbg_ret_a,
    output wire        dbg_ret_b,
    // performance counters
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
    output wire [31:0] perf_dcwb
);
    // core <-> instruction side
    wire        imem_req;
    wire [31:0] imem_pc, imem_inst0, imem_inst1;
    wire        imem_ready, imem_v1;
    // core <-> data side
    wire        dmem_re, dmem_we, dmem_commit, dmem_ready;
    wire [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    wire [3:0]  dmem_wstrb;
    // memory-system events
    wire        ev_icmiss, ev_dcmiss, ev_dcwb;

    superscalar_core #(
        .RESET_PC(32'h00000000), .HAS_M(HAS_M), .DUAL_ISSUE(DUAL_ISSUE), .RUNTIME_DUAL(RUNTIME_DUAL), .USE_BPU(USE_BPU), .BTB_IDX_W(BTB_IDX_W)
    ) u_core (
        .single_issue(single_issue),
        .clk(clk), .rst(rst), .run_en(run_en),
        .imem_req(imem_req), .imem_pc(imem_pc), .imem_inst0(imem_inst0), .imem_inst1(imem_inst1),
        .imem_ready(imem_ready), .imem_v1(imem_v1),
        .dmem_re(dmem_re), .dmem_we(dmem_we), .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb),
        .dmem_commit(dmem_commit), .dmem_rdata(dmem_rdata), .dmem_ready(dmem_ready),
        .halted(halted), .dbg_pc(dbg_pc), .dbg_reg_addr(dbg_reg_addr), .dbg_reg_data(dbg_reg_data),
        .dbg_issue_a(dbg_issue_a), .dbg_issue_b(dbg_issue_b), .dbg_stall(dbg_stall), .dbg_redirect(dbg_redirect),
        .dbg_rollback(dbg_rollback),
        .dbg_hold_valid(dbg_hold_valid),
        .dbg_adv(dbg_adv),
        .dbg_id_inst_a(dbg_id_inst_a),
        .dbg_id_inst_b(dbg_id_inst_b),
        .dbg_raw(dbg_raw),
        .dbg_mispred(dbg_mispred),
        .dbg_mem_busy(dbg_mem_busy),
        .dbg_ex_busy(dbg_ex_busy), .dbg_stage(dbg_stage), .dbg_fetch_valid(dbg_fetch_valid),
        .dbg_forward(dbg_forward), .dbg_ex_results(dbg_ex_results),
        .ret_a_valid(dbg_ret_a), .ret_a_pc(), .ret_a_inst(), .ret_a_rd(), .ret_a_data(),
        .ret_b_valid(dbg_ret_b), .ret_b_pc(), .ret_b_inst(), .ret_b_rd(), .ret_b_data(),
        .st_valid(), .st_addr(), .st_data(), .st_funct3(),
        .perf_cycles(perf_cycles), .perf_instret(perf_instret), .perf_dual(perf_dual), .perf_issue(perf_issue),
        .perf_ldstall(perf_ldstall), .perf_bubble(perf_bubble), .perf_exbusy(perf_exbusy), .perf_membusy(perf_membusy),
        .perf_branch(perf_branch), .perf_mispred(perf_mispred),
        .perf_icmiss(perf_icmiss), .perf_dcmiss(perf_dcmiss), .perf_dcwb(perf_dcwb),
        .ev_icmiss(ev_icmiss), .ev_dcmiss(ev_dcmiss), .ev_dcwb(ev_dcwb)
    );

    // ========================================================================
    //  memory system
    // ========================================================================
    generate
        if (USE_CACHE != 0) begin : g_mem
            // ---------------- I-cache <-> arbiter
            wire        ic_req, ic_rvalid, ic_done;
            wire [31:0] ic_addr;
            // ---------------- D-cache <-> arbiter
            wire        dc_req, dc_we, dc_rvalid, dc_done;
            wire [31:0] dc_addr;
            wire [255:0] dc_wline;
            // ---------------- arbiter <-> main memory
            wire        mm_req, mm_we, mm_rvalid, mm_done;
            wire [31:0] mm_addr, mm_rdata;
            wire [255:0] mm_wline;
            wire [2:0]  mm_ridx;

            icache #(.SETS(ICACHE_SETS)) u_icache (
                .clk(clk), .rst(rst),
                .req(imem_req), .pc(imem_pc),
                .inst0(imem_inst0), .inst1(imem_inst1), .hit(imem_ready), .v1(imem_v1),
                .mem_req(ic_req), .mem_addr(ic_addr),
                .mem_rvalid(ic_rvalid), .mem_ridx(mm_ridx), .mem_rdata(mm_rdata), .mem_done(ic_done),
                .ev_miss(ev_icmiss)
            );

            dcache #(.SETS(DCACHE_SETS)) u_dcache (
                .clk(clk), .rst(rst),
                .re(dmem_re), .we(dmem_we), .addr(dmem_addr), .wdata(dmem_wdata), .wstrb(dmem_wstrb),
                .commit(dmem_commit), .rdata(dmem_rdata), .ready(dmem_ready),
                .flush_req(halted), .flush_done(mem_flushed),
                .mem_req(dc_req), .mem_we(dc_we), .mem_addr(dc_addr), .mem_wline(dc_wline),
                .mem_rvalid(dc_rvalid), .mem_ridx(mm_ridx), .mem_rdata(mm_rdata), .mem_done(dc_done),
                .ev_miss(ev_dcmiss), .ev_wb(ev_dcwb)
            );

            mem_arbiter u_arb (
                .clk(clk), .rst(rst),
                .m0_req(dc_req), .m0_we(dc_we), .m0_addr(dc_addr), .m0_wline(dc_wline),
                .m0_rvalid(dc_rvalid), .m0_done(dc_done),
                .m1_req(ic_req), .m1_addr(ic_addr),
                .m1_rvalid(ic_rvalid), .m1_done(ic_done),
                .s_req(mm_req), .s_we(mm_we), .s_addr(mm_addr), .s_wline(mm_wline),
                .s_rvalid(mm_rvalid), .s_done(mm_done)
            );

            assign host_rdata = mm_rdata;
            main_memory #(.HOST_LOAD(HOST_LOAD), .WORDS(MEM_WORDS), .LAT(MEM_LAT), .INIT_FILE(MEM_FILE)) u_mem (
                .clk(clk), .rst(rst),
                .host_we(host_we), .host_re(host_re), .host_addr(host_addr), .host_data(host_data),
                .req(mm_req), .we(mm_we), .addr(mm_addr), .wline(mm_wline),
                .rvalid(mm_rvalid), .ridx(mm_ridx), .rdata(mm_rdata), .done(mm_done)
            );
        end else begin : g_mem
            assign host_rdata = 32'd0;
            imem_dual #(.WORDS(MEM_WORDS), .INIT_FILE(MEM_FILE)) u_imem (
                .pc(imem_pc), .inst0(imem_inst0), .inst1(imem_inst1)
            );
            assign imem_ready = 1'b1;
            assign imem_v1    = 1'b1;

            dmem #(.WORDS(MEM_WORDS), .INIT_FILE(MEM_FILE)) u_mem (
                .clk(clk), .we(dmem_we), .commit(dmem_commit), .wstrb(dmem_wstrb),
                .addr(dmem_addr), .wdata(dmem_wdata), .rdata(dmem_rdata)
            );
            assign dmem_ready  = 1'b1;
            assign mem_flushed = 1'b1;
            assign ev_icmiss   = 1'b0;
            assign ev_dcmiss   = 1'b0;
            assign ev_dcwb     = 1'b0;
        end
    endgenerate
endmodule
