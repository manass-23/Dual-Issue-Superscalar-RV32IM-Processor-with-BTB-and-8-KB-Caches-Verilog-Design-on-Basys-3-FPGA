`timescale 1ns/1ps
// ============================================================================
//  debounce_pulse.v  -  synchronise + debounce a push button, give ONE clock-wide pulse per press
//  (clocked by the core clock; CNT_W = 18 -> about 10 ms at 25 MHz)
// ============================================================================
module debounce_pulse #(
    parameter CNT_W = 18
) (
    input  wire clk,
    input  wire in,
    output reg  pulse,
    output reg  level
);
    reg s0 = 1'b0, s1 = 1'b0;
    reg [CNT_W-1:0] cnt = {CNT_W{1'b0}};

    always @(posedge clk) begin
        s0    <= in;
        s1    <= s0;
        pulse <= 1'b0;
        if (s1 == level) begin
            cnt <= {CNT_W{1'b0}};
        end else begin
            cnt <= cnt + {{(CNT_W-1){1'b0}}, 1'b1};
            if (&cnt) begin
                level <= s1;
                if (s1) pulse <= 1'b1;
            end
        end
    end

    initial begin
        pulse = 1'b0;
        level = 1'b0;
    end
endmodule
