`timescale 1ns/1ps
// ============================================================================
//  perf_counters.v  -  CPI / IPC measurement hardware
//
//  cycles      : clock cycles from reset release until the core halts
//  instret     : retired (completed) instructions, both pipelines
//  dual        : cycles in which two instructions were issued together
//  issue       : cycles in which at least one instruction was issued
//  ldstall     : load-use stall cycles
//  bubble      : cycles with nothing to issue (front-end empty after a flush / I-cache miss)
//  exbusy      : cycles in which the divider froze the pipeline
//  membusy     : cycles in which a data-memory (D-cache) miss froze the pipeline
//  branches    : branches / jumps resolved in EX
//  mispred     : mispredictions (each one costs 2 cycles)
//  icmiss      : I-cache misses (block refills)
//  dcmiss      : D-cache misses (block refills)
//  dcwb        : D-cache write-backs of dirty blocks (on a miss)
//  CPI = cycles / instret      IPC = instret / cycles
// ============================================================================
module perf_counters (
    input  wire        clk,
    input  wire        rst,
    input  wire        running,       // 1 while the core has not halted
    input  wire        ev_ret_a,
    input  wire        ev_ret_b,
    input  wire        ev_issue_a,
    input  wire        ev_dual,
    input  wire        ev_ldstall,
    input  wire        ev_bubble,
    input  wire        ev_exbusy,
    input  wire        ev_membusy,
    input  wire        ev_branch,
    input  wire        ev_mispred,
    input  wire        ev_icmiss,
    input  wire        ev_dcmiss,
    input  wire        ev_dcwb,
    output reg  [31:0] cnt_cycles,
    output reg  [31:0] cnt_instret,
    output reg  [31:0] cnt_dual,
    output reg  [31:0] cnt_issue,
    output reg  [31:0] cnt_ldstall,
    output reg  [31:0] cnt_bubble,
    output reg  [31:0] cnt_exbusy,
    output reg  [31:0] cnt_membusy,
    output reg  [31:0] cnt_branch,
    output reg  [31:0] cnt_mispred,
    output reg  [31:0] cnt_icmiss,
    output reg  [31:0] cnt_dcmiss,
    output reg  [31:0] cnt_dcwb
);
    always @(posedge clk) begin
        if (rst) begin
            cnt_cycles  <= 32'd0;
            cnt_instret <= 32'd0;
            cnt_dual    <= 32'd0;
            cnt_issue   <= 32'd0;
            cnt_ldstall <= 32'd0;
            cnt_bubble  <= 32'd0;
            cnt_exbusy  <= 32'd0;
            cnt_membusy <= 32'd0;
            cnt_branch  <= 32'd0;
            cnt_mispred <= 32'd0;
            cnt_icmiss  <= 32'd0;
            cnt_dcmiss  <= 32'd0;
            cnt_dcwb    <= 32'd0;
        end else begin
            if (running)    cnt_cycles  <= cnt_cycles  + 32'd1;
            cnt_instret <= cnt_instret + {31'd0, ev_ret_a} + {31'd0, ev_ret_b};
            if (ev_dual)    cnt_dual    <= cnt_dual    + 32'd1;
            if (ev_issue_a) cnt_issue   <= cnt_issue   + 32'd1;
            if (ev_ldstall) cnt_ldstall <= cnt_ldstall + 32'd1;
            if (ev_bubble)  cnt_bubble  <= cnt_bubble  + 32'd1;
            if (ev_exbusy)  cnt_exbusy  <= cnt_exbusy  + 32'd1;
            if (ev_membusy) cnt_membusy <= cnt_membusy + 32'd1;
            if (ev_branch)  cnt_branch  <= cnt_branch  + 32'd1;
            if (ev_mispred) cnt_mispred <= cnt_mispred + 32'd1;
            if (running & ev_icmiss) cnt_icmiss <= cnt_icmiss + 32'd1;
            if (running & ev_dcmiss) cnt_dcmiss <= cnt_dcmiss + 32'd1;
            if (running & ev_dcwb)   cnt_dcwb   <= cnt_dcwb   + 32'd1;
        end
    end
endmodule
