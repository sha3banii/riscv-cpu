`timescale 1ns / 1ps

// Runs sim/progs/loadstore_test.hex through the whole core: real
// store/load round-trips through dmem, proving both the byte and
// halfword sign/zero-extension paths in core.sv (two structurally
// distinct case arms, each worth proving directly rather than assuming
// one implies the other).
//
// loadstore_test.hex:
//   ADDI x1,x0,0     x1 = 0           (base address)
//   ADDI x2,x0,-1    x2 = 0xFFFFFFFF  (all-1s source value)
//   SB   x2,0(x1)    mem[0] = 0xFF
//   LB   x3,0(x1)    x3 = sign-extend(0xFF) = 0xFFFFFFFF
//   LBU  x4,0(x1)    x4 = zero-extend(0xFF) = 0x000000FF
//   ADDI x5,x0,1234  x5 = 1234
//   SW   x5,4(x1)    mem[4..7] = 1234
//   LW   x6,4(x1)    x6 = 1234 (round trip, no extension involved)
//   SH   x2,8(x1)    mem[8..9] = 0xFFFF
//   LH   x7,8(x1)    x7 = sign-extend(0xFFFF) = 0xFFFFFFFF
//   LHU  x8,8(x1)    x8 = zero-extend(0xFFFF) = 0x0000FFFF
module tb_core_loadstore;

  logic clk;
  logic rst_n;

  core #(.INIT_FILE("progs/loadstore_test.hex")) DUT (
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
    $dumpfile("tb_core_loadstore.vcd");
    $dumpvars(0, tb_core_loadstore);

    errors = 0;
    rst_n  = 0;

    @(posedge clk); #1;
    rst_n = 1;

    // 11 instructions, but each of the 5 loads (LB/LBU/LW/LH/LHU) now
    // takes 2 cycles instead of 1 (dmem's read is registered — see
    // core.sv's load_wait): 11 + 5 = 16 cycles total.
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
