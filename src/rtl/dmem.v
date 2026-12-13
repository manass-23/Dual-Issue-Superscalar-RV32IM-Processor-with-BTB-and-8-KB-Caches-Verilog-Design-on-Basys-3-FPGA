`timescale 1ns/1ps
// ============================================================================
//  dmem.v  -  BASIC data memory: word array, byte write strobes, asynchronous read
//             Used when the caches are OFF (soc_top parameter USE_CACHE = 0).
//
//  * The write occurs on the clock edge only when  we && commit.
//    ('commit' = pipeline advance. A store is written one time only, also when the
//     pipeline is frozen for some cycles.)
//  * The word address is addr[AW+1:2]; higher address bits are ignored (memory repeats).
//  * Initial contents: zero, then $readmemh(INIT_FILE) (the same program image as the
//    instruction memory). In simulation, +PROG=<file> replaces INIT_FILE.
// ============================================================================
module dmem #(
    parameter WORDS     = 16384,
    parameter INIT_FILE = "program.hex"
) (
    input  wire        clk,
    input  wire        we,
    input  wire        commit,
    input  wire [3:0]  wstrb,
    input  wire [31:0] addr,
    input  wire [31:0] wdata,
    output wire [31:0] rdata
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

    wire [AW-1:0] idx = addr[AW+1:2];

    assign rdata = mem[idx];

    always @(posedge clk) begin
        if (we && commit) begin
            if (wstrb[0]) mem[idx][7:0]   <= wdata[7:0];
            if (wstrb[1]) mem[idx][15:8]  <= wdata[15:8];
            if (wstrb[2]) mem[idx][23:16] <= wdata[23:16];
            if (wstrb[3]) mem[idx][31:24] <= wdata[31:24];
        end
    end
endmodule
