`timescale 1ns / 1ps

// Dedicated test for stage 3e's load-use stall (core_pipelined.sv),
// specifically the two zero-gap cases tb_core_pipelined_stage2.sv
// does NOT cover: a STORE immediately consuming an immediately-
// preceding LOAD's value as its own ADDRESS (case A) or DATA (case
// B), and a JALR immediately consuming a LOAD's value as its target
// (case C) -- the exact three hazard classes behind this project's
// last several 200MHz critical-path sweeps (dmem's own WEA/byte-select
// decode for A/B, the PC register for C). tb_core_pipelined_stage2's
// own "x8 (add x5,x5, load-use hazard)" and "x2 (stall_taken:
// branch-on-load)" checks already cover the ALU and branch cases;
// this test exists because this project found real bugs specifically
// in under-tested hazard corners twice already this session and a
// store/JALR-after-load case had no coverage anywhere before this.
//
// Program (sim/progs/load_use_stall_test.hex, built from
// /home/faisal/.claude/jobs/bf0ce4c2/tmp/load_use_test/test.S, see
// that file for the exact source): loads a just-stored value then,
// with zero gap, uses it as a store's address (A), a store's data
// (B), and a JALR's target (C) in turn.
module tb_core_pipelined_load_use_stall;

  logic clk;
  logic rst_n;

  core_pipelined #(
      .INIT_FILE("progs/load_use_stall_test.hex")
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

    repeat (80) @(posedge clk);
    #1;

    check("x13 (load address 100)", DUT.u_regfile.gen_regs[13].reg_inst.q_o, 32'd100);
    check("x15 (case A: store-using-loaded-addr then read back)",
          DUT.u_regfile.gen_regs[15].reg_inst.q_o, 32'd777);
    check("x17 (load data 200)", DUT.u_regfile.gen_regs[17].reg_inst.q_o, 32'd200);
    check("x18 (case B: store-using-loaded-data then read back)",
          DUT.u_regfile.gen_regs[18].reg_inst.q_o, 32'd200);
    check("x20 (load target 0x50)", DUT.u_regfile.gen_regs[20].reg_inst.q_o, 32'h00000050);
    check("x21 (case C: jalr return addr = 0x48)", DUT.u_regfile.gen_regs[21].reg_inst.q_o, 32'h00000048);
    check("x22 (must be skipped if jalr-using-loaded-target worked, stays 0)",
          DUT.u_regfile.gen_regs[22].reg_inst.q_o, 32'd0);
    check("x23 (must land at target, confirming the jump)",
          DUT.u_regfile.gen_regs[23].reg_inst.q_o, 32'd555);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
