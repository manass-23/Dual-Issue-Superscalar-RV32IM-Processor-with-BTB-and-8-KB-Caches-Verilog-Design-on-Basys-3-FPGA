`timescale 1ns/1ps
// ============================================================================
//  pipe_reg.v  -  generic pipeline register (IF/ID, ID/EX, EX/MEM, MEM/WB)
//
//    rst : synchronous reset. It clears the register (all zero = bubble, valid bit = 0).
//    en  : load enable. The core drives it with 'adv' (pipeline advance).
//    clr : synchronous clear (squash). It has an effect only together with 'en'.
//          The core uses it for pipeline flush and bubble insertion.
// ============================================================================
module pipe_reg #(
    parameter W = 8
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         en,
    input  wire         clr,
    input  wire [W-1:0] d,
    output reg  [W-1:0] q
);
    always @(posedge clk) begin
        if (rst)
            q <= {W{1'b0}};
        else if (en)
            q <= clr ? {W{1'b0}} : d;
    end
endmodule
