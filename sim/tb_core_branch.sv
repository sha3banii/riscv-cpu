`timescale 1ns / 1ps

// Runs sim/progs/branch_test.hex through the whole core, specifically to
// exercise a real backward branch (BNE) forming a loop — tb_core.sv's
// program never branches at all, so it can't tell a working taken/
// not-taken decision apart from one that's silently always "not taken".
//
// branch_test.hex:
//   ADDI x1, x0, 0      x1 = 0                      (sum)
//   ADDI x2, x0, 5      x2 = 5                       (counter)
//   ADD  x1, x1, x2     loop: x1 += x2
//   ADDI x2, x2, -1          x2 -= 1
//   BNE  x2, x0, -8          if x2 != 0, back to the ADD above
//   ADDI x3, x0, 99     x3 = 99                      (reached once, after)
//
// x1 can only end up 15 (5+4+3+2+1) if the branch was taken exactly 4
// times and correctly not-taken on the 5th check — there's no way to
// get that answer by accident if the taken/not-taken logic is wrong.
module tb_core_branch;

  logic clk;
  logic rst_n;

  core #(.INIT_FILE("progs/branch_test.hex")) DUT (
    .clk_i  (clk),
    .rst_ni (rst_n)
  );

  initial clk = 0;

  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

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
    $dumpfile("tb_core_branch.vcd");
    $dumpvars(0, tb_core_branch);

    errors = 0;
    rst_n  = 0;

    @(posedge clk); #1;
    rst_n = 1;

    // Cycles 1-2: ADDI x1,x0,0 ; ADDI x2,x0,5
    @(posedge clk); #1;
    @(posedge clk); #1;
    check("after init (x1)", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd0);
    check("after init (x2)", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd5);

    // Cycles 3-5: first loop body (ADD, ADDI, BNE) — one real iteration.
    @(posedge clk); #1;
    @(posedge clk); #1;
    @(posedge clk); #1;
    check("after iter 1 (x1)", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd5);
    check("after iter 1 (x2)", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd4);

    // Cycles 6-17: four more iterations (3 cycles each) to finish the loop.
    repeat (12) begin
      @(posedge clk); #1;
    end
    check("loop done (x1==15)", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd15);
    check("loop done (x2==0)",  DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd0);

    // Cycle 18: the sentinel after the loop — only reached once, and
    // only if the 5th BNE check correctly did NOT branch.
    @(posedge clk); #1;
    check("after loop (x3==99)", DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'd99);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
