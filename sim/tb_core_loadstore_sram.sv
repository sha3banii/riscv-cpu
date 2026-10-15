`timescale 1ns / 1ps

// Same program as tb_core_loadstore.sv, same expected results -- but
// instantiates core with USE_SRAM_DMEM(1), so this is the whole CPU
// actually running against the real sky130 SRAM macro model, not just
// dmem_sram.sv in isolation (tb_dmem_sram.sv) or the default dmem.sv
// path (every other tb_core_*.sv). Closes the gap: wiring the
// parameter into core.sv and re-passing the existing regression on the
// DEFAULT path (done already) proves the default path didn't break;
// it says nothing about whether the SRAM path actually works end to
// end. This does.
//
// loadstore_test.hex's addresses (0, 4, 8) are all naturally aligned,
// so dmem_sram's one real constraint (no misaligned halfword/word
// access) isn't exercised here -- nothing in this core generates a
// misaligned access anyway (see dmem_sram.sv's header).
module tb_core_loadstore_sram;

  logic clk;
  logic rst_n;

  core #(.INIT_FILE("progs/loadstore_test.hex"), .USE_SRAM_DMEM(1)) DUT (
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
    $dumpfile("tb_core_loadstore_sram.vcd");
    $dumpvars(0, tb_core_loadstore_sram);

    errors = 0;
    rst_n  = 0;

    @(posedge clk); #1;
    rst_n = 1;

    // Same 16-cycle count as tb_core_loadstore.sv: dmem_sram's load
    // latency is the same one-extra-cycle contract as dmem.sv (both
    // settle by the next posedge after the address is presented), so
    // core.sv's load_wait logic needs no changes and the timing is
    // identical.
    repeat (16) begin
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
