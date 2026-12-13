`timescale 1ns/1ps
module tb_debug_control;
    reg clk=0;
    always #5 clk=~clk;
    reg btnC=0, btnU=0;
    reg [15:0] sw=0;
    wire [15:0] led; wire [6:0] seg; wire dp; wire [3:0] an;
    basys3_top #(.SIM_DIV(4),.DEBOUNCE_W(4),.REFRESH_W(8)) dut
       (.clk(clk),.btnC(btnC),.btnU(btnU),.sw(sw),.led(led),.seg(seg),.dp(dp),.an(an));
    integer step_count=0;
    always @(posedge dut.clk_core) if(dut.run_en && !dut.rst && dut.step_mode) step_count=step_count+1;
    task tick;
      input integer n;
      begin repeat(n) @(negedge dut.clk_core); end
    endtask
    initial begin
      wait(led[0] && led[7]); tick(3);
      if(dut.perf_instret !== 32'd22 || dut.perf_dual !== 32'd6) $fatal(1,"baseline counters mismatch");
      force dut.vio_enable=1'b1;
      force dut.vio_reg_addr=5'd13;
      tick(3);
      if(dut.dbg_reg_data !== 32'd47) $fatal(1,"VIO register select mismatch");
      force dut.vio_step_mode=1'b1;
      force dut.vio_reset=1'b1; tick(5);
      force dut.vio_reset=1'b0; tick(5);
      if(dut.halted !== 1'b0 || dut.run_en !== 1'b0) $fatal(1,"VIO reset/pause mismatch");
      force dut.vio_step=1'b1; tick(10);
      if(step_count != 1) $fatal(1,"VIO step should be exactly one run_en pulse");
      force dut.vio_step=1'b0; tick(4);
      force dut.vio_step=1'b1; tick(10);
      if(step_count != 2) $fatal(1,"second VIO step mismatch");
      force dut.vio_step=1'b0;
      force dut.vio_step_mode=1'b0;
      wait(led[0] && led[7]); tick(3);
      if(dut.dbg_reg_data !== 32'd47 || dut.perf_instret !== 32'd22) $fatal(1,"rerun mismatch");
      $display("DEBUG CONTROL PASS (behavioral control logic only, JTAG IP not simulated)");
      $finish;
    end
    initial begin #1000000; $fatal(1,"debug control timeout"); end
endmodule
