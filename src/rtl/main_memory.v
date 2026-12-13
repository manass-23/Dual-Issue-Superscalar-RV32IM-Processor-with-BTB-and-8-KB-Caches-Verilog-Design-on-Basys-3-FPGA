`timescale 1ns/1ps
// ============================================================================
//  main_memory.v  -  BASIC main memory behind the caches (unified code + data)
//
//  * WORDS x 32 bit, synchronous single-port RAM -> block RAM (BRAM) on the FPGA
//    (default 16384 words = 64 KB = 16 x RAMB36 on the Artix-7).
//  * Block interface: one transaction moves one 8-word cache block.
//      req   : the master (through mem_arbiter.v) holds it at 1 until 'done'
//      we    : 0 = block read (cache refill), 1 = block write (dirty write-back)
//      addr  : byte address of the block (bits [4:0] are ignored)
//      wline : the 8 words to write (word k = wline[32k+31:32k]); the master holds it stable
//      rvalid/ridx/rdata : one read word per cycle, ridx = word number 0..7
//      done  : one-cycle pulse at the end (same cycle as the last rvalid of a read)
//  * Timing of one transaction:
//      S_IDLE -> S_WAIT (LAT cycles: models the access time of a slow main memory)
//             -> S_XFER (8 cycles, one word per cycle) -> S_DONE (1 cycle) -> S_IDLE
//  * The word address is addr[AW+1:2]; higher address bits are ignored (memory repeats).
//  * Initial contents: zero, then $readmemh(INIT_FILE). In simulation +PROG=<file> replaces it.
//  The paper uses Wishbone B.3 between the caches and main memory. Wishbone is not in the
//  scope of this project, so this simple block interface replaces it.
// ============================================================================
module main_memory #(
    parameter WORDS     = 16384,
    parameter HOST_LOAD = 0,
    parameter LAT       = 2,
    parameter INIT_FILE = "program.hex"
) (
    input wire host_we,
    input wire host_re,
    input wire [$clog2(WORDS)-1:0] host_addr,
    input wire [31:0] host_data,
    input  wire         clk,
    input  wire         rst,
    input  wire         req,
    input  wire         we,
    input  wire [31:0]  addr,
    input  wire [255:0] wline,
    output reg          rvalid,
    output reg  [2:0]   ridx,
    output reg  [31:0]  rdata,
    output wire         done
);
    localparam AW = $clog2(WORDS);

    // ---------------------------------------------------------------- storage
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

    // ---------------------------------------------------------------- control
    localparam S_IDLE = 2'd0, S_WAIT = 2'd1, S_XFER = 2'd2, S_DONE = 2'd3;
    reg [1:0]     state;
    reg [7:0]     cnt;
    reg [2:0]     beat;
    reg [AW-4:0]  blk;          // block number (word address / 8)
    reg           wr;

    wire [AW-1:0] a   = {blk, beat};               // word address of the current beat
    wire          xfer = (state == S_XFER);

    // RAM port: host writes only during reset, otherwise normal cache block transfer.
    // Standard single-port BRAM template with a registered read output.
    wire host_access = HOST_LOAD ? (rst & (host_we | host_re)) : 1'b0;
    wire [AW-1:0] ram_addr = host_access ? host_addr : a;
    wire ram_we = (host_access & host_we) | (xfer & wr & ~rst);
    wire [31:0] ram_wdata = host_access ? host_data : wline[32*beat +: 32];
    always @(posedge clk) begin
        if (ram_we) mem[ram_addr] <= ram_wdata;
        rdata <= mem[ram_addr];
    end

    always @(posedge clk) begin
        if (rst) begin
            state  <= S_IDLE;
            cnt    <= 8'd0;
            beat   <= 3'd0;
            blk    <= {(AW-3){1'b0}};
            wr     <= 1'b0;
            rvalid <= 1'b0;
            ridx   <= 3'd0;
        end else begin
            rvalid <= xfer & ~wr;      // the read data of beat k appears one cycle later
            ridx   <= beat;
            case (state)
                S_IDLE: begin
                    if (req) begin
                        blk   <= addr[AW+1:5];
                        wr    <= we;
                        beat  <= 3'd0;
                        cnt   <= LAT;
                        state <= (LAT == 0) ? S_XFER : S_WAIT;
                    end
                end
                S_WAIT: begin
                    cnt <= cnt - 8'd1;
                    if (cnt <= 8'd1) state <= S_XFER;
                end
                S_XFER: begin
                    beat <= beat + 3'd1;
                    if (beat == 3'd7) state <= S_DONE;
                end
                default: begin   // S_DONE
                    state <= S_IDLE;
                end
            endcase
        end
    end

    assign done = (state == S_DONE);
endmodule
