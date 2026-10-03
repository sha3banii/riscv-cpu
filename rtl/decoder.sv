`timescale 1ns / 1ps

// Decodes R-type and I-type ALU instructions only (ADD/SUB/AND/OR/XOR/
// SLL/SRL/SRA/SLT/SLTU and their *I immediate forms). Loads, stores,
// branches, jumps, and U-type instructions are not yet implemented: any
// other opcode falls into the default case below, which holds reg_we_o
// low. That is deliberate, not an oversight — it means the core will do
// nothing (not something wrong) when it meets an instruction it doesn't
// understand yet, instead of silently writing garbage to a register.
module decoder (
    input  logic [31:0] instr_i,

    output logic [4:0]  rs1_o,
    output logic [4:0]  rs2_o,
    output logic [4:0]  rd_o,
    output logic [31:0] imm_o,

    output logic        reg_we_o,     // 1 = this instruction writes rd
    output logic        alu_src_b_o,  // 0 = ALU b operand is rs2, 1 = imm_o
    output logic [3:0]  alu_op_o      // matches rtl/alu.sv's op_i encoding
);

  // These five bit positions are fixed across every RV32I instruction
  // format, so they can be pulled out unconditionally, before we even know
  // which format this instruction is.
  logic [6:0] opcode;
  logic [2:0] funct3;
  logic       funct7_bit5;  // instr_i[30]: ADD/SUB and SRL/SRA share
                             // everything except this one bit.

  assign opcode      = instr_i[6:0];
  assign rd_o        = instr_i[11:7];
  assign funct3      = instr_i[14:12];
  assign rs1_o       = instr_i[19:15];
  assign rs2_o       = instr_i[24:20];
  assign funct7_bit5 = instr_i[30];

  // I-type immediate: sign-extend the 12-bit field at instr_i[31:20].
  // For SLLI/SRLI/SRAI this also happens to land the correct 5-bit shift
  // amount in imm_o[4:0] — alu.sv already masks shifts to b_i[4:0], so no
  // separate shift-immediate decode is needed.
  assign imm_o = {{20{instr_i[31]}}, instr_i[31:20]};

  localparam logic [6:0] OPCODE_R_TYPE = 7'b0110011;
  localparam logic [6:0] OPCODE_I_TYPE = 7'b0010011;

  // alu_op_o values, copied from rtl/alu.sv so the two files can't drift
  // silently out of sync if alu.sv's encoding ever changes.
  localparam logic [3:0] ALU_ADD  = 4'b0001;
  localparam logic [3:0] ALU_SUB  = 4'b0010;
  localparam logic [3:0] ALU_AND  = 4'b0011;
  localparam logic [3:0] ALU_OR   = 4'b0100;
  localparam logic [3:0] ALU_XOR  = 4'b0101;
  localparam logic [3:0] ALU_SLL  = 4'b0110;
  localparam logic [3:0] ALU_SRL  = 4'b0111;
  localparam logic [3:0] ALU_SRA  = 4'b1000;
  localparam logic [3:0] ALU_SLT  = 4'b1001;
  localparam logic [3:0] ALU_SLTU = 4'b1010;

  always_comb begin
    // Safe defaults for any opcode we don't recognize below.
    reg_we_o    = 1'b0;
    alu_src_b_o = 1'b0;
    alu_op_o    = ALU_ADD;

    case (opcode)
      OPCODE_R_TYPE: begin
        reg_we_o    = 1'b1;
        alu_src_b_o = 1'b0;  // ALU b operand = rs2's register value
        case (funct3)
          3'b000:  alu_op_o = funct7_bit5 ? ALU_SUB : ALU_ADD;
          3'b001:  alu_op_o = ALU_SLL;
          3'b010:  alu_op_o = ALU_SLT;
          3'b011:  alu_op_o = ALU_SLTU;
          3'b100:  alu_op_o = ALU_XOR;
          3'b101:  alu_op_o = funct7_bit5 ? ALU_SRA : ALU_SRL;
          3'b110:  alu_op_o = ALU_OR;
          3'b111:  alu_op_o = ALU_AND;
        endcase
      end

      OPCODE_I_TYPE: begin
        reg_we_o    = 1'b1;
        alu_src_b_o = 1'b1;  // ALU b operand = sign-extended immediate
        case (funct3)
          3'b000:  alu_op_o = ALU_ADD;   // ADDI — no SUBI exists
          3'b001:  alu_op_o = ALU_SLL;   // SLLI
          3'b010:  alu_op_o = ALU_SLT;   // SLTI
          3'b011:  alu_op_o = ALU_SLTU;  // SLTIU
          3'b100:  alu_op_o = ALU_XOR;   // XORI
          3'b101:  alu_op_o = funct7_bit5 ? ALU_SRA : ALU_SRL; // SRAI : SRLI
          3'b110:  alu_op_o = ALU_OR;    // ORI
          3'b111:  alu_op_o = ALU_AND;   // ANDI
        endcase
      end

      default: begin
        // Not yet implemented: loads, stores, branches, jumps, U-type.
        reg_we_o = 1'b0;
      end
    endcase
  end

endmodule
