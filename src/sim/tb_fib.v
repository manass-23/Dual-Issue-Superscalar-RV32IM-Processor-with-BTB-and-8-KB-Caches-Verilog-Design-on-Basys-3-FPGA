`timescale 1ns/1ps
// tb_fib : runs bench_fib (program.mem must hold bench_fib) and checks the result.
// Expected: x1 = 0x06197ECB (Fibonacci 40 = 102334155), memory[0x2000] = x1,
//           20505 retired instructions, halt + D-cache flush.
module tb_fib;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    wire halted, mem_flushed;
    wire [31:0] dbg_pc;
    wire dbg_issue_a, dbg_issue_b, dbg_stall, dbg_redirect;
    wire [31:0] perf_cycles, perf_instret, perf_dual, perf_issue;
    wire [31:0] perf_ldstall, perf_membusy, perf_branch;
    wire [31:0] perf_mispred, perf_icmiss, perf_dcmiss;

    soc_top #(
        .HAS_M(1), .DUAL_ISSUE(1), .USE_BPU(1), .BTB_IDX_W(4),
        .USE_CACHE(1), .ICACHE_SETS(128), .DCACHE_SETS(128),
        .MEM_WORDS(16384), .MEM_LAT(2), .MEM_FILE("program.mem")
    ) dut (
        .clk(clk), .rst(rst), .run_en(1'b1),
        .halted(halted), .mem_flushed(mem_flushed),
        .dbg_pc(dbg_pc), .dbg_reg_addr(5'd0), .dbg_reg_data(),
        .dbg_issue_a(dbg_issue_a), .dbg_issue_b(dbg_issue_b),
        .dbg_stall(dbg_stall), .dbg_redirect(dbg_redirect),
        .perf_cycles(perf_cycles), .perf_instret(perf_instret),
        .perf_dual(perf_dual), .perf_issue(perf_issue),
        .perf_ldstall(perf_ldstall), .perf_bubble(), .perf_exbusy(),
        .perf_membusy(perf_membusy), .perf_branch(perf_branch),
        .perf_mispred(perf_mispred), .perf_icmiss(perf_icmiss),
        .perf_dcmiss(perf_dcmiss), .perf_dcwb()
    );

    // Registers and the result word (byte address 0x2000 = word 2048)
    wire [31:0] x1  = dut.u_core.u_id.u_rf.regs[1];
    wire [31:0] x2  = dut.u_core.u_id.u_rf.regs[2];
    wire [31:0] x3  = dut.u_core.u_id.u_rf.regs[3];
    wire [31:0] x20 = dut.u_core.u_id.u_rf.regs[20];
    wire [31:0] result_word = dut.g_mem.u_mem.mem[2048];

    initial begin
        repeat (4) @(posedge clk);
        rst <= 1'b0;
        wait (halted === 1'b1);
        wait (mem_flushed === 1'b1);
        @(negedge clk);
        $display("----- bench_fib on the RV32IM dual-issue processor -----");
        $display("x1=0x%08h (%0d)  x3=%0d  x20=%0d", x1, x1, x3, x20);
        $display("Memory[0x2000]=0x%08h", result_word);
        $display("Cycles=%0d Instructions=%0d Dual-issue cycles=%0d", perf_cycles, perf_instret, perf_dual);
        $display("CPI=%0.3f IPC=%0.3f", (1.0*perf_cycles)/perf_instret, (1.0*perf_instret)/perf_cycles);
        $display("Branches=%0d Mispredictions=%0d I-cache misses=%0d D-cache misses=%0d",
                 perf_branch, perf_mispred, perf_icmiss, perf_dcmiss);
        if (x1 !== 32'h06197ECB || result_word !== 32'h06197ECB || x3 !== 32'd0 || x20 !== 32'd0 ||
            perf_instret !== 32'd20505 || halted !== 1'b1 || mem_flushed !== 1'b1)
            $display("RESULT: FAIL - unexpected bench_fib result");
        else
            $display("RESULT: PASS - bench_fib: x1 = Fibonacci(40), memory and retirement count match");
        $finish;
    end

    initial begin
        #2000000;
        $display("RESULT: FAIL - simulation timeout");
        $finish;
    end
endmodule
