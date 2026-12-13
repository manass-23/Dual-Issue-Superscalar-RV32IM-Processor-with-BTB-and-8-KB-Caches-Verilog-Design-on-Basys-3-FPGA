`timescale 1ns/1ps
// ============================================================================
//  dcache.v  -  8 KB, 2-way set-associative data cache (paper section III-B)
//
//  Organisation (default SETS = 128):
//      size        = 2 ways x 128 sets x 8 words x 4 bytes = 8192 bytes
//      block       = 8 words (32 bytes)
//      address     = | tag [31:12] (20 bits) | set index [11:5] (7 bits) | word [4:2] | byte [1:0] |
//      replacement = LRU (one bit per set)
//      write policy: WRITE-BACK + WRITE-ALLOCATE (a dirty bit for each block)
//  The paper does not give the write policy. Write-back keeps the main-memory traffic low.
//  The paper's second (atomic-read) port is not necessary, because the A extension is
//  not implemented. One port serves loads and stores.
//
//  Core side (MEM stage), one access per cycle:
//      re / we / addr / wdata / wstrb come from memory_stage.v
//      hit  : rdata is valid in the same cycle (asynchronous read), ready = 1
//             a store hit writes the bytes on the clock edge when commit = 1
//             (commit = pipeline advance, so a store is written one time only)
//      miss : ready = 0 -> the core freezes (mem_busy). The FSM:
//             S_IDLE -> (victim dirty) S_WB: write the 8 words of the victim to main memory
//                    -> S_FILL: read the 8 words of the new block into the victim way
//                    -> S_IDLE: now the access hits and the core continues
//  Flush: when flush_req = 1 (the SoC drives it when the core halts), the FSM writes every
//  dirty block back to main memory (S_FSCAN / S_FWB) and then sets flush_done = 1.
//  After this, main memory holds the complete final data (testbench dump, debugging).
//
//  Storage: data = 2 ways x 8 word-banks x 4 byte-columns, each SETS x 8 bit with
//  asynchronous read and a byte write enable -> distributed RAM (LUTRAM) on the FPGA.
//  Valid, dirty and LRU bits are flip-flops with reset. The tags are LUTRAM.
// ============================================================================
module dcache #(
    parameter SETS = 128
) (
    input  wire         clk,
    input  wire         rst,
    // core side (MEM stage)
    input  wire         re,
    input  wire         we,
    input  wire [31:0]  addr,
    input  wire [31:0]  wdata,
    input  wire [3:0]   wstrb,
    input  wire         commit,
    output wire [31:0]  rdata,
    output wire         ready,
    // flush (write back all dirty blocks)
    input  wire         flush_req,
    output wire         flush_done,
    // main-memory side
    output wire         mem_req,
    output wire         mem_we,
    output wire [31:0]  mem_addr,
    output wire [255:0] mem_wline,
    input  wire         mem_rvalid,
    input  wire [2:0]   mem_ridx,
    input  wire [31:0]  mem_rdata,
    input  wire         mem_done,
    // statistics
    output wire         ev_miss,
    output wire         ev_wb
);
    localparam IDX_W = $clog2(SETS);
    localparam TAG_W = 32 - 5 - IDX_W;

    localparam S_IDLE  = 3'd0,
               S_WB    = 3'd1,     // write back the dirty victim block
               S_FILL  = 3'd2,     // read the new block
               S_FSCAN = 3'd3,     // flush: look at one block
               S_FWB   = 3'd4,     // flush: write back one dirty block
               S_FDONE = 3'd5;     // flush: finished

    // ---------------------------------------------------------------- address fields
    wire [IDX_W-1:0] set  = addr[IDX_W+4:5];
    wire [TAG_W-1:0] tag  = addr[31:IDX_W+5];
    wire [2:0]       word = addr[4:2];

    // ---------------------------------------------------------------- state
    reg [2:0]        state;
    reg [IDX_W-1:0]  m_set;         // miss: set, new tag and victim way
    reg [TAG_W-1:0]  m_tag;
    reg              m_way;
    reg [IDX_W:0]    fl_idx;        // flush: {way, set}

    reg [SETS-1:0]   valid0, valid1, dirty0, dirty1, lru;

    wire             fl_way = fl_idx[IDX_W];
    wire [IDX_W-1:0] fl_set = fl_idx[IDX_W-1:0];
    wire             flushing = (state == S_FSCAN) | (state == S_FWB);

    // all array reads use rd_set: the request set, the miss set or the flush set
    wire [IDX_W-1:0] rd_set = flushing ? fl_set : (state == S_IDLE) ? set : m_set;

    // ---------------------------------------------------------------- tag arrays (LUTRAM)
    reg [TAG_W-1:0]  tag0 [0:SETS-1];
    reg [TAG_W-1:0]  tag1 [0:SETS-1];
    wire [TAG_W-1:0] rtag0 = tag0[rd_set];
    wire [TAG_W-1:0] rtag1 = tag1[rd_set];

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
            if (m_way) tag1[m_set] <= m_tag;
            else       tag0[m_set] <= m_tag;
        end
    end

    // ---------------------------------------------------------------- lookup
    wire access = re | we;
    wire hit0   = valid0[set] & (rtag0 == tag);
    wire hit1   = valid1[set] & (rtag1 == tag);
    wire hit    = (state == S_IDLE) & (hit0 | hit1);

    assign ready = ~access | hit;

    // ---------------------------------------------------------------- data arrays (LUTRAM)
    // one write port: store hit (S_IDLE) or refill word (S_FILL)
    wire             st_wr   = (state == S_IDLE) & we & hit & commit;
    wire             fill_wr = (state == S_FILL) & mem_rvalid;
    wire             wr_en   = st_wr | fill_wr;
    wire             wr_way  = fill_wr ? m_way     : hit1;
    wire [IDX_W-1:0] wr_set  = fill_wr ? m_set     : set;
    wire [2:0]       wr_word = fill_wr ? mem_ridx  : word;
    wire [3:0]       wr_be   = fill_wr ? 4'b1111   : wstrb;
    wire [31:0]      wr_data = fill_wr ? mem_rdata : wdata;

    wire [255:0] line0, line1;          // the 8-word block of way 0 / way 1 at rd_set

    genvar b, y;
    generate
        for (b = 0; b < 8; b = b + 1) begin : g_bank
            for (y = 0; y < 4; y = y + 1) begin : g_byte
                reg [7:0] m0 [0:SETS-1];
                reg [7:0] m1 [0:SETS-1];
                integer j;
                initial begin
                    for (j = 0; j < SETS; j = j + 1) begin
                        m0[j] = 8'd0;
                        m1[j] = 8'd0;
                    end
                end
                always @(posedge clk) begin
                    if (wr_en && (wr_word == b) && wr_be[y]) begin
                        if (wr_way) m1[wr_set] <= wr_data[8*y +: 8];
                        else        m0[wr_set] <= wr_data[8*y +: 8];
                    end
                end
                assign line0[32*b + 8*y +: 8] = m0[rd_set];
                assign line1[32*b + 8*y +: 8] = m1[rd_set];
            end
        end
    endgenerate

    wire [255:0] hline = hit1 ? line1 : line0;
    assign rdata = hline[32*word +: 32];

    // ---------------------------------------------------------------- victim selection
    wire victim       = ~valid0[set] ? 1'b0 : ~valid1[set] ? 1'b1 : lru[set];
    wire victim_dirty = victim ? (valid1[set] & dirty1[set]) : (valid0[set] & dirty0[set]);
    wire miss         = (state == S_IDLE) & access & ~(hit0 | hit1);

    assign ev_miss = miss;
    assign ev_wb   = miss & victim_dirty;

    // ---------------------------------------------------------------- main-memory interface
    wire wb_way = (state == S_FWB) ? fl_way : m_way;     // which way is written back

    assign mem_req    = (state == S_WB) | (state == S_FILL) | (state == S_FWB);
    assign mem_we     = (state == S_WB) | (state == S_FWB);
    assign mem_wline  = wb_way ? line1 : line0;
    assign mem_addr   = (state == S_FILL) ? {m_tag, m_set, 5'b00000} :
                        {(wb_way ? rtag1 : rtag0), rd_set, 5'b00000};
    assign flush_done = (state == S_FDONE);

    wire fl_dirty = fl_way ? (valid1[fl_set] & dirty1[fl_set]) : (valid0[fl_set] & dirty0[fl_set]);
    wire fl_last  = (fl_idx == {(IDX_W+1){1'b1}});

    // ---------------------------------------------------------------- control FSM
    always @(posedge clk) begin
        if (rst) begin
            state  <= S_IDLE;
            m_set  <= {IDX_W{1'b0}};
            m_tag  <= {TAG_W{1'b0}};
            m_way  <= 1'b0;
            fl_idx <= {(IDX_W+1){1'b0}};
            valid0 <= {SETS{1'b0}};
            valid1 <= {SETS{1'b0}};
            dirty0 <= {SETS{1'b0}};
            dirty1 <= {SETS{1'b0}};
            lru    <= {SETS{1'b0}};
        end else begin
            case (state)
                S_IDLE: begin
                    if (hit) lru[set] <= ~hit1;                  // LRU update on every hit
                    if (st_wr) begin                             // store hit -> block is dirty
                        if (hit1) dirty1[set] <= 1'b1;
                        else      dirty0[set] <= 1'b1;
                    end
                    if (miss) begin
                        m_set <= set;
                        m_tag <= tag;
                        m_way <= victim;
                        if (victim_dirty) begin
                            state <= S_WB;
                        end else begin
                            if (victim) valid1[set] <= 1'b0;
                            else        valid0[set] <= 1'b0;
                            state <= S_FILL;
                        end
                    end else if (flush_req & ~access) begin
                        fl_idx <= {(IDX_W+1){1'b0}};
                        state  <= S_FSCAN;
                    end
                end
                S_WB: begin
                    if (mem_done) begin
                        if (m_way) begin valid1[m_set] <= 1'b0; dirty1[m_set] <= 1'b0; end
                        else       begin valid0[m_set] <= 1'b0; dirty0[m_set] <= 1'b0; end
                        state <= S_FILL;
                    end
                end
                S_FILL: begin
                    if (mem_done) begin
                        if (m_way) begin valid1[m_set] <= 1'b1; dirty1[m_set] <= 1'b0; end
                        else       begin valid0[m_set] <= 1'b1; dirty0[m_set] <= 1'b0; end
                        lru[m_set] <= ~m_way;
                        state      <= S_IDLE;
                    end
                end
                S_FSCAN: begin
                    if (fl_dirty) begin
                        state <= S_FWB;
                    end else if (fl_last) begin
                        state <= S_FDONE;
                    end else begin
                        fl_idx <= fl_idx + 1'b1;
                    end
                end
                S_FWB: begin
                    if (mem_done) begin
                        if (fl_way) dirty1[fl_set] <= 1'b0;
                        else        dirty0[fl_set] <= 1'b0;
                        if (fl_last) begin
                            state <= S_FDONE;
                        end else begin
                            fl_idx <= fl_idx + 1'b1;
                            state  <= S_FSCAN;
                        end
                    end
                end
                default: begin   // S_FDONE: stay here while flush_req = 1
                    if (!flush_req) state <= S_IDLE;
                end
            endcase
        end
    end
endmodule
