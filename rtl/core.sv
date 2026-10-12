`timescale 1ns / 1ps

// Wires fetch -> decode -> register read -> execute -> writeback into a
// single-cycle core: every instruction completes all five steps within
// one clock cycle, fully combinational except for the two things that
// are actually stateful — the PC register and regfile's internal
// flip-flops.
//
// Supports what decoder.sv supports: R-type/I-type ALU instructions and
// B-type branches. No jumps, loads, or stores yet.
module core #(
    parameter INIT_FILE = "progs/basic_test.hex"  // passed through to imem
) (
    input logic clk_i,
    input logic rst_ni
);

  logic [31:0] pc, pc_next;
  logic [31:0] instr;

  logic [4:0]  rs1, rs2, rd;
  logic [31:0] imm;
  logic        reg_we;
  logic        alu_src_b;
  logic [3:0]  alu_op;
  logic        branch;
  logic        branch_taken_on_zero;

  logic [31:0] rdata1, rdata2;
  logic [31:0] alu_b;
  logic [31:0] alu_result;
  logic        alu_is_zero;
  logic        branch_taken;

  // --- Fetch ---
  // The PC register is just a 32-bit d_ff, always enabled: it always
  // loads pc_next on the clock edge. There is no "hold" case yet, since
  // nothing in this core ever stalls.
  d_ff #(.WIDTH(32)) u_pc (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .we_i   (1'b1),
      .d_i    (pc_next),
      .q_o    (pc)
  );

  // branch_taken decides between the two possible next-PC sources; see
  // the comment above u_decoder for why the zero-check's sense flips
  // between the SUB-based and SLT-based branch comparisons.
  assign alu_is_zero   = (alu_result == 32'b0);
  assign branch_taken  = branch && (branch_taken_on_zero ? alu_is_zero : !alu_is_zero);
  assign pc_next       = branch_taken ? (pc + imm) : (pc + 32'd4);

  imem #(.INIT_FILE(INIT_FILE)) u_imem (
      .addr_i  (pc),
      .instr_o (instr)
  );

  // --- Decode ---
  decoder u_decoder (
      .instr_i                (instr),
      .rs1_o                  (rs1),
      .rs2_o                  (rs2),
      .rd_o                   (rd),
      .imm_o                  (imm),
      .reg_we_o               (reg_we),
      .alu_src_b_o            (alu_src_b),
      .alu_op_o               (alu_op),
      .branch_o               (branch),
      .branch_taken_on_zero_o (branch_taken_on_zero)
  );

  // --- Register read (and, at the bottom of this same cycle, writeback) ---
  // BYPASS_EN=0: read and write both belong to the SAME instruction in a
  // single-cycle core (no pipeline overlap), so there is no hazard to
  // forward around here — and forwarding would create a combinational
  // loop through alu_result whenever rd==rs1/rs2. See rtl/regfile.sv.
  regfile #(.BYPASS_EN(1'b0)) u_regfile (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .we_i     (reg_we),
      .waddr_i  (rd),
      .wdata_i  (alu_result),
      .raddr1_i (rs1),
      .rdata1_o (rdata1),
      .raddr2_i (rs2),
      .rdata2_o (rdata2)
  );

  // --- Execute ---
  // alu_src_b_o picks the ALU's b operand: rs2's register value for
  // R-type, or the decoded immediate for I-type.
  assign alu_b = alu_src_b ? imm : rdata2;

  alu u_alu (
      .a_i      (rdata1),
      .b_i      (alu_b),
      .op_i     (alu_op),
      .result_o (alu_result)
  );

  // --- Writeback ---
  // alu_result and reg_we already feed regfile's write port above
  // (wdata_i, we_i) — writeback isn't a separate step in time here, it's
  // just where this single cycle's combinational chain ends up.

endmodule
