`timescale 1ns/1ps
// ============================================================================
//  mem_arbiter.v  -  shares the one main memory between the D-cache and the I-cache
//
//  * Master 0 = D-cache (priority), master 1 = I-cache.
//    The D-cache gets priority because a D-cache miss freezes the complete pipeline,
//    and its instruction is older than any instruction that is being fetched.
//  * When the memory is free, the arbiter grants one master (registered 'owner') and keeps
//    the grant until the memory gives 'done'. Then it is free again in the next cycle.
//  * The read data (ridx, rdata) goes to both masters; only the owner gets rvalid and done.
// ============================================================================
module mem_arbiter (
    input  wire         clk,
    input  wire         rst,
    // master 0: D-cache (read and write)
    input  wire         m0_req,
    input  wire         m0_we,
    input  wire [31:0]  m0_addr,
    input  wire [255:0] m0_wline,
    output wire         m0_rvalid,
    output wire         m0_done,
    // master 1: I-cache (read only)
    input  wire         m1_req,
    input  wire [31:0]  m1_addr,
    output wire         m1_rvalid,
    output wire         m1_done,
    // slave: main memory
    output wire         s_req,
    output wire         s_we,
    output wire [31:0]  s_addr,
    output wire [255:0] s_wline,
    input  wire         s_rvalid,
    input  wire         s_done
);
    reg busy;       // a transaction is active
    reg owner;      // 0 = D-cache, 1 = I-cache

    always @(posedge clk) begin
        if (rst) begin
            busy  <= 1'b0;
            owner <= 1'b0;
        end else if (!busy) begin
            if (m0_req) begin
                busy  <= 1'b1;
                owner <= 1'b0;
            end else if (m1_req) begin
                busy  <= 1'b1;
                owner <= 1'b1;
            end
        end else if (s_done) begin
            busy <= 1'b0;
        end
    end

    assign s_req   = busy & (owner ? m1_req : m0_req);
    assign s_we    = busy & ~owner & m0_we;
    assign s_addr  = owner ? m1_addr : m0_addr;
    assign s_wline = m0_wline;

    assign m0_rvalid = busy & ~owner & s_rvalid;
    assign m0_done   = busy & ~owner & s_done;
    assign m1_rvalid = busy &  owner & s_rvalid;
    assign m1_done   = busy &  owner & s_done;
endmodule
