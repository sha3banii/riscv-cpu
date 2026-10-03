`timescale 1ns / 1ps

// Runs sim/progs/basic_test.hex (imem's default program) through the
// whole core and checks the architectural result: final register
// values. This is deliberately NOT checking internal signals at each
// cycle — it's asking "after running this program, are the answers
// right?", the same question a real program's correctness depends on.
//
// basic_test.hex:
//   ADDI x1, x0, 5     x1 = 5
//   ADDI x2, x0, 3      x2 = 3
//   ADD  x3, x1, x2     x3 = 8
//   SUB  x4, x1, x2     x4 = 2
//
// One instruction completes per clock edge (single-cycle core), so all
// four results are committed after 4 edges past reset release.
module tb_core;

  logic clk;
  logic rst_n;

  core DUT (
    .clk_i  (clk),
    .rst_ni (rst_n)
  );

  initial clk = 0;

  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  // Reaches into regfile's own internal flip-flops directly, bypassing
  // its read ports entirely — the same hierarchical path explained when
  // regfile.sv was built: DUT -> u_regfile -> gen_regs[N] -> reg_inst.
  // N has to be a literal here, not a variable: the generate loop creates
  // 32 separate, statically-elaborated instances (gen_regs[0], [1], ...),
  // not a runtime-indexable array, so this can't be wrapped in a
  // function taking a register number as an argument.
  task automatic check(string label, logic [31:0] got, logic [31:0] expected);
    if (got !== expected) begin
      $display("FAIL: %s -> got=%h (expected %h)", label, got, expected);
      errors++;
    end else begin
      $display("PASS: %s -> got=%h", label, got);
    end
  endtask

  int errors;

  initial begin
    $dumpfile("tb_core.vcd");
    $dumpvars(0, tb_core);

    errors = 0;
    rst_n  = 0;

    // Synchronous reset: hold it across one edge so PC and every
    // register actually clear before the program starts.
    @(posedge clk); #1;
    rst_n = 1;

    // Instruction 1: ADDI x1, x0, 5
    @(posedge clk); #1;
    check("after ADDI x1,x0,5 (x1)", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd5);

    // Instruction 2: ADDI x2, x0, 3
    @(posedge clk); #1;
    check("after ADDI x2,x0,3 (x2)", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd3);

    // Instruction 3: ADD x3, x1, x2
    @(posedge clk); #1;
    check("after ADD x3,x1,x2 (x3)", DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'd8);

    // Instruction 4: SUB x4, x1, x2
    @(posedge clk); #1;
    check("after SUB x4,x1,x2 (x4)", DUT.u_regfile.gen_regs[4].reg_inst.q_o, 32'd2);

    // x1 and x2 must still hold their values — nothing should have
    // clobbered them while x3/x4 were being computed.
    check("x1 unchanged", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd5);
    check("x2 unchanged", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd3);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
