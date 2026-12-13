`timescale 1ns/1ps
// ============================================================================
//  basys3_top.v  -  Digilent Basys 3 (Artix-7 XC7A35T-1CPG236C) wrapper for the RISC-V SoC
//
//  Clock   : 100 MHz board clock -> MMCM -> core clock (default 25 MHz, see clock_gen.v).
//            All logic of this design runs on the core clock (no clock-domain crossings).
//  Design  : soc_top with the 8 KB I-cache, 8 KB D-cache and 64 KB main memory (BRAM).
//            The program image is fpga/program.mem (put into the bitstream by $readmemh).
//
//  Controls
//    btnC     : reset (the program starts again; note: data that the program changed is NOT
//               reloaded, only a new bitstream download reloads the memory)
//    btnU     : one pipeline cycle per press, when sw[15] = 1 (single-step mode)
//    sw[4:0]  : register number for view 0
//    sw[9]    : view bank (0 = A, 1 = B)
//    sw[7:5]  : view            bank A (sw[9]=0)          bank B (sw[9]=1)
//                 0             register x[sw[4:0]]        load-use stall cycles
//                 1             fetch PC                    branches resolved
//                 2             cycles                      D-cache write-backs
//                 3             retired instructions        D-cache stall cycles
//                 4             dual-issue cycles           divider stall cycles
//                 5             mispredictions              bubble cycles
//                 6             I-cache misses              issue cycles
//                 7             D-cache misses              constant 0x5EC5 / 0x2026 (display test)
//    sw[8]    : 0 = lower 16 bits, 1 = upper 16 bits of the selected 32-bit value
//    sw[15]   : 1 = single-step mode
//  Display : 4 hex digits; the decimal points are on when the core has halted
//  LEDs    : led[0] halted        led[1] step mode      led[2] dual issue   led[3] load-use stall
//            led[4] flush         led[5] issue          led[6] D-cache busy led[7] memory flushed
//            led[15:8] PC[9:2]
// ============================================================================
module basys3_top #(
    parameter real CLKOUT0_DIV = 40.0,       // core clock = 1000 MHz / CLKOUT0_DIV (40 -> 25 MHz)
    parameter      SIM_DIV     = 4,          // simulation only (clock_gen.v)
    parameter      DEBOUNCE_W  = 18,         // button debounce: 2^18 core cycles ~ 10 ms at 25 MHz
    parameter      REFRESH_W   = 18,         // 7-segment refresh
    parameter      HAS_M       = 1,
    parameter      MEM_LAT     = 2,
    parameter      MEM_FILE    = "program.mem"
) (
    input  wire        clk,
    input  wire        btnC,
    input  wire        btnU,
    input  wire [15:0] sw,
    output wire [15:0] led,
    output wire [6:0]  seg,
    output wire        dp,
    output wire [3:0]  an
);
    // ------------------------------------------------------------------ core clock
    wire clk_core, locked;
    clock_gen #(.CLKOUT0_DIV(CLKOUT0_DIV), .SIM_DIV(SIM_DIV)) u_clk (
        .clk_in(clk), .clk_out(clk_core), .locked(locked)
    );

    // ------------------------------------------------------------------ reset + step control
    reg [3:0] por = 4'd0;                           // power-on reset after the MMCM locks
    always @(posedge clk_core) begin
        if (!locked)          por <= 4'd0;
        else if (por != 4'hF) por <= por + 4'd1;
    end

    wire btnC_pulse, btnC_level, step_pulse, btnU_level;
    debounce_pulse #(.CNT_W(DEBOUNCE_W)) u_db_rst  (.clk(clk_core), .in(btnC), .pulse(btnC_pulse), .level(btnC_level));
    debounce_pulse #(.CNT_W(DEBOUNCE_W)) u_db_step (.clk(clk_core), .in(btnU), .pulse(step_pulse), .level(btnU_level));

    reg [15:0] sw_q = 16'd0;                        // synchronise the switches
    always @(posedge clk_core) sw_q <= sw;

    // VIO defaults to zero, so physical controls retain their original behavior.
    (* keep = "true" *) wire vio_enable, vio_reset, vio_step_mode, vio_step;
    (* keep = "true" *) wire [4:0] vio_reg_addr;
    (* keep = "true" *) wire vio_single_issue;
    (* keep = "true" *) wire vio_load_req;
    (* keep = "true" *) wire vio_load_write, vio_load_read;
    (* keep = "true" *) wire [13:0] vio_load_addr;
    (* keep = "true" *) wire [31:0] vio_load_data;
    (* keep = "true" *) wire loader_ack, loader_busy;
    wire host_we, host_re;
    wire [31:0] host_rdata;
    (* keep = "true" *) wire [31:0] loader_rdata;
    wire [13:0] host_addr;
    wire [31:0] host_data;
    (* keep = "true" *) reg single_active = 0;
    reg vio_step_d = 1'b0;
    always @(posedge clk_core) vio_step_d <= vio_step;
    wire vio_step_pulse = vio_step & ~vio_step_d;
    (* keep = "true" *) wire step_mode = vio_enable ? vio_step_mode : sw_q[15];
    (* keep = "true" *) wire selected_step = vio_enable ? vio_step_pulse : step_pulse;
    (* keep = "true" *) wire [4:0] selected_reg = vio_enable ? vio_reg_addr : sw_q[4:0];

    (* keep = "true" *) reg rst = 1'b1;
    (* keep = "true" *) wire loader_allowed = rst & vio_enable & vio_reset;
    always @(posedge clk_core) rst <= (por != 4'hF) | btnC_level | (vio_enable & vio_reset);

    // Mode changes only while reset is active. Never switch a live pipeline.
    always @(posedge clk_core) if (rst) single_active <= vio_enable & vio_single_issue;
    studio_loader u_loader (.clk(clk_core), .allowed(loader_allowed),
        .request(vio_load_req), .write_word(vio_load_write), .read_word(vio_load_read), .address(vio_load_addr), .data(vio_load_data),
        .ack(loader_ack), .busy(loader_busy), .read_data(loader_rdata), .mem_rdata(host_rdata), .mem_re(host_re), .mem_we(host_we), .mem_addr(host_addr), .mem_data(host_data));
    reg run_en = 1'b1;
    always @(posedge clk_core) run_en <= step_mode ? selected_step : 1'b1;

    // ------------------------------------------------------------------ the processor system
    (* keep = "true" *) wire        halted, mem_flushed;
    (* keep = "true" *) wire [31:0] dbg_pc, dbg_reg_data;
    (* keep = "true" *) wire        dbg_issue_a, dbg_issue_b, dbg_stall, dbg_redirect;
    (* keep = "true" *) wire [31:0] perf_cycles, perf_instret, perf_dual, perf_issue, perf_ldstall, perf_bubble;
    (* keep = "true" *) wire [31:0] perf_exbusy, perf_membusy, perf_branch, perf_mispred, perf_icmiss, perf_dcmiss, perf_dcwb;

    wire        dbg_rollback;
    wire        dbg_hold_valid;
    wire        dbg_adv;
    wire [31:0] dbg_id_inst_a;
    wire [31:0] dbg_id_inst_b;
    wire        dbg_raw;
    wire        dbg_mispred;
    wire        dbg_mem_busy;
    wire        dbg_ex_busy;
    wire        dbg_ret_a;
    wire        dbg_ret_b;

    (* keep = "true" *) wire [263:0] dbg_stage;
    (* keep = "true" *) wire [1:0] dbg_fetch_valid;
    (* keep = "true" *) wire [11:0] dbg_forward;
    (* keep = "true" *) wire [63:0] dbg_ex_results;
    soc_top #(
        .HAS_M(HAS_M), .DUAL_ISSUE(1), .RUNTIME_DUAL(1), .HOST_LOAD(1), .USE_BPU(1), .BTB_IDX_W(4),
        .USE_CACHE(1), .ICACHE_SETS(128), .DCACHE_SETS(128),
        .MEM_WORDS(16384), .MEM_LAT(MEM_LAT), .MEM_FILE(MEM_FILE)
    ) u_soc (
        .clk(clk_core), .rst(rst), .run_en(run_en),
        .single_issue(single_active), .host_we(host_we), .host_re(host_re), .host_rdata(host_rdata), .host_addr(host_addr), .host_data(host_data), .halted(halted), .mem_flushed(mem_flushed),
        .dbg_pc(dbg_pc), .dbg_reg_addr(selected_reg), .dbg_reg_data(dbg_reg_data),
        .dbg_issue_a(dbg_issue_a), .dbg_issue_b(dbg_issue_b), .dbg_stall(dbg_stall), .dbg_redirect(dbg_redirect),
        .dbg_rollback(dbg_rollback),
        .dbg_hold_valid(dbg_hold_valid),
        .dbg_adv(dbg_adv),
        .dbg_id_inst_a(dbg_id_inst_a),
        .dbg_id_inst_b(dbg_id_inst_b),
        .dbg_raw(dbg_raw),
        .dbg_mispred(dbg_mispred),
        .dbg_mem_busy(dbg_mem_busy),
        .dbg_ex_busy(dbg_ex_busy), .dbg_stage(dbg_stage), .dbg_fetch_valid(dbg_fetch_valid),
        .dbg_forward(dbg_forward), .dbg_ex_results(dbg_ex_results),
        .dbg_ret_a(dbg_ret_a),
        .dbg_ret_b(dbg_ret_b),
        .perf_cycles(perf_cycles), .perf_instret(perf_instret), .perf_dual(perf_dual), .perf_issue(perf_issue),
        .perf_ldstall(perf_ldstall), .perf_bubble(perf_bubble), .perf_exbusy(perf_exbusy),
        .perf_membusy(perf_membusy), .perf_branch(perf_branch), .perf_mispred(perf_mispred),
        .perf_icmiss(perf_icmiss), .perf_dcmiss(perf_dcmiss), .perf_dcwb(perf_dcwb)
    );

    // ------------------------------------------------------------------ display
    reg [31:0] view_val;
    always @* begin
        case ({sw_q[9], sw_q[7:5]})
            4'd0:    view_val = dbg_reg_data;
            4'd1:    view_val = dbg_pc;
            4'd2:    view_val = perf_cycles;
            4'd3:    view_val = perf_instret;
            4'd4:    view_val = perf_dual;
            4'd5:    view_val = perf_mispred;
            4'd6:    view_val = perf_icmiss;
            4'd7:    view_val = perf_dcmiss;
            4'd8:    view_val = perf_ldstall;
            4'd9:    view_val = perf_branch;
            4'd10:   view_val = perf_dcwb;
            4'd11:   view_val = perf_membusy;
            4'd12:   view_val = perf_exbusy;
            4'd13:   view_val = perf_bubble;
            4'd14:   view_val = perf_issue;
            default: view_val = 32'h2026_5EC5;
        endcase
    end
    reg [15:0] shown = 16'd0;
    always @(posedge clk_core) shown <= sw_q[8] ? view_val[31:16] : view_val[15:0];

    seg7_driver #(.REFRESH_W(REFRESH_W)) u_seg (
        .clk(clk_core), .value(shown), .dp_on(halted), .seg(seg), .dp(dp), .an(an)
    );

    // ------------------------------------------------------------------ LEDs
    // D-cache busy event = the D-cache stall counter changed in this cycle
    reg  [31:0] membusy_q = 32'd0;
    always @(posedge clk_core) membusy_q <= perf_membusy;
    wire dbusy_ev = (perf_membusy != membusy_q);

    wire led_dual, led_stall, led_flush, led_issue, led_dbusy;
    pulse_stretch u_ps0 (.clk(clk_core), .in(dbg_issue_b),  .out(led_dual));
    pulse_stretch u_ps1 (.clk(clk_core), .in(dbg_stall),    .out(led_stall));
    pulse_stretch u_ps2 (.clk(clk_core), .in(dbg_redirect), .out(led_flush));
    pulse_stretch u_ps3 (.clk(clk_core), .in(dbg_issue_a),  .out(led_issue));
    pulse_stretch u_ps4 (.clk(clk_core), .in(dbusy_ev),     .out(led_dbusy));

    assign led = {dbg_pc[9:2], mem_flushed, led_dbusy, led_issue, led_flush, led_stall, led_dual, step_mode, halted};

    // Hardware-only debug IP. Run setup_debug.tcl before hardware synthesis.
    // The sampling clock always runs, including during pause/halt/reset.
`ifdef SYNTHESIS
    riscv_vio u_vio (
        .clk(clk_core),
        .probe_in0(dbg_reg_data),
        .probe_in1(dbg_pc),
        .probe_in2(halted),
        .probe_in3(mem_flushed),
        .probe_in4(perf_cycles),
        .probe_in5(perf_instret),
        .probe_in6(perf_dual),
        .probe_in7(perf_ldstall),
        .probe_in8(perf_branch),
        .probe_in9(perf_mispred),
        .probe_in10(perf_icmiss),
        .probe_in11(perf_dcmiss),
        .probe_in12(perf_membusy),
        .probe_in13(perf_exbusy),
        .probe_out0(vio_enable),
        .probe_out1(vio_reset),
        .probe_out2(vio_step_mode),
        .probe_out3(vio_step),
        .probe_out4(vio_reg_addr),
        .probe_out5(vio_single_issue),
        .probe_out6(vio_load_req),
        .probe_out7(vio_load_write),
        .probe_out8(vio_load_addr),
        .probe_out9(vio_load_data),
        .probe_out10(vio_load_read),
        .probe_in14(loader_ack),
        .probe_in15(loader_busy),
        .probe_in16(rst),
        .probe_in17(single_active),
        .probe_in18(perf_issue),
        .probe_in19(perf_bubble),
        .probe_in20(perf_dcwb),
        .probe_in21(loader_rdata),
        .probe_in22(loader_allowed)
    );
    // ILA reduced to 5 probes: the Vivado BASIC licence allows at most 5 ILA probes.
    // These are the signals the Studio app needs to check the retirement (instruction) trace.
    riscv_ila u_ila (
        .clk(clk_core),
        .probe0(rst),          // trigger: capture starts when reset is released
        .probe1(dbg_stage),    // packed PC + valid of every pipeline slot
        .probe2(dbg_ret_a),    // pipe A retires an instruction
        .probe3(dbg_ret_b),    // pipe B retires an instruction
        .probe4(halted)        // processor halted
    );
