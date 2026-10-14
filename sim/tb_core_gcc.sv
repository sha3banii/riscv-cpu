`timescale 1ns / 1ps

// Runs the ACTUAL machine code riscv64-unknown-elf-gcc -O2 -march=rv32i
// emitted for sw/examples/sum_array.c (see sim/progs/sum_array_gcc.hex)
// through the whole core — not hand-written test instructions, real
// compiler output, copied verbatim from `objdump -d`.
//
// The real compiled function expects its arguments in a0 (array
// pointer) / a1 (length), per the standard RISC-V calling convention.
// Two hand-written ADDI instructions stand in for "whatever a real
// caller would have done" to set those up, then execution just falls
// through into the unmodified compiled bytes — legitimate, since a
// real call site always sets up argument registers with its own
// instructions before transferring control, and sum_array's internal
// branches are PC-relative, so relocating the whole block by prepending
// two instructions doesn't change any of its encoded offsets.
//
// n=4 is deliberately positive, so the compiled code's "n<=0" early-out
// block (the original .L4 label, a separate couple of instructions)
// is never reached and doesn't need to be included here.
module tb_core_gcc;

  logic clk;
  logic rst_n;

  core #(.INIT_FILE("progs/sum_array_gcc.hex")) DUT (
    .clk_i  (clk),
    .rst_ni (rst_n)
  );

  initial clk = 0;

  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  int errors;

  initial begin
    $dumpfile("tb_core_gcc.vcd");
    $dumpvars(0, tb_core_gcc);

    errors = 0;

    // Preload the array {10, 20, 30, 40} directly into dmem before
    // anything runs — standing in for a loader, since nothing in this
    // project puts data into memory before the CPU starts yet.
    // DUT.gen_dmem_ff, not DUT.u_dmem directly: core.sv's dmem/dmem_sram
    // choice is a generate-if (USE_SRAM_DMEM), which adds that named
    // block to the hierarchy even on the default (dmem.sv) path.
    DUT.gen_dmem_ff.u_dmem.mem[0]  = 8'd10;  DUT.gen_dmem_ff.u_dmem.mem[1] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[2] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[3] = 8'd0;
    DUT.gen_dmem_ff.u_dmem.mem[4]  = 8'd20;  DUT.gen_dmem_ff.u_dmem.mem[5] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[6] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[7] = 8'd0;
    DUT.gen_dmem_ff.u_dmem.mem[8]  = 8'd30;  DUT.gen_dmem_ff.u_dmem.mem[9] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[10] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[11] = 8'd0;
    DUT.gen_dmem_ff.u_dmem.mem[12] = 8'd40;  DUT.gen_dmem_ff.u_dmem.mem[13] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[14] = 8'd0; DUT.gen_dmem_ff.u_dmem.mem[15] = 8'd0;

    rst_n = 0;
    @(posedge clk); #1;
    rst_n = 1;

    // 2 preamble + 5 prologue + 4 iterations * 4 + 1 ret = 24 cycles,
    // plus 1 extra cycle per loop iteration's LW (dmem's read is now
    // registered — see core.sv's load_wait): 24 + 4 = 28 cycles.
    repeat (28) begin
      @(posedge clk); #1;
    end

    if (DUT.u_regfile.gen_regs[10].reg_inst.q_o !== 32'd100) begin
      $display("FAIL: sum_array(a={10,20,30,40}, n=4) -> got=%0d (expected 100)",
                DUT.u_regfile.gen_regs[10].reg_inst.q_o);
      errors++;
    end else begin
      $display("PASS: sum_array(a={10,20,30,40}, n=4) -> got=%0d",
                DUT.u_regfile.gen_regs[10].reg_inst.q_o);
    end

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
