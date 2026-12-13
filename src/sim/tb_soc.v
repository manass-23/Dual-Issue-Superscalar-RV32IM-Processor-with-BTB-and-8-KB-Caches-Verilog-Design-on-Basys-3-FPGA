`timescale 1ns/1ps

// Demonstration of the complete RV32IM dual-issue processor.
// program.mem contains wave_demo.S, ending with EBREAK.
module tb_soc;
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    // Processor status and pipeline control
    wire halted, mem_flushed;
    wire [31:0] dbg_pc;
    wire dbg_issue_a, dbg_issue_b, dbg_stall, dbg_redirect;

    // Performance measurements
    wire [31:0] perf_cycles, perf_instret, perf_dual;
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
        .perf_dual(perf_dual), .perf_issue(),
        .perf_ldstall(perf_ldstall), .perf_bubble(), .perf_exbusy(),
        .perf_membusy(perf_membusy), .perf_branch(perf_branch),
        .perf_mispred(perf_mispred), .perf_icmiss(perf_icmiss),
        .perf_dcmiss(perf_dcmiss), .perf_dcwb()
    );

    // Direct observations of internal hardware signals (simulation only).
    wire rollback = dut.u_core.rollback;
    wire hold_valid = dut.u_core.hold_valid;
    wire adv = dut.u_core.adv;
    wire [31:0] x1  = dut.u_core.u_id.u_rf.regs[1];
    wire [31:0] x2  = dut.u_core.u_id.u_rf.regs[2];
    wire [31:0] x3  = dut.u_core.u_id.u_rf.regs[3];
    wire [31:0] x4  = dut.u_core.u_id.u_rf.regs[4];
    wire [31:0] x7  = dut.u_core.u_id.u_rf.regs[7];
    wire [31:0] x8  = dut.u_core.u_id.u_rf.regs[8];
    wire [31:0] x11 = dut.u_core.u_id.u_rf.regs[11];
    wire [31:0] x12 = dut.u_core.u_id.u_rf.regs[12];
    wire [31:0] x13 = dut.u_core.u_id.u_rf.regs[13];
    // Byte address 0x2004, word index 2049, after D-cache write-back.
    wire [31:0] stored_word = dut.g_mem.u_mem.mem[2049];

    // Reset, execute the program, and wait for dirty cache data to be saved.
    initial begin
        repeat (4) @(posedge clk);
        rst <= 1'b0;
        wait (halted === 1'b1);
        wait (mem_flushed === 1'b1);
        @(negedge clk);

        $display("----- RV32IM DUAL-ISSUE PROCESSOR -----");
        $display("x1=%0d x2=%0d x3=%0d x4=%0d", x1,x2,x3,x4);
        $display("x7=%0d x8=%0d x11=%0d x12=%0d x13=%0d", x7,x8,x11,x12,x13);
        $display("Memory[0x2004]=%0d", stored_word);
        $display("Cycles=%0d Instructions=%0d Dual-issue cycles=%0d", perf_cycles,perf_instret,perf_dual);
        if (perf_instret != 0 && perf_cycles != 0)
            $display("CPI=%0.3f IPC=%0.3f", (1.0*perf_cycles)/perf_instret, (1.0*perf_instret)/perf_cycles);
        $display("Load-use stalls=%0d Branches=%0d Mispredictions=%0d", perf_ldstall,perf_branch,perf_mispred);
        $display("I-cache misses=%0d D-cache misses=%0d Memory stall cycles=%0d", perf_icmiss,perf_dcmiss,perf_membusy);

        // Case inequality also catches undefined (X) and high-impedance (Z) bits.
        if (x1 !== 32'd5 || x2 !== 32'd7 || x3 !== 32'd12 || x4 !== 32'd17 ||
            x7 !== 32'd100 || x8 !== 32'd105 || x11 !== 32'd0 ||
            x12 !== 32'd35 || x13 !== 32'd47 || stored_word !== 32'd105 ||
            perf_instret !== 32'd22 || halted !== 1'b1 || mem_flushed !== 1'b1)
            $display("RESULT: FAIL - unexpected register, memory or retirement result");
        else
            $display("RESULT: PASS - registers, memory and retirement count match");
        $finish;
    end

    // Prevent an infinite simulation if the processor or cache fails to finish.
    initial begin
        #1000000;
        $display("RESULT: FAIL - simulation timeout");
        $finish;
    end
endmodule
