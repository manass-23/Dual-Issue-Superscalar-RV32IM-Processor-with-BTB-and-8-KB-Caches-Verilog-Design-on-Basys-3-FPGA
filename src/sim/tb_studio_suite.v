`timescale 1ns/1ps
// Behavioral regression uses the real loader and RTL, not proprietary JTAG models.
// studio_suite.mem: case count, per case [nload,nret,nmem,require_dual],
// sparse image address/data pairs, 32 expected registers, final data address/value pairs.
module tb_studio_suite;
    reg clk=0; always #5 clk=~clk;
    reg rst=1, single_issue=0, request=0, write_word=0, read_word=0;
    reg [13:0] address=0;
    reg [31:0] data=0;
    wire ack,busy,host_we,host_re,halted,mem_flushed;
    wire [13:0] host_addr;
    wire [31:0] host_data,host_rdata,read_data,cycles,retired,dual;
    reg [31:0] vectors [0:8191];
    integer cursor,case_no,mode,k,nload,nret,nmem,require_dual,image_at,regs_at,mem_at;
    studio_loader loader(.clk(clk),.allowed(rst),.request(request),.write_word(write_word),.read_word(read_word),.address(address),.data(data),.ack(ack),.busy(busy),.read_data(read_data),.mem_rdata(host_rdata),.mem_we(host_we),.mem_re(host_re),.mem_addr(host_addr),.mem_data(host_data));
    soc_top #(.HOST_LOAD(1),.RUNTIME_DUAL(1),.MEM_FILE("program.mem")) dut(
        .clk(clk),.rst(rst),.run_en(1'b1),.single_issue(single_issue),.host_we(host_we),.host_re(host_re),.host_rdata(host_rdata),.host_addr(host_addr),.host_data(host_data),
        .halted(halted),.mem_flushed(mem_flushed),.dbg_reg_addr(5'd0),.perf_cycles(cycles),.perf_instret(retired),.perf_dual(dual));
    task cmd;
        input wr; input rd; input [13:0] a; input [31:0] d;
        begin
            @(negedge clk); write_word=wr; read_word=rd; address=a; data=d;
            @(negedge clk); request=~request;
            wait(ack===request && busy===1'b0); @(negedge clk);
        end
    endtask
    initial begin
        $readmemh("studio_suite.mem",vectors);
        if(vectors[0]!==13) $fatal(1,"Missing or incompatible suite vectors");
        // Reproduce the false-ACK failure: a request outside reset must not ack.
        @(negedge clk); rst=0; request=1; repeat(4) @(negedge clk);
        if(ack!==0 || host_we!==0 || host_re!==0) $fatal(1,"False acknowledgement while loader disabled");
        request=0; rst=1;
        cursor=1;
        for(case_no=0;case_no<vectors[0];case_no=case_no+1) begin
            nload=vectors[cursor]; nret=vectors[cursor+1]; nmem=vectors[cursor+2]; require_dual=vectors[cursor+3];
            image_at=cursor+4; regs_at=image_at+2*nload; mem_at=regs_at+32;
            cursor=mem_at+2*nmem;
            for(mode=0;mode<2;mode=mode+1) begin
                @(negedge clk); rst=1; single_issue=mode[0];
                repeat(5) @(negedge clk);
                cmd(0,0,0,0);
                cmd(0,1,0,0); if(read_data!==0) $fatal(1,"Clear low address failed");
                cmd(0,1,16383,0); if(read_data!==0) $fatal(1,"Clear high address failed");
                for(k=0;k<nload;k=k+1) begin
                    cmd(1,0,vectors[image_at+2*k][13:0],vectors[image_at+2*k+1]);
                    cmd(0,1,vectors[image_at+2*k][13:0],0);
                    if(read_data!==vectors[image_at+2*k+1]) $fatal(1,"Image readback mismatch");
                end
                @(negedge clk); rst=0;
                wait(halted===1'b1 && mem_flushed===1'b1); @(negedge clk);
                if(retired!==nret) $fatal(1,"Case %0d mode %0d retired %0d expected %0d",case_no+1,mode,retired,nret);
                for(k=0;k<32;k=k+1) begin
                    if(dut.u_core.u_id.u_rf.regs[k]!==vectors[regs_at+k]) $fatal(1,"Case %0d mode %0d x%0d got %h expected %h",case_no+1,mode,k,dut.u_core.u_id.u_rf.regs[k],vectors[regs_at+k]);
                end
                if(mode==1 && dual!==0) $fatal(1,"Single issue produced dual issue");
                if(mode==0 && require_dual && dual==0) $fatal(1,"Expected dual issue not observed");
                $display("STUDIO RTL CASE %0d single=%0d cycles=%0d retired=%0d dual=%0d",case_no+1,mode,cycles,retired,dual);
                @(negedge clk); rst=1; repeat(5) @(negedge clk);
                for(k=0;k<nmem;k=k+1) begin
                    cmd(0,1,vectors[mem_at+2*k][13:0],0);
                    if(read_data!==vectors[mem_at+2*k+1]) $fatal(1,"Case %0d mode %0d final BRAM word %h got %h expected %h",case_no+1,mode,vectors[mem_at+2*k],read_data,vectors[mem_at+2*k+1]);
                end
            end
        end
        $display("STUDIO_SUITE_PASS: 13 directed/benchmark programs, both issue modes, registers and selected memory");
        $finish;
    end
    initial begin #100000000; $fatal(1,"Studio regression timed out"); end
endmodule
