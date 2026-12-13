`timescale 1ns/1ps
// ============================================================================
//  lsu.v  -  Load/Store Unit formatting logic
//
//  store : replicate the store data over the byte lanes and generate the byte strobes
//          SB -> 1 byte lane (addr[1:0]), SH -> half word lane (addr[1]), SW -> whole word
//  load  : pick the byte / half word out of the word read from memory and sign/zero extend
//          (LB LH LW LBU LHU).   Accesses are assumed naturally aligned.
// ============================================================================
module lsu (
    input  wire [31:0] addr,
    input  wire [2:0]  funct3,
    input  wire [31:0] store_data,
    input  wire [31:0] rdata,          // word read from data memory
    output reg  [31:0] wdata,
    output reg  [3:0]  wstrb,
    output reg  [31:0] load_value
);
    wire [1:0] ba = addr[1:0];

    always @* begin
        case (funct3[1:0])
            2'b00: begin
                wdata = {4{store_data[7:0]}};
                wstrb = 4'b0001 << ba;
            end
            2'b01: begin
                wdata = {2{store_data[15:0]}};
                wstrb = addr[1] ? 4'b1100 : 4'b0011;
            end
            default: begin
                wdata = store_data;
                wstrb = 4'b1111;
            end
        endcase
    end

    wire [7:0]  b8  = (ba == 2'd0) ? rdata[7:0]   :
                      (ba == 2'd1) ? rdata[15:8]  :
                      (ba == 2'd2) ? rdata[23:16] : rdata[31:24];
    wire [15:0] h16 = addr[1] ? rdata[31:16] : rdata[15:0];

    always @* begin
        case (funct3)
            3'b000:  load_value = {{24{b8[7]}}, b8};        // LB
            3'b001:  load_value = {{16{h16[15]}}, h16};     // LH
            3'b100:  load_value = {24'd0, b8};              // LBU
            3'b101:  load_value = {16'd0, h16};             // LHU
            default: load_value = rdata;                    // LW
        endcase
    end
endmodule
