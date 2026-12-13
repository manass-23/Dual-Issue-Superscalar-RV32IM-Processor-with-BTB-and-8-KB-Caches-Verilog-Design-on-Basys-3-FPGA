`timescale 1ns/1ps
// ============================================================================
//  flush_unit.v  -  pipeline flush control
//
//  'redirect' comes from the branch unit in EX (misprediction) or from ECALL/EBREAK.
//  Everything that is younger than the instruction in EX pipeline 0 is wrong-path:
//     * the instruction in EX pipeline 1 (issued together with the branch)  -> clr_exmem_b
//     * the instruction(s) in ID (IF/ID register, hold register, ID/EX being formed)
//     * the instruction(s) being fetched                                    -> PC is redirected
//  The branch itself (pipeline 0) and everything older continue normally.
//  => misprediction penalty = 2 cycles (the two fetch/decode slots behind the branch)
// ============================================================================
module flush_unit (
    input  wire redirect,
    output wire clr_ifid,
    output wire clr_hold,
    output wire clr_idex,
    output wire clr_exmem_b
);
    assign clr_ifid    = redirect;
    assign clr_hold    = redirect;
    assign clr_idex    = redirect;
    assign clr_exmem_b = redirect;
endmodule
