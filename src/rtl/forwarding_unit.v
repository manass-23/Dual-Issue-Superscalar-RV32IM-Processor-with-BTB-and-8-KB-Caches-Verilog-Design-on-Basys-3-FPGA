`timescale 1ns/1ps
// ============================================================================
//  forwarding_unit.v  -  operand bypass network for ONE source operand of ONE pipeline
//  (instantiated four times in the EX stage: rs1/rs2 of pipeline 0 and of pipeline 1).
//
//  Priority = youngest producer first (this is the rule given in the paper):
//      EX/MEM pipeline 1  >  EX/MEM pipeline 0  >  MEM/WB pipeline 1  >  MEM/WB pipeline 0
//      >  value read from the register file in the ID stage.
//  Inside one stage pipeline 1 holds the younger instruction, therefore it wins.
//  The *_we inputs already include "valid && writes a register (!= x0)"; for the EX/MEM
//  pipeline-0 port loads are excluded (their data is not ready yet - the load-use stall
//  guarantees that nobody needs it from there).
// ============================================================================
module forwarding_unit (
    input  wire [4:0]  rs,
    input  wire [31:0] rf_val,
    input  wire        xm_b_we, input wire [4:0] xm_b_rd, input wire [31:0] xm_b_val,
    input  wire        xm_a_we, input wire [4:0] xm_a_rd, input wire [31:0] xm_a_val,
    input  wire        wb_b_we, input wire [4:0] wb_b_rd, input wire [31:0] wb_b_val,
    input  wire        wb_a_we, input wire [4:0] wb_a_rd, input wire [31:0] wb_a_val,
    output wire [31:0] val,
    output wire [2:0]  src           // 0 regfile, 1 EX/MEM-B, 2 EX/MEM-A, 3 MEM/WB-B, 4 MEM/WB-A (debug / statistics)
);
    wire nz   = (rs != 5'd0);
    wire m_xb = nz & xm_b_we & (xm_b_rd == rs);
    wire m_xa = nz & xm_a_we & (xm_a_rd == rs);
    wire m_wb = nz & wb_b_we & (wb_b_rd == rs);
    wire m_wa = nz & wb_a_we & (wb_a_rd == rs);

    assign val = m_xb ? xm_b_val :
                 m_xa ? xm_a_val :
                 m_wb ? wb_b_val :
                 m_wa ? wb_a_val : rf_val;

    assign src = m_xb ? 3'd1 : m_xa ? 3'd2 : m_wb ? 3'd3 : m_wa ? 3'd4 : 3'd0;
endmodule
