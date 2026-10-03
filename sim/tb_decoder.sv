`timescale 1ns / 1ps

module tb_decoder;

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

  logic [31:0] r_instr;
  logic [4:0]  w_rs1, w_rs2, w_rd;
  logic [31:0] w_imm;
  logic        w_reg_we;
  logic        w_alu_src_b;
  logic [3:0]  w_alu_op;
  int          errors;

  decoder DUT (
    .instr_i     (r_instr),
    .rs1_o       (w_rs1),
    .rs2_o       (w_rs2),
    .rd_o        (w_rd),
    .imm_o       (w_imm),
    .reg_we_o    (w_reg_we),
    .alu_src_b_o (w_alu_src_b),
    .alu_op_o    (w_alu_op)
  );

  // Purely combinational DUT: no clock, just settle and sample.
  task automatic check(
    input string       label,
    input logic [31:0] instr,
    input logic [4:0]  exp_rs1,
    input logic [4:0]  exp_rs2,
    input logic [4:0]  exp_rd,
    input logic [31:0] exp_imm,
    input logic        exp_reg_we,
    input logic        exp_alu_src_b,
    input logic [3:0]  exp_alu_op
  );
    r_instr = instr;
    #1;
    if (w_rs1 !== exp_rs1 || w_rs2 !== exp_rs2 || w_rd !== exp_rd ||
        w_imm !== exp_imm || w_reg_we !== exp_reg_we ||
        w_alu_src_b !== exp_alu_src_b || w_alu_op !== exp_alu_op) begin
      $display("FAIL: %s", label);
      $display("      got  rs1=%0d rs2=%0d rd=%0d imm=%h we=%b src_b=%b op=%b",
                w_rs1, w_rs2, w_rd, w_imm, w_reg_we, w_alu_src_b, w_alu_op);
      $display("      exp  rs1=%0d rs2=%0d rd=%0d imm=%h we=%b src_b=%b op=%b",
                exp_rs1, exp_rs2, exp_rd, exp_imm, exp_reg_we, exp_alu_src_b, exp_alu_op);
      errors++;
    end else begin
      $display("PASS: %s", label);
    end
  endtask

  initial begin
    $dumpfile("tb_decoder.vcd");
    $dumpvars(0, tb_decoder);

    errors = 0;

    // R-type: funct7 bit distinguishes ADD/SUB and SRL/SRA.
    // All encode rd=3, rs1=1, rs2=2 — add x3, x1, x2 (etc).
    //
    // imm_o is always instr_i[31:20] sign-extended, regardless of format.
    // For R-type that range is funct7++rs2, not a real immediate, so it's
    // only numerically equal to rs2 when funct7=0000000 (ADD-shaped ops);
    // SUB/SRA have funct7=0100000, which changes imm_o's expected value
    // too. The top-level wiring will never actually read imm_o here,
    // since alu_src_b_o=0 for every R-type instruction — this is just
    // confirming the decoder's output is deterministic, not meaningful.
    check("ADD  x3,x1,x2", 32'h002081B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_ADD);
    check("SUB  x3,x1,x2", 32'h402081B3, 1, 2, 3, 32'h00000402, 1, 0, ALU_SUB);
    check("SLL  x3,x1,x2", 32'h002091B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SLL);
    check("SLT  x3,x1,x2", 32'h0020A1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SLT);
    check("SLTU x3,x1,x2", 32'h0020B1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SLTU);
    check("XOR  x3,x1,x2", 32'h0020C1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_XOR);
    check("SRL  x3,x1,x2", 32'h0020D1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SRL);
    check("SRA  x3,x1,x2", 32'h4020D1B3, 1, 2, 3, 32'h00000402, 1, 0, ALU_SRA);
    check("OR   x3,x1,x2", 32'h0020E1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_OR);
    check("AND  x3,x1,x2", 32'h0020F1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_AND);

    // I-type: immediate sign extension, and alu_src_b must switch to 1.
    // rs2_o is still a real decoded field here (the assign is
    // unconditional), even though I-type instructions don't use it —
    // the top-level wiring just won't select it when alu_src_b_o=1.
    check("ADDI x3,x1,-1", 32'hFFF08193, 1, 31, 3, 32'hFFFFFFFF, 1, 1, ALU_ADD);
    check("ADDI x3,x1,5",  32'h00508193, 1, 5,  3, 32'h00000005, 1, 1, ALU_ADD);

    // Shift-immediate: funct7 bit still selects SRLI vs SRAI, and the
    // sign-extended immediate's low 5 bits still carry the right shamt.
    check("SRLI x3,x1,4",  32'h0040D193, 1, 4, 3, 32'h00000004, 1, 1, ALU_SRL);
    check("SRAI x3,x1,4",  32'h4040D193, 1, 4, 3, 32'h00000404, 1, 1, ALU_SRA);

    // Unimplemented opcode (LW): must not claim a register write. The
    // alu_src_b/alu_op defaults set at the top of the always_comb block
    // are untouched by the default case, so they stay at 0 / ALU_ADD.
    check("LW   x3,0(x1)", 32'h0000A183, 1, 0, 3, 32'h00000000, 0, 0, ALU_ADD);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
