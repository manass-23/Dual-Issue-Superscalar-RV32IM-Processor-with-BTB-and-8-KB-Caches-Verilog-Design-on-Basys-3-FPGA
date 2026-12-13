// ============================================================================
//  tb_cache_system.v  -  self-checking unit test of the memory system
//                        icache + dcache + mem_arbiter + main_memory
//
//  * I side: random fetch addresses in the code region (sequential runs + random jumps; the
//    address can change at any time, also during a refill). Every hit is checked:
//    inst0 = mem[pc], inst1 = mem[pc+4] (when v1), v1 = (pc is not the last word of a block).
//  * D side: random loads / stores (byte, half, word strobes) in the data region. The address
//    set is small, so many blocks map to the same sets -> many evictions and dirty write-backs.
//    The request stays stable until ready & commit; commit is random (models pipeline stalls).
//    Every load is checked against a reference memory.
//  * Both sides run at the same time -> the arbiter is tested.
//  * End: flush, then the complete main memory is compared with the reference.
//
//  Run:  iverilog -g2005 -I rtl -DLAT=2 -o sim/tb_cache.vvp tb/tb_cache_system.v rtl/icache.v \
//               rtl/dcache.v rtl/mem_arbiter.v rtl/main_memory.v
//        vvp sim/tb_cache.vvp +SEED=1 +N=20000
// ============================================================================
`timescale 1ns/1ps
`ifndef LAT
 `define LAT 2
`endif

