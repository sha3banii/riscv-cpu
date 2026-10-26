`timescale 1ns / 1ps

// Decodes decoder.sv's 4-bit alu_op plus the JAL/JALR/LUI/AUIPC flags
// into ex_alu.sv's one-hot result select and subtract flag. Used in the
// pipelined core's ID stage so EX never decodes anything (the result is
// registered into ID/EX). alu_op encodings are the same literals alu.sv
// and decoder.sv use. JAL/JALR/LUI/AUIPC override the ALU operation,
// exactly as core_pipelined's old result mux did. An unknown alu_op
// selects nothing (result 0), matching alu.sv's default.
module ex_alu_decode (
    input  logic [3:0]  alu_op_i,
    input  logic        jal_i,
    input  logic        jalr_i,
    input  logic        lui_i,
    input  logic        auipc_i,
    output logic [11:0] sel_o,
    output logic        sub_o
);

  logic alu_used;
  assign alu_used = !(jal_i || jalr_i || lui_i || auipc_i);

  always_comb begin
    sel_o = 12'b0;
    sub_o = 1'b0;
    if (jal_i || jalr_i) sel_o[9]  = 1'b1;   // pc + 4
    else if (lui_i)      sel_o[10] = 1'b1;   // imm
    else if (auipc_i)    sel_o[11] = 1'b1;   // pc + imm
    if (alu_used) begin
      case (alu_op_i)
        4'b0001: sel_o[0] = 1'b1;                    // ADD
        4'b0010: begin sel_o[0] = 1'b1; sub_o = 1'b1; end  // SUB
        4'b0011: sel_o[3] = 1'b1;                    // AND
        4'b0100: sel_o[4] = 1'b1;                    // OR
        4'b0101: sel_o[5] = 1'b1;                    // XOR
        4'b0110: sel_o[6] = 1'b1;                    // SLL
        4'b0111: sel_o[7] = 1'b1;                    // SRL
        4'b1000: sel_o[8] = 1'b1;                    // SRA
        4'b1001: begin sel_o[1] = 1'b1; sub_o = 1'b1; end  // SLT
        4'b1010: begin sel_o[2] = 1'b1; sub_o = 1'b1; end  // SLTU
        default: ;
      endcase
    end
  end

endmodule
