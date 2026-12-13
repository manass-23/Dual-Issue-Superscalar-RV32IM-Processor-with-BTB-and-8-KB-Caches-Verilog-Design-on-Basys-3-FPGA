`timescale 1ns/1ps
// ============================================================================
//  imem_dual.v  -  BASIC instruction memory with TWO read ports (dual instruction fetch)
//                  Used when the caches are OFF (soc_top parameter USE_CACHE = 0).
//
//  inst0 = word at PC, inst1 = word at PC+4. Asynchronous (combinational) read.
//  Memory map: one unified address space from address 0. This memory gets the same program
//  image as the basic data memory (dmem.v), so the software view is the same as with the
//  caches. The word address is addr[AW+1:2]; higher address bits are ignored (the memory
//  repeats every WORDS*4 bytes, the same as main_memory.v).
//  Initial contents: zero, then $readmemh(INIT_FILE).
//  In simulation, +PROG=<file> on the command line replaces INIT_FILE.
//  Note: a zero word decodes as an illegal instruction, which the core executes as a NOP.
// ============================================================================
module imem_dual #(
    parameter WORDS     = 16384,
    parameter INIT_FILE = "program.hex"
) (
    input  wire [31:0] pc,
    output wire [31:0] inst0,
    output wire [31:0] inst1
);
    localparam AW = $clog2(WORDS);

    reg [31:0] mem [0:WORDS-1];
    integer i;

    // synthesis translate_off
    reg [8*256-1:0] plus_file;
    // synthesis translate_on

    initial begin
        // synthesis translate_off
        for (i = 0; i < WORDS; i = i + 1) mem[i] = 32'd0;
        if ($value$plusargs("PROG=%s", plus_file))
            $readmemh(plus_file, mem);
        else
        // synthesis translate_on
            $readmemh(INIT_FILE, mem);
    end

    wire [31:0]   pc1 = pc + 32'd4;
    assign inst0 = mem[pc[AW+1:2]];
    assign inst1 = mem[pc1[AW+1:2]];
endmodule
