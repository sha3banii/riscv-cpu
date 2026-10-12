`timescale 1ns / 1ps

// Runs sim/progs/jump_test.hex through the whole core, exercising both
// JAL and JALR together as a real call/return sequence — the same
// pattern a compiler generates for a function call.
//
// jump_test.hex (addresses in bytes):
//   0:  JAL  x1, +8       call "func" at address 8; x1 = return addr = 4
//   4:  ADDI x3, x0, 99   only reached by actually returning here
//   8:  ADDI x2, x0, 42   inside "func"
//   12: JALR x0, 1(x1)    return: target = (x1+1) & ~1 = (4+1) & ~1 = 4
//
// That JALR deliberately uses an odd immediate (1) added to an even
// register value (4): the raw sum is 5 (odd), so landing on address 4
// correctly only happens if bit 0 is actually being cleared, not just
// coincidentally already 0.
module tb_core_jump;

  logic clk;
  logic rst_n;

  core #(.INIT_FILE("progs/jump_test.hex")) DUT (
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
    $dumpfile("tb_core_jump.vcd");
    $dumpvars(0, tb_core_jump);

    errors = 0;
    rst_n  = 0;

    @(posedge clk); #1;
    rst_n = 1;

    // Cycle 1: JAL x1,+8 — must both jump to address 8 AND save pc+4 (4)
    // into x1, not some leftover ALU value.
    @(posedge clk); #1;
    check("after JAL (x1 == return addr)", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd4);

    // Cycle 2: ADDI x2,x0,42 at address 8 (inside "func").
    @(posedge clk); #1;
    check("inside func (x2)", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd42);

    // Cycle 3: JALR x0,1(x1) — computes (4+1)&~1 = 4 as the next PC.
    // x0's write is discarded regardless of what reg_we_o says.
    @(posedge clk); #1;

    // Cycle 4: only reaches ADDI x3,x0,99 at address 4 if the JALR
    // target was correctly cleared to an even address.
    @(posedge clk); #1;
    check("returned correctly (x3)", DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'd99);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
