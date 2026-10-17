`timescale 1ns / 1ps

// Regression test for a real bug found running riscv-arch-test ELFs
// through core_pipelined.sv: a producer and consumer exactly 3
// instructions apart puts the producer's WB in the exact same cycle
// as the consumer's ID-stage regfile read. Neither the plain regfile
// read (same-cycle write-then-read misses without a bypass) nor this
// module's EX-stage/ID-stage forwarding paths cover it -- by the time
// the consumer reaches EX, the producer has already fully drained
// past WB with nothing left to forward from. Fixed by enabling
// regfile.sv's own BYPASS_EN (see core_pipelined.sv's regfile
// instantiation), not by adding more forwarding paths. First found in
// the wild as an AUIPC+JALR far-call idiom immediately followed by a
// `ret` -- see docs/design-notes.md's 2026-10-17 entry for the full
// story; sim/progs/pipeline_bypass_test.hex reproduces the identical
// timing with a plain ADD instead.
module tb_core_pipelined_bypass;

  logic clk;
  logic rst_n;

  core_pipelined #(
      .INIT_FILE("progs/pipeline_bypass_test.hex")
  ) DUT (
      .clk_i (clk),
      .rst_ni(rst_n)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  int errors = 0;
  task check(string name, logic [31:0] actual, logic [31:0] expected);
    if (actual !== expected) begin
      $display("FAIL: %s - expected %0d (0x%h), got %0d (0x%h)", name, expected, expected, actual, actual);
      errors++;
    end else begin
      $display("PASS: %s = %0d (0x%h)", name, actual, actual);
    end
  endtask

  initial begin
    rst_n = 0;
    repeat (2) @(posedge clk);
    rst_n = 1;

    repeat (30) @(posedge clk);
    #1;

    check("x1", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd77);
    check("x2", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd1);
    check("x3", DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'd2);
    check("x4 (add x1,x1, producer exactly 3 instructions back)",
          DUT.u_regfile.gen_regs[4].reg_inst.q_o, 32'd154);
    check("x5", DUT.u_regfile.gen_regs[5].reg_inst.q_o, 32'd9);
    check("x6", DUT.u_regfile.gen_regs[6].reg_inst.q_o, 32'd10);
    check("x7", DUT.u_regfile.gen_regs[7].reg_inst.q_o, 32'd11);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
