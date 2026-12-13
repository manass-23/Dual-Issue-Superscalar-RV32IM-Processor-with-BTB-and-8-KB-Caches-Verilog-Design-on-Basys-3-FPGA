`timescale 1ns/1ps
// ============================================================================
//  icache.v  -  8 KB, 2-way set-associative instruction cache with TWO read ports
//               (paper section III-A and Fig. 2)
//
//  Organisation (default SETS = 128):
//      size        = 2 ways x 128 sets x 8 words x 4 bytes = 8192 bytes
//      block       = 8 words (32 bytes)
//      address     = | tag [31:12] (20 bits) | set index [11:5] (7 bits) | word [4:2] | byte [1:0] |
//      replacement = LRU (one bit per set; with 2 ways LRU is exact)
//
//  Read (combinational, one cycle, the IF stage uses it directly):
//      1. both ways of the set are read; tag compare -> hit0 / hit1
//      2. the block (8 words) of the hit way is selected
//      3. two 8:1 multiplexers select the two instructions (paper Fig. 2):
//            instruction 1 = word[PC[4:2]]
//            instruction 2 = word[PC[4:2] + 1], or "00...00" when PC is the last word of the block
//         v1 = 0 in the second case: the IF stage then uses only one instruction (next PC = PC+4).
//
//  Miss: the cache reads the 8-word block from main memory (through mem_arbiter.v) and writes
//  it into the victim way (an invalid way first, else the LRU way). The victim way is made
//  invalid at the start of the refill, so a partly written block can never give a hit.
//  The refill always finishes, also if the PC changes (branch recovery) during the refill.
//
//  Storage: the data array is 2 ways x 8 banks (one bank per word of the block), each bank
//  SETS x 32 bit with asynchronous read -> distributed RAM (LUTRAM) on the FPGA.
//  Valid and LRU bits are flip-flops with reset. The tags are LUTRAM.
//  Self-modifying code is not supported (FENCE.I is a NOP).
// ============================================================================
module icache #(
    parameter SETS = 128
) (
    input  wire        clk,
    input  wire        rst,
    // core side (IF stage)
    input  wire        req,         // the core wants the instruction pair at 'pc'
    input  wire [31:0] pc,
    output wire [31:0] inst0,
    output wire [31:0] inst1,
    output wire        hit,         // instruction 1 is valid
    output wire        v1,          // instruction 2 is valid
    // main-memory side (block refill)
    output wire        mem_req,
    output wire [31:0] mem_addr,
    input  wire        mem_rvalid,
    input  wire [2:0]  mem_ridx,
    input  wire [31:0] mem_rdata,
    input  wire        mem_done,
    // statistics
    output wire        ev_miss
);
    localparam IDX_W = $clog2(SETS);
    localparam TAG_W = 32 - 5 - IDX_W;

    // ---------------------------------------------------------------- address fields
    wire [IDX_W-1:0] set  = pc[IDX_W+4:5];
    wire [TAG_W-1:0] tag  = pc[31:IDX_W+5];
    wire [2:0]       word = pc[4:2];

    // ---------------------------------------------------------------- state
    localparam S_IDLE = 1'b0, S_FILL = 1'b1;
    reg              state;
    reg [IDX_W-1:0]  f_set;         // refill: set, tag and way that are written
    reg [TAG_W-1:0]  f_tag;
    reg              f_way;

    reg [SETS-1:0]   valid0, valid1;
    reg [SETS-1:0]   lru;           // lru[s] = the way to replace next in set s

    // ---------------------------------------------------------------- tag arrays (LUTRAM)
    reg [TAG_W-1:0]  tag0 [0:SETS-1];
    reg [TAG_W-1:0]  tag1 [0:SETS-1];

    wire fill_end = (state == S_FILL) & mem_done;

    integer i;
    initial begin
        for (i = 0; i < SETS; i = i + 1) begin
            tag0[i] = {TAG_W{1'b0}};
            tag1[i] = {TAG_W{1'b0}};
        end
    end

    always @(posedge clk) begin
        if (fill_end) begin
            if (f_way) tag1[f_set] <= f_tag;
            else       tag0[f_set] <= f_tag;
        end
    end

    // ---------------------------------------------------------------- data arrays (LUTRAM)
    wire [255:0] line0, line1;          // the 8-word block of way 0 / way 1 at 'set'
    wire         fill_wr = (state == S_FILL) & mem_rvalid;

    genvar b;
    generate
        for (b = 0; b < 8; b = b + 1) begin : g_bank
            reg [31:0] w0 [0:SETS-1];
            reg [31:0] w1 [0:SETS-1];
            integer j;
            initial begin
                for (j = 0; j < SETS; j = j + 1) begin
                    w0[j] = 32'd0;
                    w1[j] = 32'd0;
                end
            end
            always @(posedge clk) begin
                if (fill_wr && (mem_ridx == b)) begin
                    if (f_way) w1[f_set] <= mem_rdata;
                    else       w0[f_set] <= mem_rdata;
                end
            end
            assign line0[32*b +: 32] = w0[set];
            assign line1[32*b +: 32] = w1[set];
        end
    endgenerate

    // ---------------------------------------------------------------- lookup (paper Fig. 2)
    wire hit0 = valid0[set] & (tag0[set] == tag);
    wire hit1 = valid1[set] & (tag1[set] == tag);
    assign hit = hit0 | hit1;

    wire [255:0] line  = hit1 ? line1 : line0;
    wire [2:0]   word1 = word + 3'd1;

    assign inst0 = line[32*word  +: 32];                                 // 8:1 multiplexer 1
    assign inst1 = (word == 3'd7) ? 32'h00000000 : line[32*word1 +: 32]; // 8:1 multiplexer 2
    assign v1    = hit & (word != 3'd7);

    // ---------------------------------------------------------------- miss handling
    wire miss   = req & ~hit & (state == S_IDLE);
    wire victim = ~valid0[set] ? 1'b0 : ~valid1[set] ? 1'b1 : lru[set];

    assign ev_miss  = miss;
    assign mem_req  = (state == S_FILL);
    assign mem_addr = {f_tag, f_set, 5'b00000};

    always @(posedge clk) begin
        if (rst) begin
            state  <= S_IDLE;
            f_set  <= {IDX_W{1'b0}};
            f_tag  <= {TAG_W{1'b0}};
            f_way  <= 1'b0;
            valid0 <= {SETS{1'b0}};
            valid1 <= {SETS{1'b0}};
            lru    <= {SETS{1'b0}};
        end else begin
            // LRU: the way that was not used is the next victim
            if (req & hit) lru[set] <= ~hit1;

            case (state)
                S_IDLE: begin
                    if (miss) begin
                        f_set <= set;
                        f_tag <= tag;
                        f_way <= victim;
                        if (victim) valid1[set] <= 1'b0;     // the old block is lost now
                        else        valid0[set] <= 1'b0;
                        state <= S_FILL;
                    end
                end
                default: begin   // S_FILL
                    if (mem_done) begin
                        if (f_way) valid1[f_set] <= 1'b1;
                        else       valid0[f_set] <= 1'b1;
                        lru[f_set] <= ~f_way;
                        state      <= S_IDLE;
                    end
                end
            endcase
        end
    end
endmodule
