`timescale 1ns/1ps
// ============================================================================
//  iiu.v  -  Instruction Issuing Unit, issue decision (paper section III-C, Fig. 3)
//
//  Inputs : the two candidate instructions of this cycle (already decoded)
//           c0 = oldest instruction that is not issued yet
//                (hold register if it is valid, else slot 0 of IF/ID)
//           c1 = the instruction after c0
//  Outputs: issue_a   c0 goes to pipeline 0 this cycle
//           issue_b   c1 goes to pipeline 1 this cycle (dual issue)
//           stall     c0 must wait (load-use) -> IF/ID, PC and hold register freeze
//           hold_load c1 is valid but it is not issued -> put it in the hold register and
//                     tell the fetch unit to "roll back" (next fetch = PC+4, not PC+8)
//  DUAL_ISSUE = 0 makes the core a single-issue pipeline (reference for the speed-up).
// ============================================================================
module iiu #(
    parameter DUAL_ISSUE = 1,
    parameter RUNTIME_DUAL = 0
) (
    input wire single_issue,
    input  wire        c0_v,
    input  wire        c1_v,
    // slot 0
    input  wire        c0_uses_rs1,
    input  wire        c0_uses_rs2,
    input  wire [4:0]  c0_rs1,
    input  wire [4:0]  c0_rs2,
    input  wire        c0_writes_rd,
    input  wire [4:0]  c0_rd,
    input  wire        c0_is_load,
    input  wire        c0_is_store,
    input  wire        c0_is_system,
    // slot 1
    input  wire        c1_uses_rs1,
    input  wire        c1_uses_rs2,
    input  wire [4:0]  c1_rs1,
    input  wire [4:0]  c1_rs2,
    input  wire        c1_writes_rd,
    input  wire [4:0]  c1_rd,
    input  wire        c1_is_store,
    input  wire        c1_lane_b_ok,
    // load in EX (pipeline 0)
    input  wire        ex_ld_valid,
    input  wire [4:0]  ex_ld_rd,
    // decisions
    output wire        issue_a,
    output wire        issue_b,
    output wire        stall,
    output wire        hold_load,
    // statistics (why the pair was split)
    output wire        ev_raw,
    output wire        ev_waw,
    output wire        ev_struct,
    output wire        ev_lane
);
    wire haz0, haz1;
    wire pair_ok, raw, waw, struct_hz, lane_hz;

    hazard_unit u_haz (
        .ex_ld_valid(ex_ld_valid), .ex_ld_rd(ex_ld_rd),
        .c0_uses_rs1(c0_uses_rs1), .c0_uses_rs2(c0_uses_rs2), .c0_rs1(c0_rs1), .c0_rs2(c0_rs2),
        .c1_uses_rs1(c1_uses_rs1), .c1_uses_rs2(c1_uses_rs2), .c1_rs1(c1_rs1), .c1_rs2(c1_rs2),
        .haz0(haz0), .haz1(haz1)
    );

    dependency_checker u_dep (
        .c0_v(c0_v), .c1_v(c1_v),
        .c0_writes_rd(c0_writes_rd), .c0_rd(c0_rd), .c0_is_load(c0_is_load),
        .c0_is_store(c0_is_store), .c0_is_system(c0_is_system),
        .c1_uses_rs1(c1_uses_rs1), .c1_uses_rs2(c1_uses_rs2), .c1_rs1(c1_rs1), .c1_rs2(c1_rs2),
        .c1_writes_rd(c1_writes_rd), .c1_rd(c1_rd), .c1_is_store(c1_is_store), .c1_lane_b_ok(c1_lane_b_ok),
        .pair_ok(pair_ok), .raw(raw), .waw(waw), .struct_hz(struct_hz), .lane_hz(lane_hz)
    );

    assign stall     = c0_v & haz0;
    assign issue_a   = c0_v & ~haz0;
    assign issue_b   = (DUAL_ISSUE != 0) & ~(RUNTIME_DUAL ? single_issue : 1'b0) & issue_a & pair_ok & ~haz1;
    assign hold_load = issue_a & c1_v & ~issue_b;

    assign ev_raw    = issue_a & c1_v & raw;
    assign ev_waw    = issue_a & c1_v & waw & ~raw;
    assign ev_struct = issue_a & c1_v & struct_hz & ~raw & ~waw;
    assign ev_lane   = issue_a & c1_v & lane_hz & ~raw & ~waw & ~struct_hz;
endmodule
