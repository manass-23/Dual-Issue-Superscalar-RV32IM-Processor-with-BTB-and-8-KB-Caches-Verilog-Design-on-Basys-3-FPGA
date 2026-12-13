`timescale 1ns/1ps
// ============================================================================
//  decoder.v  -  RV32I (+M) instruction decoder. The ID stage has two (slot 0 and slot 1).
//
//  * An unknown or unsupported encoding (illegal, CSR instruction, ...) becomes a NOP:
//    no register write, no memory access, no branch.
//  * lane_b_ok = 1: the instruction can execute in the second pipeline (ALU operations,
//    LUI, AUIPC, stores, NOP). Loads, branches, JAL/JALR, ECALL/EBREAK and MUL/DIV execute
//    only in pipeline 0. This is the issue rule of the paper (section II):
//    "Load, branch, multiply/divide and CSR access instructions are issued only through
//     the first pipeline."
// ============================================================================
`include "rv32_defs.vh"

module decoder #(
    parameter HAS_M = 1
) (
    input  wire [31:0] inst,
    output wire [4:0]  rs1,
    output wire [4:0]  rs2,
    output wire [4:0]  rd,
    output wire [2:0]  funct3,
    output reg  [31:0] imm,
    output reg  [3:0]  alu_op,
    output reg  [1:0]  a_sel,
    output reg         b_sel,        // 0: rs2   1: immediate
    output wire        uses_rs1,
    output wire        uses_rs2,
    output wire        writes_rd,    // writes a register other than x0
    output wire        is_load,
    output wire        is_store,
    output wire        is_branch,
    output wire        is_jal,
    output wire        is_jalr,
    output wire        is_system,    // ECALL / EBREAK  (halt)
    output wire        is_muldiv,
    output wire        lane_b_ok,
    output wire        illegal
);
    wire [6:0] opcode = inst[6:0];
    wire [6:0] funct7 = inst[31:25];

    assign rs1    = inst[19:15];
    assign rs2    = inst[24:20];
    assign rd     = inst[11:7];
    assign funct3 = inst[14:12];

    wire [31:0] imm_i = {{20{inst[31]}}, inst[31:20]};
    wire [31:0] imm_s = {{20{inst[31]}}, inst[31:25], inst[11:7]};
    wire [31:0] imm_b = {{19{inst[31]}}, inst[31], inst[7], inst[30:25], inst[11:8], 1'b0};
    wire [31:0] imm_u = {inst[31:12], 12'b0};
    wire [31:0] imm_j = {{11{inst[31]}}, inst[31], inst[19:12], inst[20], inst[30:21], 1'b0};

    reg legal;
    reg t_uses_rs1, t_uses_rs2, t_writes, t_load, t_store, t_branch, t_jal, t_jalr, t_system, t_muldiv, t_lane_b;

    always @* begin
        legal      = 1'b1;
        imm        = 32'd0;
        alu_op     = `ALU_ADD;
        a_sel      = `ASEL_RS1;
        b_sel      = 1'b0;
        t_uses_rs1 = 1'b0;
        t_uses_rs2 = 1'b0;
        t_writes   = 1'b0;
        t_load     = 1'b0;
        t_store    = 1'b0;
        t_branch   = 1'b0;
        t_jal      = 1'b0;
        t_jalr     = 1'b0;
        t_system   = 1'b0;
        t_muldiv   = 1'b0;
        t_lane_b   = 1'b1;

        case (opcode)
            `OPC_LUI: begin
                imm = imm_u; a_sel = `ASEL_ZERO; b_sel = 1'b1; t_writes = 1'b1;
            end
            `OPC_AUIPC: begin
                imm = imm_u; a_sel = `ASEL_PC; b_sel = 1'b1; t_writes = 1'b1;
            end
            `OPC_JAL: begin
                imm = imm_j; t_jal = 1'b1; t_writes = 1'b1; t_lane_b = 1'b0;
            end
            `OPC_JALR: begin
                imm = imm_i; t_jalr = 1'b1; t_uses_rs1 = 1'b1; t_writes = 1'b1; t_lane_b = 1'b0;
                if (funct3 != 3'b000) legal = 1'b0;
            end
            `OPC_BRANCH: begin
                imm = imm_b; t_branch = 1'b1; t_uses_rs1 = 1'b1; t_uses_rs2 = 1'b1; t_lane_b = 1'b0;
                if (funct3 == 3'b010 || funct3 == 3'b011) legal = 1'b0;
            end
            `OPC_LOAD: begin
                imm = imm_i; t_load = 1'b1; t_uses_rs1 = 1'b1; t_writes = 1'b1; t_lane_b = 1'b0;
                b_sel = 1'b1;
                if (funct3 == 3'b011 || funct3[2:1] == 2'b11) legal = 1'b0;
            end
            `OPC_STORE: begin
                imm = imm_s; t_store = 1'b1; t_uses_rs1 = 1'b1; t_uses_rs2 = 1'b1; b_sel = 1'b1;
                if (funct3[2] || funct3[1:0] == 2'b11) legal = 1'b0;
            end
            `OPC_OPIMM: begin
                imm = imm_i; b_sel = 1'b1; t_uses_rs1 = 1'b1; t_writes = 1'b1;
                case (funct3)
                    3'b000: alu_op = `ALU_ADD;
                    3'b010: alu_op = `ALU_SLT;
                    3'b011: alu_op = `ALU_SLTU;
                    3'b100: alu_op = `ALU_XOR;
                    3'b110: alu_op = `ALU_OR;
                    3'b111: alu_op = `ALU_AND;
                    3'b001: begin
                        alu_op = `ALU_SLL;
                        if (funct7 != 7'b0000000) legal = 1'b0;
                    end
                    default: begin   // 3'b101
                        if (funct7 == 7'b0000000)      alu_op = `ALU_SRL;
                        else if (funct7 == 7'b0100000) alu_op = `ALU_SRA;
                        else                           legal = 1'b0;
                    end
                endcase
            end
            `OPC_OP: begin
                t_uses_rs1 = 1'b1; t_uses_rs2 = 1'b1; t_writes = 1'b1;
                if (funct7 == 7'b0000001) begin
                    if (HAS_M != 0) begin t_muldiv = 1'b1; t_lane_b = 1'b0; end
                    else legal = 1'b0;
                end else if (funct7 == 7'b0000000) begin
                    case (funct3)
                        3'b000: alu_op = `ALU_ADD;
                        3'b001: alu_op = `ALU_SLL;
                        3'b010: alu_op = `ALU_SLT;
                        3'b011: alu_op = `ALU_SLTU;
                        3'b100: alu_op = `ALU_XOR;
                        3'b101: alu_op = `ALU_SRL;
                        3'b110: alu_op = `ALU_OR;
                        default: alu_op = `ALU_AND;
                    endcase
                end else if (funct7 == 7'b0100000) begin
                    if (funct3 == 3'b000)      alu_op = `ALU_SUB;
                    else if (funct3 == 3'b101) alu_op = `ALU_SRA;
                    else                       legal = 1'b0;
                end else begin
                    legal = 1'b0;
                end
            end
            `OPC_FENCE: begin
                // FENCE / FENCE.I: nothing to do in this memory system -> NOP
            end
            `OPC_SYSTEM: begin
                if (inst[31:21] == 11'd0 && inst[19:7] == 13'd0) begin
                    t_system = 1'b1; t_lane_b = 1'b0;      // ECALL / EBREAK
                end else begin
                    legal = 1'b0;                           // CSR instructions: not implemented (red)
                end
            end
            default: legal = 1'b0;
        endcase
    end

    assign uses_rs1  = legal & t_uses_rs1;
    assign uses_rs2  = legal & t_uses_rs2;
    assign writes_rd = legal & t_writes & (rd != 5'd0);
    assign is_load   = legal & t_load;
    assign is_store  = legal & t_store;
    assign is_branch = legal & t_branch;
    assign is_jal    = legal & t_jal;
    assign is_jalr   = legal & t_jalr;
    assign is_system = legal & t_system;
    assign is_muldiv = legal & t_muldiv;
    assign lane_b_ok = ~legal | t_lane_b;
    assign illegal   = ~legal;
endmodule
