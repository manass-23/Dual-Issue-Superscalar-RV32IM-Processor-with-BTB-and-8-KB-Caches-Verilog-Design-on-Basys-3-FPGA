`timescale 1ns/1ps
// ============================================================================
//  bpu.v  -  dynamic Branch Prediction Unit (paper section III-E)
//            Branch Target Buffer (BTB) + 2-bit saturating counters
//
//  * Direct mapped, 2^IDX_W entries, full tag (PC[31:IDX_W+2]). There are no false hits.
//  * Each entry: valid, tag, target[31:2], 2-bit counter
//        00 strongly not taken, 01 weakly not taken, 10 weakly taken, 11 strongly taken
//  * TWO lookup ports: the IF stage fetches two instructions (PC and PC+4) per cycle,
//    so both instructions get a prediction in the same cycle.
//    Paper link: the paper uses a "BPU issuing unit" that sends either the IF PC or the PC
//    of the held instruction to a single-port BPU. Here both fetched instructions get a
//    prediction in IF, and the prediction travels with the instruction (also through the
//    hold register). The result is the same, without the extra multiplexer.
//  * ONE update port. The branch unit drives it when a branch / jump is resolved in EX:
//        hit  : counter +1 (taken) or -1 (not taken); a taken branch also refreshes the target
//        miss : a taken branch/jump allocates the entry (branch: counter 10, jump: 11);
//               a not-taken branch is not allocated ("not taken" is the default prediction)
//  The predictor only changes performance. The branch unit always detects and repairs a
//  wrong prediction in EX (branch_unit + flush_unit), so correctness never depends on it.
// ============================================================================
module bpu #(
    parameter IDX_W = 4
) (
    input  wire        clk,
    input  wire        rst,
    // lookup ports
    input  wire [31:0] pc0,
    input  wire [31:0] pc1,
    output wire        pred_taken0,
    output wire [31:0] pred_target0,
    output wire        pred_taken1,
    output wire [31:0] pred_target1,
    // update port
    input  wire        upd_en,
    input  wire [31:0] upd_pc,
    input  wire        upd_taken,
    input  wire [31:0] upd_target,
    input  wire        upd_uncond
);
    localparam N     = 1 << IDX_W;
    localparam TAG_W = 30 - IDX_W;

    reg              v_arr   [0:N-1];
    reg [TAG_W-1:0]  tag_arr [0:N-1];
    reg [29:0]       tgt_arr [0:N-1];
    reg [1:0]        ctr_arr [0:N-1];
    integer k;

    // ---- lookups ------------------------------------------------------------------
    wire [IDX_W-1:0] i0 = pc0[IDX_W+1:2];
    wire [IDX_W-1:0] i1 = pc1[IDX_W+1:2];
    wire [TAG_W-1:0] t0 = pc0[31:IDX_W+2];
    wire [TAG_W-1:0] t1 = pc1[31:IDX_W+2];

    wire hit0 = v_arr[i0] & (tag_arr[i0] == t0);
    wire hit1 = v_arr[i1] & (tag_arr[i1] == t1);

    assign pred_taken0  = hit0 & ctr_arr[i0][1];
    assign pred_target0 = {tgt_arr[i0], 2'b00};
    assign pred_taken1  = hit1 & ctr_arr[i1][1];
    assign pred_target1 = {tgt_arr[i1], 2'b00};

    // ---- update -------------------------------------------------------------------
    wire [IDX_W-1:0] ui   = upd_pc[IDX_W+1:2];
    wire [TAG_W-1:0] ut   = upd_pc[31:IDX_W+2];
    wire             uhit = v_arr[ui] & (tag_arr[ui] == ut);
    wire [1:0]       uctr = ctr_arr[ui];

    always @(posedge clk) begin
        if (rst) begin
            for (k = 0; k < N; k = k + 1) begin
                v_arr[k]   <= 1'b0;
                tag_arr[k] <= {TAG_W{1'b0}};
                tgt_arr[k] <= 30'd0;
                ctr_arr[k] <= 2'b00;
            end
        end else if (upd_en) begin
            if (uhit) begin
                if (upd_taken) begin
                    ctr_arr[ui] <= (uctr == 2'b11) ? 2'b11 : (uctr + 2'b01);
                    tgt_arr[ui] <= upd_target[31:2];
                end else begin
                    ctr_arr[ui] <= (uctr == 2'b00) ? 2'b00 : (uctr - 2'b01);
                end
            end else if (upd_taken) begin
                v_arr[ui]   <= 1'b1;
                tag_arr[ui] <= ut;
                tgt_arr[ui] <= upd_target[31:2];
                ctr_arr[ui] <= upd_uncond ? 2'b11 : 2'b10;
            end
        end
    end
endmodule
