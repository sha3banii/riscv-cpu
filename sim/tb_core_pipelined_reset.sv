`timescale 1ns / 1ps

// Checks that the first instruction after reset executes exactly once
// and that no stale ID-stage copy of it can redirect fetch (2026-11-07:
// the default configuration used to execute instruction 0 twice, see
// core_pipelined.sv's id_stale). Observes the writeback stream rather
// than peeking at register storage, so it works in every configuration
// (-GFPGA_CFG=1 has a distributed-RAM register file).
//   A (reset_first_insn_a.hex): addi x1,x1,1 ; addi x1,x1,1 ; loop
//       -> x1 written exactly twice, values 1 then 2.
//   B (reset_first_insn_b.hex): jal x0,+8 ; addi x1,x1,100 ; addi x2,x2,1 ; loop
//       -> x1 never written; x2 written exactly once, with 1.
module tb_core_pipelined_reset #(
    parameter int FPGA_CFG = 0,
    // 1: load formatting in WB (core LOAD_FMT_WB), the ASIC SRAM read fix.
    parameter int    LOAD_FMT_WB = 0);

  logic clk, rst_n;
  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  logic rst_a, rst_b;
  core_pipelined #(
      .INIT_FILE   ("progs/reset_first_insn_a.hex"),
      .FAST_ADDERS (FPGA_CFG == 0), .DUP_CRITICAL(FPGA_CFG == 0),
      .LUTRAM_RF   (FPGA_CFG != 0), .IMEM_REG_OUT(FPGA_CFG != 0),
      .LOAD_FMT_WB     (LOAD_FMT_WB != 0)
  ) DUT_A (.clk_i(clk), .rst_ni(rst_a));
  core_pipelined #(
      .INIT_FILE   ("progs/reset_first_insn_b.hex"),
      .FAST_ADDERS (FPGA_CFG == 0), .DUP_CRITICAL(FPGA_CFG == 0),
      .LUTRAM_RF   (FPGA_CFG != 0), .IMEM_REG_OUT(FPGA_CFG != 0),
      .LOAD_FMT_WB     (LOAD_FMT_WB != 0)
  ) DUT_B (.clk_i(clk), .rst_ni(rst_b));
  assign rst_a = rst_n;
  assign rst_b = rst_n;

  int a_x1_writes = 0, b_x1_writes = 0, b_x2_writes = 0;
  logic [31:0] a_x1_vals [2];
  logic [31:0] b_x2_val;
  always @(posedge clk) if (rst_n) begin
    if (DUT_A.reg_we_wb && DUT_A.rd_wb == 5'd1) begin
      if (a_x1_writes < 2) a_x1_vals[a_x1_writes] <= DUT_A.wdata_wb;
      a_x1_writes <= a_x1_writes + 1;
    end
    if (DUT_B.reg_we_wb && DUT_B.rd_wb == 5'd1) b_x1_writes <= b_x1_writes + 1;
    if (DUT_B.reg_we_wb && DUT_B.rd_wb == 5'd2) begin
      b_x2_val    <= DUT_B.wdata_wb;
      b_x2_writes <= b_x2_writes + 1;
    end
  end

  int errors = 0;
  task automatic check(string name, logic [31:0] actual, logic [31:0] expected);
    if (actual !== expected) begin
      $display("FAIL: %s - expected %0d, got %0d", name, expected, actual);
      errors++;
    end else $display("PASS: %s = %0d", name, actual);
  endtask

  initial begin
    rst_n = 0;
    repeat (3) @(posedge clk);
    rst_n = 1;
    repeat (40) @(posedge clk);
    #1;
    check("A: writes to x1", 32'(a_x1_writes), 32'd2);
    check("A: first x1 value", a_x1_vals[0], 32'd1);
    check("A: second x1 value", a_x1_vals[1], 32'd2);
    check("B: writes to x1 (skipped instruction)", 32'(b_x1_writes), 32'd0);
    check("B: writes to x2", 32'(b_x2_writes), 32'd1);
    check("B: x2 value", b_x2_val, 32'd1);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