module tb_cache_system;
    localparam WORDS  = 16384;           // 64 KB main memory
    localparam CODE_W = 8192;            // words 0..8191      : code region (32 KB, read only)
    localparam DATA_B = 32'h0000_8000;   // byte 0x8000..0xFFFF: data region

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    // ---------------- I side
    reg         i_req;
    reg  [31:0] i_pc;
    wire [31:0] i_inst0, i_inst1;
    wire        i_hit, i_v1;
    // ---------------- D side
    reg         d_re, d_we, d_commit, d_flush;
    reg  [31:0] d_addr, d_wdata;
    reg  [3:0]  d_wstrb;
    wire [31:0] d_rdata;
    wire        d_ready, d_flushed;
    // ---------------- memory buses
    wire        ic_req, ic_rvalid, ic_done, dc_req, dc_we, dc_rvalid, dc_done;
    wire [31:0] ic_addr, dc_addr, mm_addr, mm_rdata;
    wire [255:0] dc_wline, mm_wline;
    wire        mm_req, mm_we, mm_rvalid, mm_done;
    wire [2:0]  mm_ridx;
    wire        ev_icmiss, ev_dcmiss, ev_dcwb;

    icache u_ic (.clk(clk), .rst(rst), .req(i_req), .pc(i_pc), .inst0(i_inst0), .inst1(i_inst1),
                 .hit(i_hit), .v1(i_v1), .mem_req(ic_req), .mem_addr(ic_addr), .mem_rvalid(ic_rvalid),
                 .mem_ridx(mm_ridx), .mem_rdata(mm_rdata), .mem_done(ic_done), .ev_miss(ev_icmiss));
    dcache u_dc (.clk(clk), .rst(rst), .re(d_re), .we(d_we), .addr(d_addr), .wdata(d_wdata), .wstrb(d_wstrb),
                 .commit(d_commit), .rdata(d_rdata), .ready(d_ready), .flush_req(d_flush), .flush_done(d_flushed),
                 .mem_req(dc_req), .mem_we(dc_we), .mem_addr(dc_addr), .mem_wline(dc_wline),
                 .mem_rvalid(dc_rvalid), .mem_ridx(mm_ridx), .mem_rdata(mm_rdata), .mem_done(dc_done),
                 .ev_miss(ev_dcmiss), .ev_wb(ev_dcwb));
    mem_arbiter u_arb (.clk(clk), .rst(rst),
                 .m0_req(dc_req), .m0_we(dc_we), .m0_addr(dc_addr), .m0_wline(dc_wline), .m0_rvalid(dc_rvalid), .m0_done(dc_done),
                 .m1_req(ic_req), .m1_addr(ic_addr), .m1_rvalid(ic_rvalid), .m1_done(ic_done),
                 .s_req(mm_req), .s_we(mm_we), .s_addr(mm_addr), .s_wline(mm_wline), .s_rvalid(mm_rvalid), .s_done(mm_done));
    main_memory #(.WORDS(WORDS), .LAT(`LAT), .INIT_FILE("zero.mem")) u_mem (.clk(clk), .rst(rst),
                 .req(mm_req), .we(mm_we), .addr(mm_addr), .wline(mm_wline),
                 .rvalid(mm_rvalid), .ridx(mm_ridx), .rdata(mm_rdata), .done(mm_done));

    // ---------------- reference memory
    reg [31:0] ref_mem [0:WORDS-1];
    integer seed, seed0, n_ops, k, errors;
    integer n_ld, n_st, n_fetch, n_icm, n_dcm, n_wb;

    function [31:0] pattern;
        input integer idx;
        begin
            pattern = (idx * 32'h9E3779B1) ^ 32'hA5A50000 ^ idx;
        end
    endfunction

    // D address: small pool of conflicting blocks + some fully random addresses
    function [31:0] rand_daddr;
        input integer r1, r2, r3;
        reg [31:0] a;
        begin
            if ((r1 & 7) != 0) begin
                // 8 tags x 4 sets -> 32 blocks compete for 4 sets x 2 ways (4 KB tag step = 8 KB / 2 ways)
                a = DATA_B + ((r2 % 8) << 12) + (((r3 >> 4) & 3) << 5) + ((r3 & 7) << 2);
            end else begin
                a = DATA_B + (r2 & 32'h7FFC);
            end
            rand_daddr = a & 32'h0000_FFFC;
        end
    endfunction

    // ---------------- D-side checker: compare a load result
    task check_load;
        input [31:0] a;
        input [31:0] got;
        begin
            if (got !== ref_mem[a[15:2]]) begin
                errors = errors + 1;
                if (errors < 10) $display("ERROR load  @%0t addr=%08h got=%08h exp=%08h", $time, a, got, ref_mem[a[15:2]]);
            end
        end
    endtask

    // ---------------- I-side checker (every cycle with a hit)
    always @(negedge clk) begin
        if (!rst && i_req && i_hit) begin
            n_fetch = n_fetch + 1;
            if (i_inst0 !== ref_mem[i_pc[15:2]]) begin
                errors = errors + 1;
                if (errors < 10) $display("ERROR fetch @%0t pc=%08h inst0=%08h exp=%08h", $time, i_pc, i_inst0, ref_mem[i_pc[15:2]]);
            end
            if (i_v1 !== (i_pc[4:2] != 3'd7)) begin
                errors = errors + 1;
                if (errors < 10) $display("ERROR v1    @%0t pc=%08h v1=%b", $time, i_pc, i_v1);
            end
            if (i_v1 && (i_inst1 !== ref_mem[i_pc[15:2] + 1])) begin
                errors = errors + 1;
                if (errors < 10) $display("ERROR fetch @%0t pc=%08h inst1=%08h exp=%08h", $time, i_pc, i_inst1, ref_mem[i_pc[15:2] + 1]);
            end
        end
        if (!rst) begin
            if (ev_icmiss) n_icm = n_icm + 1;
            if (ev_dcmiss) n_dcm = n_dcm + 1;
            if (ev_dcwb)   n_wb  = n_wb + 1;
        end
    end

    // ---------------- I-side stimulus: the PC changes randomly, also during refills
    reg run_i;
    always @(posedge clk) begin
        if (rst || !run_i) begin
            i_req <= 1'b0;
            i_pc  <= 32'd0;
        end else begin
            i_req <= ($random(seed) & 15) != 0;
            if (i_hit && (($random(seed) & 3) != 0))
                i_pc <= (i_pc + (i_v1 ? 32'd8 : 32'd4)) & ((CODE_W * 4) - 1);   // sequential
            else if ((($random(seed) & 31) == 0) || (!i_hit && (($random(seed) & 3) == 0))) begin
                // jump: any time, also during a refill (more often while a miss is open)
                if ($random(seed) & 1)
                    i_pc <= ($random(seed) & ((CODE_W * 4) - 4));               // anywhere in the code region
                else                                                            // "hot" pool: 6 tags x 2 sets
                    i_pc <= ((($random(seed) & 32'h7fffffff) % 6) << 12) | (($random(seed) & 1) << 5) | ($random(seed) & 32'h1c);
            end
        end
    end

    // ---------------- D-side stimulus (one request at a time)
    integer r1, r2, r3, op, done_one;
    reg [31:0] a, wd, merged;
    reg [3:0]  st;
    initial begin
        if (!$value$plusargs("SEED=%d", seed)) seed = 1;
        seed0 = seed;
        if (!$value$plusargs("N=%d", n_ops))  n_ops = 20000;
        errors = 0; n_ld = 0; n_st = 0; n_fetch = 0; n_icm = 0; n_dcm = 0; n_wb = 0;
        run_i = 1'b0;
        d_re = 0; d_we = 0; d_commit = 0; d_flush = 0; d_addr = 0; d_wdata = 0; d_wstrb = 0;
        #1;
        for (k = 0; k < WORDS; k = k + 1) begin
            ref_mem[k]   = pattern(k);
            u_mem.mem[k] = pattern(k);
        end
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        run_i <= 1'b1;
        for (k = 0; k < n_ops; k = k + 1) begin
            // idle cycles between accesses
            @(posedge clk);
            #1;
            while (($random(seed) & 3) == 0) begin
                d_re = 0; d_we = 0; d_commit = ($random(seed) & 1);
                @(posedge clk); #1;
            end
            r1 = $random(seed); r2 = $random(seed) & 32'h7fffffff; r3 = $random(seed) & 32'h7fffffff;
            a  = rand_daddr(r1, r2, r3);
            op = $random(seed) & 3;
            if (op < 2) begin                           // load
                d_re = 1; d_we = 0; d_addr = a; d_wstrb = 4'b0000;
            end else begin                              // store with random strobes
                wd = $random(seed);
                case ($random(seed) & 3)
                    0: st = 4'b0001 << ($random(seed) & 3);
                    1: st = ($random(seed) & 1) ? 4'b1100 : 4'b0011;
                    default: st = 4'b1111;
                endcase
                d_re = 0; d_we = 1; d_addr = a; d_wdata = wd; d_wstrb = st;
            end
            // hold the request until ready & commit (commit is random = pipeline stalls)
            done_one = 0;
            while (!done_one) begin
                d_commit = (($random(seed) & 7) != 0);
                #3;                                     // let the combinational outputs settle
                if (d_ready && d_commit) begin
                    done_one = 1;
                    if (d_re) begin
                        check_load(a, d_rdata);
                        n_ld = n_ld + 1;
                    end else begin
                        merged = ref_mem[a[15:2]];
                        if (st[0]) merged[7:0]   = wd[7:0];
                        if (st[1]) merged[15:8]  = wd[15:8];
                        if (st[2]) merged[23:16] = wd[23:16];
                        if (st[3]) merged[31:24] = wd[31:24];
                        ref_mem[a[15:2]] = merged;
                        n_st = n_st + 1;
                    end
                end
                @(posedge clk); #1;
            end
            d_re = 0; d_we = 0;
        end
        // ---------------- flush and compare the complete main memory
        d_re = 0; d_we = 0; d_commit = 0;
        run_i <= 1'b0;
        repeat (40) @(posedge clk);                    // let an I refill finish
        d_flush = 1;
        k = 0;
        while (!d_flushed && k < 200000) begin @(posedge clk); k = k + 1; end
        if (!d_flushed) begin errors = errors + 1; $display("ERROR flush did not finish"); end
        for (k = 0; k < WORDS; k = k + 1)
            if (u_mem.mem[k] !== ref_mem[k]) begin
                errors = errors + 1;
                if (errors < 20) $display("ERROR final memory word %04h = %08h exp %08h", k, u_mem.mem[k], ref_mem[k]);
            end
        $display("CACHE-TB seed=%0d LAT=%0d loads=%0d stores=%0d fetch-hits=%0d icache-miss=%0d dcache-miss=%0d writebacks=%0d errors=%0d",
                 seed0, `LAT, n_ld, n_st, n_fetch, n_icm, n_dcm, n_wb, errors);
        if (errors == 0 && n_wb > 0 && n_icm > 0) $display("CACHE-TB PASS");
        else                                       $display("CACHE-TB FAIL");
        $finish;
    end
endmodule
