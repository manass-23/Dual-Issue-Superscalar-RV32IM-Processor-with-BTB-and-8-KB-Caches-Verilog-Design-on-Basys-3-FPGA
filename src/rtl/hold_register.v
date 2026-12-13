`timescale 1ns/1ps
// ============================================================================
//  hold_register.v  -  the "hold register" of the Instruction Issuing Unit (paper Fig. 3)
//
//  When the second instruction of a pair cannot be issued with the first one (dependency,
//  structural conflict, pipeline-0-only instruction, load-use hazard), it is stored here.
//  In the next cycle it becomes the FIRST instruction of the new pair. The instruction after
//  it comes from slot 0 of the IF/ID register (see decode_stage.v).
//  The branch prediction of the instruction (pt, ptgt) is stored with it.
// ============================================================================
module hold_register (
    input  wire        clk,
    input  wire        rst,
    input  wire        adv,        // pipeline advance
    input  wire        stall,      // ID stage stalled (load-use): keep the content
    input  wire        flush,      // branch recovery: clear
    input  wire        load,       // capture the d_* inputs (same cycle as "rollback")
    input  wire [31:0] d_inst,
    input  wire [31:0] d_pc,
    input  wire        d_pt,       // predicted-taken flag of the instruction
    input  wire [31:0] d_ptgt,     // predicted target
    output reg         q_valid,
    output reg  [31:0] q_inst,
    output reg  [31:0] q_pc,
    output reg         q_pt,
    output reg  [31:0] q_ptgt
);
    always @(posedge clk) begin
        if (rst) begin
            q_valid <= 1'b0;
            q_inst  <= 32'd0;
            q_pc    <= 32'd0;
            q_pt    <= 1'b0;
            q_ptgt  <= 32'd0;
        end else if (adv) begin
            if (flush) begin
                q_valid <= 1'b0;
            end else if (!stall) begin
                q_valid <= load;
                if (load) begin
                    q_inst <= d_inst;
                    q_pc   <= d_pc;
                    q_pt   <= d_pt;
                    q_ptgt <= d_ptgt;
                end
            end
        end
    end
endmodule
