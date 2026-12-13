// ============================================================================
//  tb_basys3.v  -  testbench for the Basys 3 wrapper (fpga/basys3_top.v)
//
//  Checks: clock generator (simulation model), reset, halt LED, memory-flushed LED, 7-segment
//  decoding of registers / PC / performance counters selected with the switches (both banks,
//  low and high half), btnC reset and single-step mode (btnU).
//      iverilog -g2005 -I rtl -o sim/tb_basys3.vvp tb/tb_basys3.v fpga/basys3_top.v fpga/clock_gen.v \
//               fpga/seg7_driver.v fpga/debounce_pulse.v fpga/pulse_stretch.v rtl/*.v
//      vvp sim/tb_basys3.vvp +PROG=programs/build/t09_pairs.hex
//  (the program must halt with EBREAK; fpga/program.hex is the never-ending demo)
// ============================================================================
`timescale 1ns/1ps
module tb_basys3;
    reg clk = 1'b0;
    always #5 clk = ~clk;                       // 100 MHz board clock

    reg         btnC = 1'b0, btnU = 1'b0;
    reg  [15:0] sw   = 16'd0;
    wire [15:0] led;
    wire [6:0]  seg;
    wire        dp;
    wire [3:0]  an;

    basys3_top #(.SIM_DIV(2), .DEBOUNCE_W(4), .REFRESH_W(8)) dut (
        .clk(clk), .btnC(btnC), .btnU(btnU), .sw(sw), .led(led), .seg(seg), .dp(dp), .an(an)
    );

    // ---- reconstruct what the 7-segment display shows --------------------------------
    function [3:0] seg2hex;
        input [6:0] s;
        case (s)
            7'b1000000: seg2hex = 4'h0;  7'b1111001: seg2hex = 4'h1;  7'b0100100: seg2hex = 4'h2;
            7'b0110000: seg2hex = 4'h3;  7'b0011001: seg2hex = 4'h4;  7'b0010010: seg2hex = 4'h5;
            7'b0000010: seg2hex = 4'h6;  7'b1111000: seg2hex = 4'h7;  7'b0000000: seg2hex = 4'h8;
            7'b0010000: seg2hex = 4'h9;  7'b0001000: seg2hex = 4'hA;  7'b0000011: seg2hex = 4'hB;
            7'b1000110: seg2hex = 4'hC;  7'b0100001: seg2hex = 4'hD;  7'b0000110: seg2hex = 4'hE;
            default:    seg2hex = 4'hF;
        endcase
    endfunction

    reg [15:0] shown = 16'd0;
    always @(negedge clk) begin
        case (an)
            4'b1110: shown[3:0]   <= seg2hex(seg);
            4'b1101: shown[7:4]   <= seg2hex(seg);
            4'b1011: shown[11:8]  <= seg2hex(seg);
            4'b0111: shown[15:12] <= seg2hex(seg);
            default: ;
        endcase
    end

    integer errors = 0;
    task check;
        input [511:0] what;
        input [31:0]  got;
        input [31:0]  exp;
        begin
            if (got !== exp) begin
                $display("FAIL: %0s  got %h  expected %h", what, got, exp);
                errors = errors + 1;
            end else
                $display("ok  : %0s = %h", what, got);
        end
    endtask

    task settle;                                // a few complete display refresh frames
        begin
            repeat (3000) @(posedge clk);
        end
    endtask

    integer i0, k;

    initial begin
        // ------------------------------------------------ run until the program halts
        wait (led[0] === 1'b1);
        $display("TB: core halted, LED0 on");
        wait (led[7] === 1'b1);
        $display("TB: D-cache flushed, LED7 on");
        settle;
        check("decimal points on while halted", {31'd0, dp}, 32'd0);

        // ------------------------------------------------ display views, bank A
        sw[9] = 1'b0; sw[8] = 1'b0;
        for (k = 1; k < 32; k = k + 7) begin
            sw[7:5] = 3'd0; sw[4:0] = k;  settle;
            check("display register (low half)", {16'd0, shown}, {16'd0, dut.u_soc.u_core.u_id.u_rf.regs[k][15:0]});
        end
        sw[4:0] = 5'd2; sw[8] = 1'b1;                  settle;
        check("display register x2 (high half)", {16'd0, shown}, {16'd0, dut.u_soc.u_core.u_id.u_rf.regs[2][31:16]});
        sw[8] = 1'b0;
        sw[7:5] = 3'd1;                                settle;
        check("display PC (low)",        {16'd0, shown}, {16'd0, dut.u_soc.dbg_pc[15:0]});
        sw[7:5] = 3'd2;                                settle;
        check("display cycles (low)",    {16'd0, shown}, {16'd0, dut.u_soc.perf_cycles[15:0]});
        sw[7:5] = 3'd3;                                settle;
        check("display instret (low)",   {16'd0, shown}, {16'd0, dut.u_soc.perf_instret[15:0]});
        sw[7:5] = 3'd4;                                settle;
        check("display dual (low)",      {16'd0, shown}, {16'd0, dut.u_soc.perf_dual[15:0]});
        sw[7:5] = 3'd6;                                settle;
        check("display I-cache misses",  {16'd0, shown}, {16'd0, dut.u_soc.perf_icmiss[15:0]});
        sw[7:5] = 3'd7;                                settle;
        check("display D-cache misses",  {16'd0, shown}, {16'd0, dut.u_soc.perf_dcmiss[15:0]});
        // ------------------------------------------------ bank B
        sw[9] = 1'b1;
        sw[7:5] = 3'd1;                                settle;
        check("display branches (bank B)", {16'd0, shown}, {16'd0, dut.u_soc.perf_branch[15:0]});
        sw[7:5] = 3'd7;                                settle;
        check("display test pattern low",  {16'd0, shown}, 32'h5EC5);
        sw[8] = 1'b1;                                  settle;
        check("display test pattern high", {16'd0, shown}, 32'h2026);
        $display("TB: cycles=%0d instret=%0d dual=%0d icmiss=%0d dcmiss=%0d", dut.u_soc.perf_cycles,
                 dut.u_soc.perf_instret, dut.u_soc.perf_dual, dut.u_soc.perf_icmiss, dut.u_soc.perf_dcmiss);

        // ------------------------------------------------ reset (btnC) and single step
        sw = 16'd0;
        btnC = 1'b1; repeat (400) @(posedge clk);
        check("halt LED off while reset is held", {31'd0, led[0]}, 32'd0);
        check("cycle counter cleared by reset", dut.u_soc.perf_cycles, 32'd0);
        btnC = 1'b0;
        repeat (400) @(posedge clk);
        sw[15] = 1'b1;                                 // step mode
        btnC = 1'b1; repeat (400) @(posedge clk); btnC = 1'b0;
        repeat (400) @(posedge clk);
        i0 = dut.u_soc.perf_cycles;
        repeat (500) @(posedge clk);
        check("no progress without a step", dut.u_soc.perf_cycles, i0);
        btnU = 1'b1; repeat (200) @(posedge clk); btnU = 1'b0; repeat (200) @(posedge clk);
        check("one step = one cycle", dut.u_soc.perf_cycles, i0 + 1);
        btnU = 1'b1; repeat (200) @(posedge clk); btnU = 1'b0; repeat (200) @(posedge clk);
        check("two steps = two cycles", dut.u_soc.perf_cycles, i0 + 2);
        sw[15] = 1'b0;                                 // free run again
        wait (led[0] === 1'b1);
        check("program halts again after reset / step", {31'd0, led[0]}, 32'd1);

        if (errors == 0) $display("TB-BASYS3: ALL CHECKS PASSED");
        else             $display("TB-BASYS3: %0d CHECKS FAILED", errors);
        $finish;
    end

    initial begin
        #400_000_000;
        $display("TB-BASYS3: TIMEOUT");
        $finish;
    end
endmodule
