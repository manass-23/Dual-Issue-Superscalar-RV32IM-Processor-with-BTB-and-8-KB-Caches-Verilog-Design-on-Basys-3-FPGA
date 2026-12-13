`timescale 1ns/1ps
// ============================================================================
//  memory_stage.v  -  MEM stage of the dual-issue core
//
//  Only ONE data-memory access can happen per cycle (the issue logic guarantees that the two
//  pipelines never carry two memory instructions in the same stage):
//      pipeline 0 : loads and stores
//      pipeline 1 : stores only
//  The stage selects the active lane, formats the access (lsu.v), drives the data-memory port
//  and returns the write-back value of pipeline 0 (load data or ALU result).
//  mem_busy = a memory access is in progress but the memory (cache) is not ready -> the core
//  freezes until it is.
// ============================================================================
module memory_stage (
    // EX/MEM pipeline 0
    input  wire        a_valid,
    input  wire        a_is_load,
    input  wire        a_is_store,
    input  wire [2:0]  a_funct3,
    input  wire [31:0] a_result,
    input  wire [31:0] a_store_data,
    // EX/MEM pipeline 1
    input  wire        b_valid,
    input  wire        b_is_store,
    input  wire [2:0]  b_funct3,
    input  wire [31:0] b_result,
    input  wire [31:0] b_store_data,
    // data memory port
    output wire        dmem_re,
    output wire        dmem_we,
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wstrb,
    input  wire [31:0] dmem_rdata,
    input  wire        dmem_ready,
    // results
    output wire [31:0] a_wdata,
    output wire        mem_busy,
    // trace
    output wire        mem_is_store,
    output wire [31:0] mem_addr,
    output wire [31:0] mem_store_data,
    output wire [2:0]  mem_funct3
);
    wire a_memop = a_valid & (a_is_load | a_is_store);
    wire b_memop = b_valid & b_is_store;
    wire sel_b   = b_memop & ~a_memop;
    wire active  = a_memop | b_memop;

    wire m_is_load  = a_memop & a_is_load;
    wire m_is_store = sel_b | (a_memop & a_is_store);

    assign mem_addr       = sel_b ? b_result     : a_result;
    assign mem_store_data = sel_b ? b_store_data : a_store_data;
    assign mem_funct3     = sel_b ? b_funct3     : a_funct3;
    assign mem_is_store   = m_is_store;

    wire [3:0]  strb;
    wire [31:0] load_val;
    lsu u_lsu (
        .addr(mem_addr), .funct3(mem_funct3), .store_data(mem_store_data), .rdata(dmem_rdata),
        .wdata(dmem_wdata), .wstrb(strb), .load_value(load_val)
    );

    assign dmem_re    = m_is_load;
    assign dmem_we    = m_is_store;
    assign dmem_addr  = mem_addr;
    assign dmem_wstrb = m_is_store ? strb : 4'b0000;

    assign a_wdata  = a_is_load ? load_val : a_result;
    assign mem_busy = active & ~dmem_ready;
endmodule
