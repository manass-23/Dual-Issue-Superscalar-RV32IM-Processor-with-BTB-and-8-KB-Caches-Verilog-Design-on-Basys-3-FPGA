`timescale 1ns/1ps
// ============================================================================
//  pulse_stretch.v  -  makes single-cycle events visible on an LED (2^W cycles: W = 21 -> 84 ms at 25 MHz)
// ============================================================================
module pulse_stretch #(
    parameter W = 21
) (
    input  wire clk,
    input  wire in,
    output wire out
);
    reg [W-1:0] cnt = {W{1'b0}};
    always @(posedge clk) begin
        if (in)            cnt <= {W{1'b1}};
        else if (cnt != 0) cnt <= cnt - {{(W-1){1'b0}}, 1'b1};
    end
    assign out = (cnt != {W{1'b0}});
endmodule
