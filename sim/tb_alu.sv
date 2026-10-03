`timescale 1ns / 1ps

module tb_alu;

  // Mirrors the op_i encoding in rtl/alu.sv, so the test cases below read
  // by name instead of by magic 4-bit literal.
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

  logic [31:0] r_a, r_b;
  logic [3:0]  r_op;
  logic [31:0] w_result;
  int          errors;

  alu DUT (
    .a_i      (r_a),
    .b_i      (r_b),
    .op_i     (r_op),
    .result_o (w_result)
  );

  // Purely combinational DUT: no clock, just settle and sample.
  task automatic check(
    input string       label,
    input logic [31:0] a,
    input logic [31:0] b,
    input logic [3:0]  op,
    input logic [31:0] expected
  );
    r_a  = a;
    r_b  = b;
    r_op = op;
    #1;
    if (w_result !== expected) begin
      $display("FAIL: %s -> result=%h (expected %h)", label, w_result, expected);
      errors++;
    end else begin
      $display("PASS: %s -> result=%h", label, w_result);
    end
  endtask

  initial begin
    $dumpfile("tb_alu.vcd");
    $dumpvars(0, tb_alu);

    errors = 0;

    // ADD / SUB, including wraparound (no overflow exception in RV32I).
    check("ADD 5+7",             32'd5, 32'd7, ALU_ADD, 32'd12);
    check("ADD wraps",           32'hFFFFFFFF, 32'd1, ALU_ADD, 32'd0);
    check("SUB 10-3",            32'd10, 32'd3, ALU_SUB, 32'd7);
    check("SUB wraps (0-1)",     32'd0, 32'd1, ALU_SUB, 32'hFFFFFFFF);

    // Bitwise ops.
    check("AND disjoint->0",     32'hF0F0F0F0, 32'h0F0F0F0F, ALU_AND, 32'd0);
    check("OR disjoint->all1",   32'hF0F0F0F0, 32'h0F0F0F0F, ALU_OR,  32'hFFFFFFFF);
    check("XOR self->0",         32'hFFFFFFFF, 32'hFFFFFFFF, ALU_XOR, 32'd0);

    // Shifts: amount of 0, amount of 31, and ignoring bits above b_i[4:0].
    check("SLL by 0",            32'h12345678, 32'd0, ALU_SLL, 32'h12345678);
    check("SLL 1<<31",           32'd1, 32'd31, ALU_SLL, 32'h80000000);
    check("SLL masks shamt",     32'd1, 32'd36, ALU_SLL, 32'd1 << 4); // 36 & 5'b11111 = 4
    check("SRL by 0",            32'h12345678, 32'd0, ALU_SRL, 32'h12345678);
    check("SRL 0x80000000>>31",  32'h80000000, 32'd31, ALU_SRL, 32'd1);

    // SRA: sign must extend for negative input, behave like SRL for positive.
    check("SRA -8>>>1",          32'hFFFFFFF8, 32'd1, ALU_SRA, 32'hFFFFFFFC);
    check("SRA most-neg>>>31",   32'h80000000, 32'd31, ALU_SRA, 32'hFFFFFFFF);
    check("SRA positive>>>1",    32'h7FFFFFFF, 32'd1, ALU_SRA, 32'h3FFFFFFF);

    // SLT (signed) vs SLTU (unsigned) must disagree on negative operands.
    check("SLT -1<1 true",       32'hFFFFFFFF, 32'd1, ALU_SLT, 32'd1);
    check("SLT 1<-1 false",      32'd1, 32'hFFFFFFFF, ALU_SLT, 32'd0);
    check("SLT equal->0",        32'd5, 32'd5, ALU_SLT, 32'd0);
    check("SLTU -1<1 false",     32'hFFFFFFFF, 32'd1, ALU_SLTU, 32'd0);
    check("SLTU 1<0xFFFFFFFF",   32'd1, 32'hFFFFFFFF, ALU_SLTU, 32'd1);
    check("SLTU equal->0",       32'd5, 32'd5, ALU_SLTU, 32'd0);

    // Undefined op code must not latch garbage.
    check("undefined op->0",     32'd1, 32'd4, 4'b1111, 32'd0);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