`else
    // Behavioral simulation does not model JTAG. Keep physical controls active.
    assign vio_enable = 1'd0;
    assign vio_reset = 1'd0;
    assign vio_step_mode = 1'd0;
    assign vio_step = 1'd0;
    assign vio_reg_addr = 5'd0;
    assign vio_single_issue = 1'd0;
    assign vio_load_req = 1'd0;
    assign vio_load_write = 1'd0;
    assign vio_load_read = 1'd0;
    assign vio_load_addr = 14'd0;
    assign vio_load_data = 32'd0;

`endif
endmodule

// Host commands are mutually exclusive: clear (00), write (01), read (10).
// Ack changes only after real BRAM access. Reset/enable loss aborts without ack.
module studio_loader(
    input wire clk, input wire allowed,
    input wire request, input wire write_word, input wire read_word,
    input wire [13:0] address, input wire [31:0] data,
    output reg ack = 0, output wire busy,
    output reg [31:0] read_data = 0, input wire [31:0] mem_rdata,
    output wire mem_we, output wire mem_re,
    output wire [13:0] mem_addr, output wire [31:0] mem_data
);
    reg [13:0] clear_addr = 0;
    reg clearing = 0, reading = 0, target = 0;
    wire pending = request != ack;
    assign busy = clearing | reading;
    assign mem_we = allowed & (clearing | (~busy & pending & write_word & ~read_word));
    assign mem_re = allowed & ~busy & pending & read_word & ~write_word;
    assign mem_addr = clearing ? clear_addr : address;
    assign mem_data = clearing ? 32'd0 : data;
    always @(posedge clk) begin
        if (!allowed) begin
            clearing <= 0;
            reading <= 0;
            // Never acknowledge a command that did not complete.
        end else if (clearing) begin
            if (&clear_addr) begin clearing <= 0; ack <= target; end
            else clear_addr <= clear_addr + 1'b1;
        end else if (reading) begin
            read_data <= mem_rdata;
            reading <= 0;
            ack <= target;
        end else if (pending) begin
            if (write_word && !read_word) ack <= request;
            else if (read_word && !write_word) begin reading <= 1; target <= request; end
            else if (!write_word && !read_word) begin
                target <= request; clear_addr <= 0; clearing <= 1;
            end
        end
    end
endmodule
