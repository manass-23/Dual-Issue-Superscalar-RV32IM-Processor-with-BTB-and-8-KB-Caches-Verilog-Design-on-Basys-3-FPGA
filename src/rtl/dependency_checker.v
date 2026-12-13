`timescale 1ns/1ps
// ============================================================================
//  dependency_checker.v  -  can the second instruction of the pair go to pipeline 1
//  in the same cycle as the first one?  (paper section II and III-C:
//  "Two instructions are issued to the pipeline, only if the second instruction does not
//   have any dependency on the first instruction.")
//
//  The pair is split when one of these conditions is true:
//    raw      : slot 1 reads the register that slot 0 writes (true dependency)
//    waw      : both write the same register (keeps the write-back order simple)
//    struct   : slot 1 is a store and slot 0 is a load/store (only one data-memory port;
//               paper: "two memory access instructions ... are never issued together")
//    lane     : slot 1 can run only in pipeline 0 (load, branch, jump, MUL/DIV, ECALL ...),
//               or slot 0 is ECALL/EBREAK (it must be alone)
//               (paper: "two branch instructions are never issued together" - this is
//                automatic, because branches can use pipeline 0 only)
// ============================================================================
module dependency_checker (
    input  wire        c0_v,
    input  wire        c1_v,
    // slot 0 (older)
    input  wire        c0_writes_rd,
    input  wire [4:0]  c0_rd,
    input  wire        c0_is_load,
    input  wire        c0_is_store,
    input  wire        c0_is_system,
    // slot 1 (younger)
    input  wire        c1_uses_rs1,
    input  wire        c1_uses_rs2,
    input  wire [4:0]  c1_rs1,
    input  wire [4:0]  c1_rs2,
    input  wire        c1_writes_rd,
    input  wire [4:0]  c1_rd,
    input  wire        c1_is_store,
    input  wire        c1_lane_b_ok,
    output wire        pair_ok,
    output wire        raw,
    output wire        waw,
    output wire        struct_hz,
    output wire        lane_hz
);
    assign raw       = c0_writes_rd & ((c1_uses_rs1 & (c1_rs1 == c0_rd)) | (c1_uses_rs2 & (c1_rs2 == c0_rd)));
    assign waw       = c0_writes_rd & c1_writes_rd & (c0_rd == c1_rd);
    assign struct_hz = c1_is_store & (c0_is_load | c0_is_store);
    assign lane_hz   = ~c1_lane_b_ok | c0_is_system;
    assign pair_ok   = c0_v & c1_v & ~raw & ~waw & ~struct_hz & ~lane_hz;
endmodule
