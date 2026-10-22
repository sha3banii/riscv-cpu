`timescale 1ns / 1ps

// Runs CoreMark (sw/coremark/, ported per that directory's own files)
// through the single-cycle core.sv. Same runtime-plusargs-free,
// fixed-path loading as the hazard testbenches (not a sweep -- there's
// only one program here), watching sw/coremark/core_portme.c's own
// halt convention (COREMARK_REPORT_BASE/COREMARK_HALT_ADDR) rather
// than riscv-arch-test's RVMODEL one -- this is a separate,
// standalone build, not an ACT4 test.
//
// CoreMark/MHz = iterations * 1e6 / cycles (see core_portme.h's own
// header for why this doesn't need an assumed clock frequency at
// all -- the Hz terms cancel out algebraically). cycles here is
// measured the same way every riscv-arch-test run already was:
// externally, from reset to the halt write, not from anything
// CoreMark's own (meaningless, un-timed) internal clock reports.
module tb_coremark;

  localparam int IMEM_WORDS = 'h10000;
  localparam int DMEM_BYTES = 'h10000;
  localparam int REPORT_INDEX = 'hFFC0;
  localparam int HALT_INDEX   = 'hFFF8;
  localparam logic [31:0] HALT_MAGIC = 32'hC001C0DE;

  logic clk;
  logic rst_n;

  core #(
      .INIT_FILE       ("../sw/coremark/coremark.imem.hex"),
      .IMEM_DEPTH_WORDS(IMEM_WORDS),
      .DMEM_DEPTH_BYTES(DMEM_BYTES)
  ) DUT (
      .clk_i (clk),
      .rst_ni(rst_n)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  // dmem.sv's mem[] is word-indexed (2026-10-18, see its own header) --
  // HALT_INDEX/REPORT_INDEX are byte addresses matching
  // core_portme.c's own COREMARK_HALT_ADDR/COREMARK_REPORT_BASE, both
  // word-aligned, so /4 gives the word index directly.
  logic [31:0] halt_word;
  assign halt_word = DUT.gen_dmem_ff.u_dmem.mem[HALT_INDEX/4];

  function automatic logic [31:0] report_word(int idx);
    report_word = DUT.gen_dmem_ff.u_dmem.mem[REPORT_INDEX/4 + idx];
  endfunction

  int cycles;
  localparam int MAX_CYCLES = 2_000_000;

  // IPC tracking: retired_o is core.sv's own debug port (true whenever
  // reg_we_o fires, an approximation -- see core.sv's header -- but the
  // same proxy on both cores, so the single-cycle/pipelined COMPARISON
  // it supports is apples to apples even if the absolute count isn't a
  // precise architectural instruction count).
  longint retired_count;
  /* verilator lint_off BLKSEQ */
  always @(posedge clk) if (rst_n && DUT.retired_o) retired_count++;
  /* verilator lint_on BLKSEQ */

  initial begin
    // dmem.sv (unlike imem.sv) has no INIT_FILE parameter of its own --
    // it starts empty, meant to be populated by the program's own
    // stores at runtime. CoreMark's .rodata (jump tables, string
    // literals) and .data (initialized globals) need their real
    // content present from the very first cycle, same as any C
    // program -- there's no startup routine here copying flash to RAM.
    // Found this the hard way: a jump-table dispatch read back 0
    // instead of a real code address, jumping to address 0 and
    // silently restarting the whole program from _start, because this
    // load was simply never done.
    $readmemh("../sw/coremark/coremark.dmem.hex", DUT.gen_dmem_ff.u_dmem.mem);

    rst_n = 0;
    @(posedge clk); #1;
    rst_n = 1;

    cycles = 0;
    while (halt_word !== HALT_MAGIC && cycles < MAX_CYCLES) begin
      @(posedge clk); #1;
      cycles++;
    end

    if (halt_word === HALT_MAGIC) begin
      automatic int iterations = report_word(4);
      automatic int err        = report_word(5);
      $display("CoreMark halted at cycle %0d", cycles);
      $display("  crc=0x%04h crclist=0x%04h crcmatrix=0x%04h crcstate=0x%04h",
                report_word(0), report_word(1), report_word(2), report_word(3));
      $display("  iterations=%0d err=%0d", iterations, err);
      if (err == 0) begin
        $display("ALL TESTS PASSED (CRCs match CoreMark's own known-good reference)");
      end else begin
        $display("%0d TEST(S) FAILED (CRC mismatch against known-good reference)", err);
      end
      $display("CoreMark/MHz = %0f", (iterations * 1_000_000.0) / cycles);
      $display("retired=%0d IPC=%0f", retired_count, real'(retired_count) / real'(cycles));
    end else begin
      $display("TIMEOUT: CoreMark did not halt within %0d cycles", MAX_CYCLES);
      $display("1 TEST(S) FAILED");
    end

    $finish;
  end

endmodule
