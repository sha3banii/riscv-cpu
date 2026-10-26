`timescale 1ns / 1ps

// Directed test for within-word misaligned loads/stores and for the
// "crosses a word boundary -> not performed / reads 0" rule, run against
// either data memory: USE_SRAM=0 is dmem.sv (the flip-flop model that
// riscv-arch-test verifies), USE_SRAM=1 is dmem_sram.sv (the real ASIC
// memory wrapper). arch-test can't cover the SRAM variant -- its memory
// layout needs far more than the macro's 1KB -- so this is the check
// that both variants implement the same semantics. Expected values
// follow dmem.sv's documented behavior (see its header). Program:
// sim/progs/misalign_within_word_test.hex (assembly source reproduced
// in docs/design-notes.md's 2026-10-25 entry).
//
// Flip-flop memory:  make run TB=tb_core_pipelined_misalign
// SRAM macro memory (needs the macro's behavioral model):
//   verilator --binary --timing -Wall -Wno-DECLFILENAME -Wno-PINMISSING \
//     -Wno-BLKSEQ -GUSE_SRAM=1 -I../rtl ../rtl/*.sv \
//     ../asic/dmem_sram/macro/sky130_sram_1kbyte_1rw1r_32x256_8.v \
//     tb_core_pipelined_misalign.sv --top-module tb_core_pipelined_misalign
//   ./obj_dir/Vtb_core_pipelined_misalign
module tb_core_pipelined_misalign #(
    parameter int USE_SRAM = 0
);

  logic clk;
  logic rst_n;

  core_pipelined #(
      .INIT_FILE     ("progs/misalign_within_word_test.hex"),
      .USE_SRAM_DMEM (USE_SRAM != 0)
  ) DUT (
      .clk_i  (clk),
      .rst_ni (rst_n)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  int errors;
  task automatic check(string label, int r, logic [31:0] got, logic [31:0] expected);
    if (got !== expected) begin
      $display("FAIL: x%0d %s -> got=%h (expected %h)", r, label, got, expected);
      errors++;
    end else begin
      $display("PASS: x%0d %s -> %h", r, label, got);
    end
  endtask

  initial begin
    errors = 0;
    rst_n  = 0;
    repeat (2) @(posedge clk);
    rst_n = 1;
    repeat (120) @(posedge clk);
    #1;
    $display("memory: %s", (USE_SRAM != 0) ? "dmem_sram.sv (ASIC SRAM macro)" : "dmem.sv (flip-flop model)");
    check("lhu  @+1 within word", 3, DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'h0000_2233);
    check("lh   @+1 within word", 4, DUT.u_regfile.gen_regs[4].reg_inst.q_o, 32'h0000_2233);
    check("lbu  @+3", 5, DUT.u_regfile.gen_regs[5].reg_inst.q_o, 32'h0000_0011);
    check("sh @+1 then lw", 7, DUT.u_regfile.gen_regs[7].reg_inst.q_o, 32'h11AA_BB44);
    check("sh @+3 (crossing) not performed", 9, DUT.u_regfile.gen_regs[9].reg_inst.q_o, 32'h11AA_BB44);
    check("next word untouched", 10, DUT.u_regfile.gen_regs[10].reg_inst.q_o, 32'h0000_0000);
    check("lhu @+3 (crossing) reads 0", 11, DUT.u_regfile.gen_regs[11].reg_inst.q_o, 32'h0000_0000);
    check("sw @+2 (crossing) not performed", 13, DUT.u_regfile.gen_regs[13].reg_inst.q_o, 32'h11AA_BB44);
    check("lw @+2 (crossing) reads 0", 14, DUT.u_regfile.gen_regs[14].reg_inst.q_o, 32'h0000_0000);
    check("lh @+1 sign-extends", 16, DUT.u_regfile.gen_regs[16].reg_inst.q_o, 32'hFFFF_8001);
    check("sh @+1 negative then lw", 17, DUT.u_regfile.gen_regs[17].reg_inst.q_o, 32'h1180_0144);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
