`timescale 1ns/1ps
// ============================================================================
//  clock_gen.v  -  core clock for the Basys 3 board (100 MHz crystal -> core clock)
//
//  Synthesis (Vivado defines SYNTHESIS): one MMCME2_BASE of the Artix-7
//      VCO        = 100 MHz x CLKFBOUT_MULT (10)  = 1000 MHz   (allowed: 600 ... 1200 MHz for speed grade -1)
//      core clock = VCO / CLKOUT0_DIV                (40 -> 25 MHz, 50 -> 20 MHz, 25 -> 40 MHz)
//      'locked' = 1 when the clock is stable (used for the reset).
//      Vivado derives the timing constraint of the core clock automatically from the MMCM.
//  Simulation: a simple clock divider (SIM_DIV, even number) so the simulation is fast.
// ============================================================================
module clock_gen #(
    parameter real CLKOUT0_DIV = 40.0,    // core clock = 1000 MHz / CLKOUT0_DIV
    parameter      SIM_DIV     = 4        // simulation only: core clock = clk_in / SIM_DIV
) (
    input  wire clk_in,                   // 100 MHz board clock
    output wire clk_out,                  // core clock (global clock buffer)
    output wire locked
);
`ifdef SYNTHESIS
    wire clk_fb, clk_mmcm;

    MMCME2_BASE #(
        .BANDWIDTH        ("OPTIMIZED"),
        .CLKIN1_PERIOD    (10.0),           // 100 MHz
        .DIVCLK_DIVIDE    (1),
        .CLKFBOUT_MULT_F  (10.0),           // VCO = 1000 MHz
        .CLKFBOUT_PHASE   (0.0),
        .CLKOUT0_DIVIDE_F (CLKOUT0_DIV),
        .CLKOUT0_DUTY_CYCLE(0.5),
        .CLKOUT0_PHASE    (0.0),
        .STARTUP_WAIT     ("FALSE")
    ) u_mmcm (
        .CLKIN1   (clk_in),
        .CLKFBIN  (clk_fb),
        .CLKFBOUT (clk_fb),
        .CLKOUT0  (clk_mmcm),
        .CLKOUT0B (), .CLKOUT1 (), .CLKOUT1B (), .CLKOUT2 (), .CLKOUT2B (),
        .CLKOUT3  (), .CLKOUT3B (), .CLKOUT4 (), .CLKOUT5 (), .CLKOUT6 (), .CLKFBOUTB (),
        .LOCKED   (locked),
        .PWRDWN   (1'b0),
        .RST      (1'b0)
    );

    BUFG u_bufg (.I(clk_mmcm), .O(clk_out));
`else
    reg        clk_div = 1'b0;
    reg [15:0] cnt     = 16'd0;
    reg [3:0]  lock_cnt = 4'd0;
    always @(posedge clk_in) begin
        if (cnt == (SIM_DIV / 2 - 1)) begin
            cnt     <= 16'd0;
            clk_div <= ~clk_div;
        end else begin
            cnt <= cnt + 16'd1;
        end
        if (lock_cnt != 4'hF) lock_cnt <= lock_cnt + 4'd1;
    end
    assign clk_out = clk_div;
    assign locked  = (lock_cnt == 4'hF);
`endif
endmodule
