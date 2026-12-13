// ============================================================================
//  rv32_defs.vh  -  shared constants for the dual-issue RV32IM core
//
//  Project : 32-bit dual-pipeline superscalar RISC-V processor
//            (based on Gokulan T, A. Muraleedharan, K. Varghese, Euromicro DSD 2020)
// ============================================================================
`ifndef RV32_DEFS_VH
`define RV32_DEFS_VH

// ---- major opcodes (inst[6:0]) ------------------------------------------------
`define OPC_LUI     7'b0110111
`define OPC_AUIPC   7'b0010111
`define OPC_JAL     7'b1101111
`define OPC_JALR    7'b1100111
`define OPC_BRANCH  7'b1100011
`define OPC_LOAD    7'b0000011
`define OPC_STORE   7'b0100011
`define OPC_OPIMM   7'b0010011
`define OPC_OP      7'b0110011
`define OPC_FENCE   7'b0001111
`define OPC_SYSTEM  7'b1110011

// ---- ALU operations (4 bit) ----------------------------------------------------
`define ALU_ADD     4'd0
`define ALU_SUB     4'd1
`define ALU_SLL     4'd2
`define ALU_SLT     4'd3
`define ALU_SLTU    4'd4
`define ALU_XOR     4'd5
`define ALU_SRL     4'd6
`define ALU_SRA     4'd7
`define ALU_OR      4'd8
`define ALU_AND     4'd9

// ---- ALU operand-A select --------------------------------------------------------
`define ASEL_RS1    2'd0      // register rs1
`define ASEL_PC     2'd1      // program counter (AUIPC)
`define ASEL_ZERO   2'd2      // constant 0      (LUI)

// ---- misc ------------------------------------------------------------------------
`define NOP_INST    32'h00000013      // addi x0,x0,0

`endif
