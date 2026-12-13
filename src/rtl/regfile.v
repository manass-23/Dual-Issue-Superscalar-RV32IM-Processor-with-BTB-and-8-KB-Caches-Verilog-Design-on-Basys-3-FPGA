`timescale 1ns/1ps
// ============================================================================
//  regfile.v  -  32 x 32-bit integer register file, 4 read ports + 2 write ports
//
//  * read ports  : two per pipeline (rs1/rs2 of the slot-0 and slot-1 instruction)
//  * write ports : one per pipeline (write-back of pipeline 0 and pipeline 1)
//  * x0 is always zero
//  * write-through bypass: a read in the same cycle as a write gives the new value
//  * if both write ports write the same register, pipeline 1 (the younger instruction) wins
//    (the IIU never issues such a pair, this is only a safe default)
//  * debug read port for the FPGA display and the testbench
// ============================================================================
module regfile (
    input  wire        clk,
    input  wire        rst,
    // read ports
    input  wire [4:0]  a_ra1, a_ra2, b_ra1, b_ra2,
    output wire [31:0] a_rd1, a_rd2, b_rd1, b_rd2,
    // write ports
    input  wire        we_a,
    input  wire [4:0]  wa_a,
    input  wire [31:0] wd_a,
    input  wire        we_b,
    input  wire [4:0]  wa_b,
    input  wire [31:0] wd_b,
    // debug
    input  wire [4:0]  dbg_addr,
    output wire [31:0] dbg_data
);
    reg [31:0] regs [0:31];
    integer i;

    initial begin
        for (i = 0; i < 32; i = i + 1) regs[i] = 32'd0;
    end

    always @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < 32; i = i + 1) regs[i] <= 32'd0;
        end else begin
            if (we_a && wa_a != 5'd0) regs[wa_a] <= wd_a;
            if (we_b && wa_b != 5'd0) regs[wa_b] <= wd_b;     // later assignment wins -> pipeline 1 priority
        end
    end

    // read port = x0 ? 0 : (write port B match ? wd_b : (write port A match ? wd_a : array))
    assign a_rd1 = (a_ra1 == 5'd0) ? 32'd0 : (we_b && wa_b == a_ra1) ? wd_b : (we_a && wa_a == a_ra1) ? wd_a : regs[a_ra1];
    assign a_rd2 = (a_ra2 == 5'd0) ? 32'd0 : (we_b && wa_b == a_ra2) ? wd_b : (we_a && wa_a == a_ra2) ? wd_a : regs[a_ra2];
    assign b_rd1 = (b_ra1 == 5'd0) ? 32'd0 : (we_b && wa_b == b_ra1) ? wd_b : (we_a && wa_a == b_ra1) ? wd_a : regs[b_ra1];
    assign b_rd2 = (b_ra2 == 5'd0) ? 32'd0 : (we_b && wa_b == b_ra2) ? wd_b : (we_a && wa_a == b_ra2) ? wd_a : regs[b_ra2];

    assign dbg_data = (dbg_addr == 5'd0) ? 32'd0 : regs[dbg_addr];
endmodule
