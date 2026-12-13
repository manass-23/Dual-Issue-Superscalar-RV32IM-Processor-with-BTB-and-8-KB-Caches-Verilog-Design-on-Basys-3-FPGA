`timescale 1ns/1ps
// Models VIO command signals without proprietary JTAG IP. Tests actual loader + SoC.
module tb_studio;
    reg clk=0; always #5 clk=~clk;
    reg rst=1, single_issue=0, request=0, write_word=0;
    reg [13:0] address=0;
    reg [31:0] data=0;
    wire ack,busy,host_we,host_re,halted,mem_flushed;
    reg read_word=0;
    wire [31:0] host_rdata,read_data;
    wire [13:0] host_addr;
    wire [31:0] host_data,cycles,retired,dual;
    reg [31:0] image [0:16383];
    integer i,dual_cycles;
    studio_loader loader(.clk(clk),.allowed(rst),.request(request),.write_word(write_word),.read_word(read_word),.read_data(read_data),.mem_rdata(host_rdata),.mem_re(host_re),.address(address),.data(data),.ack(ack),.busy(busy),.mem_we(host_we),.mem_addr(host_addr),.mem_data(host_data));
    soc_top #(.HOST_LOAD(1),.RUNTIME_DUAL(1),.MEM_FILE("program.mem")) dut(
        .clk(clk),.rst(rst),.run_en(1'b1),.single_issue(single_issue),.host_we(host_we),.host_re(host_re),.host_rdata(host_rdata),.host_addr(host_addr),.host_data(host_data),
        .halted(halted),.mem_flushed(mem_flushed),.dbg_reg_addr(5'd0),.perf_cycles(cycles),.perf_instret(retired),.perf_dual(dual));
    task cmd;
        input wr; input [13:0] a; input [31:0] d;
        begin
            @(negedge clk); write_word=wr; address=a; data=d;
            @(negedge clk); request=~request;
            wait(ack===request); @(negedge clk);
        end
    endtask
    task run_demo;
        input single;
        begin
            @(negedge clk); rst=1; single_issue=single;
            repeat(5) @(negedge clk);
            cmd(0,0,0);
            if (dut.g_mem.u_mem.mem[2048] !== 0 || dut.g_mem.u_mem.mem[2049] !== 0) $fatal(1,"clear failed");
            for(i=0;i<16384;i=i+1) if(image[i]!=0) cmd(1,i,image[i]);
            @(negedge clk); read_word=1; write_word=0; address=2048;
            @(negedge clk); request=~request;
            wait(ack===request); @(negedge clk);
            if(read_data !== 100) $fatal(1,"BRAM readback failed");
            read_word=0;
            @(negedge clk); rst=0;
            wait(halted===1'b1 && mem_flushed===1'b1); @(negedge clk);
            if(retired!==22 || dut.u_core.u_id.u_rf.regs[13]!==47 || dut.u_core.u_id.u_rf.regs[12]!==35 || dut.g_mem.u_mem.mem[2049]!==105) $fatal(1,"functional mismatch");
            if(single && dual!==0) $fatal(1,"single issue mode failed");
            if(!single && dual!==6) $fatal(1,"dual issue count mismatch");
            $display("mode single=%0d cycles=%0d retired=%0d dual=%0d",single,cycles,retired,dual);
        end
    endtask
    initial begin
        $readmemh("program.mem",image);
        // A disallowed request must not be acknowledged.
        @(negedge clk); rst=0; request=1; repeat(4) @(negedge clk);
        if(ack!==0 || host_we!==0) $fatal(1,"false acknowledgement");
        request=0; rst=1;
        run_demo(0); dual_cycles=cycles;
        run_demo(1);
        $display("STUDIO PASS: loader, cache reset, both issue modes; dual=%0d single=%0d cycles",dual_cycles,cycles);
        $finish;
    end
    initial begin #10000000; $fatal(1,"studio timeout"); end
endmodule
