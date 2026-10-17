`timescale 1ns / 1ps

// Runs sim/progs/lui_auipc_test.hex through the whole core: proves
// LUI/AUIPC work end to end (core.sv's pc_plus_imm wire and the
// extended wdata_i writeback mux), not just decoder.sv's own outputs
// in isolation (already covered by tb_decoder.sv).
//
// lui_auipc_test.hex:
//   LUI   x1,0x12345    x1 = 0x12345000
//   ADDI  x1,x1,0x678   x1 = 0x12345678 -- the classic LUI+ADDI
//                        pair real compilers use to build any 32-bit
//                        constant one half at a time; this is exactly
//                        why LUI matters, not just an isolated check.
//   AUIPC x2,0          x2 = pc(8)  + 0      = 8
//   AUIPC x3,0x1        x3 = pc(12) + 0x1000 = 0x100C
module tb_core_lui_auipc;

  logic clk;
  logic rst_n;

  core #(.INIT_FILE("progs/lui_auipc_test.hex")) DUT (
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
    $dumpfile("tb_core_lui_auipc.vcd");
    $dumpvars(0, tb_core_lui_auipc);

    errors = 0;
    rst_n  = 0;

    @(posedge clk); #1;
    rst_n = 1;

    // 4 instructions, none of them loads -- no stall, 4 cycles.
    repeat (4) begin
      @(posedge clk); #1;
    end

    check("x1 (LUI+ADDI builds 0x12345678)", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'h12345678);
    check("x2 (AUIPC x2,0 at pc=8)",          DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd8);
    check("x3 (AUIPC x3,0x1 at pc=12)",       DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'h0000100C);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
