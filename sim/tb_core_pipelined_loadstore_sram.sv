`timescale 1ns / 1ps

// Pipelined counterpart to tb_core_loadstore_sram.sv: same program,
// same expected results, but through core_pipelined instead of
// core.sv -- confirms USE_SRAM_DMEM(1) (added to core_pipelined.sv
// alongside the first ASIC run for this core) actually works end to
// end, not just that the default (dmem.sv) path still passes
// regression. dmem_sram's external timing contract is identical to
// dmem.sv's (both settle exactly one cycle after the address is
// presented -- confirmed by core.sv's own tb_core_loadstore_sram.sv),
// so the pipeline's MEM stage needs no changes at all; this test is
// the confirmation that holds in practice, not just in theory.
//
// Extra cycles vs the single-cycle version (30 instead of 16): the
// 5-stage pipeline needs a few more cycles for the same instruction
// count to drain through to WB.
module tb_core_pipelined_loadstore_sram;

  logic clk;
  logic rst_n;

  core_pipelined #(.INIT_FILE("progs/loadstore_test.hex"), .USE_SRAM_DMEM(1), .LOAD_FMT_WB(1'b1)) DUT (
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
    errors = 0;
    rst_n  = 0;

    @(posedge clk); #1;
    rst_n = 1;

    repeat (30) begin
      @(posedge clk); #1;
    end

    check("x3 (LB sign-extends 0xFF)",  DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'hFFFFFFFF);
    check("x4 (LBU zero-extends 0xFF)", DUT.u_regfile.gen_regs[4].reg_inst.q_o, 32'h000000FF);
    check("x6 (LW round trip)",         DUT.u_regfile.gen_regs[6].reg_inst.q_o, 32'd1234);
    check("x7 (LH sign-extends 0xFFFF)", DUT.u_regfile.gen_regs[7].reg_inst.q_o, 32'hFFFFFFFF);
    check("x8 (LHU zero-extends 0xFFFF)", DUT.u_regfile.gen_regs[8].reg_inst.q_o, 32'h0000FFFF);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
