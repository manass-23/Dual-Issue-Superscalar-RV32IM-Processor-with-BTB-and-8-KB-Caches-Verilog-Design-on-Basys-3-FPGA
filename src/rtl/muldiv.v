`timescale 1ns/1ps
// ============================================================================
//  muldiv.v  -  RV32M multiply / divide unit (optional: HAS_M = 1), pipeline 0 only
//
//  MUL, MULH, MULHSU, MULHU : combinational 33x33 signed multiplier (one cycle, no stall)
//  DIV, DIVU, REM, REMU     : 32-step restoring divider, the pipeline is frozen while it runs
//                             (the paper: "IF and ID stages are stalled when multiply/divide
//                              instructions enter the execution stage")
//  Corner cases follow the RISC-V spec: x/0 = all ones, x%0 = x, (-2^31)/(-1) = -2^31, rem 0.
// ============================================================================
module muldiv (
    input  wire        clk,
    input  wire        rst,
    input  wire        adv,         // pipeline advance (needed to leave the DONE state)
    input  wire        valid,       // an M-extension instruction is in EX
    input  wire [2:0]  funct3,
    input  wire [31:0] a,
    input  wire [31:0] b,
    output wire        busy,        // 1 = result not ready -> freeze the pipeline
    output wire [31:0] result
);
    wire is_div = funct3[2];

    // -------------------------------------------------------------- multiplier
    wire a_sgn = ~(funct3[1] & funct3[0]);      // MUL/MULH/MULHSU : rs1 signed
    wire b_sgn = ~funct3[1];                    // MUL/MULH        : rs2 signed
    wire signed [32:0] ma = {a_sgn & a[31], a};
    wire signed [32:0] mb = {b_sgn & b[31], b};
    wire signed [65:0] prod = ma * mb;
    wire [31:0] mul_result = (funct3 == 3'b000) ? prod[31:0] : prod[63:32];

    // ----------------------------------------------------------------- divider
    localparam S_IDLE = 2'd0, S_RUN = 2'd1, S_DONE = 2'd2;
    reg [1:0]  state;
    reg [5:0]  cnt;
    reg [31:0] q, r, d;
    reg        q_neg, r_neg;

    wire        div_signed = ~funct3[0];                 // DIV/REM signed, DIVU/REMU unsigned
    wire        a_neg  = div_signed & a[31];
    wire        b_neg  = div_signed & b[31];
    wire [31:0] a_mag  = a_neg ? (~a + 32'd1) : a;
    wire [31:0] b_mag  = b_neg ? (~b + 32'd1) : b;

    wire [32:0] shifted = {r, q[31]};
    wire        ge      = (shifted >= {1'b0, d});
    wire [31:0] r_next  = ge ? (shifted[31:0] - d) : shifted[31:0];
    wire [31:0] q_next  = {q[30:0], ge};

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;
            cnt   <= 6'd0;
            q     <= 32'd0;
            r     <= 32'd0;
            d     <= 32'd0;
            q_neg <= 1'b0;
            r_neg <= 1'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (valid & is_div) begin
                        q     <= a_mag;
                        r     <= 32'd0;
                        d     <= b_mag;
                        cnt   <= 6'd32;
                        q_neg <= (a_neg ^ b_neg) & (b != 32'd0);
                        r_neg <= a_neg;
                        state <= S_RUN;
                    end
                end
                S_RUN: begin
                    q   <= q_next;
                    r   <= r_next;
                    cnt <= cnt - 6'd1;
                    if (cnt == 6'd1) state <= S_DONE;
                end
                default: begin   // S_DONE
                    if (adv) state <= S_IDLE;
                end
            endcase
        end
    end

    wire [31:0] q_res = q_neg ? (~q + 32'd1) : q;
    wire [31:0] r_res = r_neg ? (~r + 32'd1) : r;
    wire [31:0] div_result = funct3[1] ? r_res : q_res;   // REM/REMU have funct3[1] = 1

    assign result = is_div ? div_result : mul_result;
    assign busy   = valid & is_div & (state != S_DONE);
endmodule
