`timescale 1ns / 1ps

// Pipelined-core counterpart to tb_riscv_arch_test.sv: runs the same
// riscv-arch-test ELFs (converted to hex via elf_to_hex.py) through
// core_pipelined.sv instead of the single-cycle core.sv, as the first
// real correctness check this pipeline has had against anything
// besides its own two hand-written hazard test programs. Same runtime-
// plusargs mechanism as the single-cycle version, adjusted for
// core_pipelined's different hierarchy: no gen_dmem_ff wrapper (dmem
// is instantiated directly as u_dmem), and no retired/load
// instrumentation (core_pipelined has no load_stall/load_wait --
// those belonged to the single-cycle core's stall mechanism, since
// replaced by forwarding -- cycle count alone is reported here).
//
// Usage: ./obj_dir/Vtb_riscv_arch_test_pipelined \
//          +IMEM_HEX=path/to/test.imem.hex \
//          +DMEM_HEX=path/to/test.dmem.hex \
//          +TEST_NAME=I-add-00
module tb_riscv_arch_test_pipelined #(
    // 1 = the FPGA build's core parameters (fpga_top_pipelined.sv):
    // behavioral adders, no keep_hierarchy duplication, distributed-RAM
    // register file. 0 = the defaults (ASIC). Run with -GFPGA_CFG=1.
    parameter int FPGA_CFG = 0,
    // 1: load formatting in WB (core LOAD_FMT_WB), the ASIC SRAM read fix.
    parameter int    LOAD_FMT_WB = 0);

  localparam int IMEM_WORDS = 'h10000;
  localparam int DMEM_BYTES = 'h10000;
  localparam int HALT_INDEX = 'hFFF8;  // 0x8FFF8 & (DMEM_BYTES-1)
  localparam logic [31:0] HALT_PASS_MAGIC = 32'hC001C0DE;
  localparam logic [31:0] HALT_FAIL_MAGIC = 32'hBAADC0DE;

  logic clk;
  logic rst_n;

  core_pipelined #(
      .IMEM_DEPTH_WORDS(IMEM_WORDS),
      .DMEM_DEPTH_BYTES(DMEM_BYTES),
      .FAST_ADDERS     (FPGA_CFG == 0),
      .DUP_CRITICAL    (FPGA_CFG == 0),
      .LUTRAM_RF       (FPGA_CFG != 0),
      .IMEM_REG_OUT    (FPGA_CFG != 0),
      .LOAD_FMT_WB     (LOAD_FMT_WB != 0)
  ) DUT (
      .clk_i  (clk),
      .rst_ni (rst_n)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  // dmem.sv's mem[] is word-indexed (2026-10-18, see its own header) --
  // HALT_INDEX is a word-aligned byte address, so /4 gives the word
  // index directly.
  logic [31:0] halt_word;
  assign halt_word = DUT.gen_dmem_ff.u_dmem.mem[HALT_INDEX/4];

  int cycles;
  localparam int MAX_CYCLES = 200_000;

  string imem_hex;
  string dmem_hex;
  string test_name;

  initial begin
    if (!$value$plusargs("IMEM_HEX=%s", imem_hex)) begin
      $display("ERROR: +IMEM_HEX=<path> not given");
      $finish;
    end
    if (!$value$plusargs("DMEM_HEX=%s", dmem_hex)) begin
      $display("ERROR: +DMEM_HEX=<path> not given");
      $finish;
    end
    if (!$value$plusargs("TEST_NAME=%s", test_name)) test_name = "?";

    // #0 re-queues this initial block to run after imem_pipelined's own
    // $readmemh(INIT_FILE, mem) -- always overwritten with the real
    // content right after regardless.
    #0;
    $readmemh(imem_hex, DUT.u_imem.mem);
    $readmemh(dmem_hex, DUT.gen_dmem_ff.u_dmem.mem);

    rst_n = 0;
    @(posedge clk); #1;
    rst_n = 1;

    cycles = 0;
    while (halt_word !== HALT_PASS_MAGIC && halt_word !== HALT_FAIL_MAGIC
           && cycles < MAX_CYCLES) begin
      @(posedge clk); #1;
      cycles++;
    end

    if (halt_word === HALT_PASS_MAGIC) begin
      $display("RESULT %s PASS cycles=%0d", test_name, cycles);
    end else if (halt_word === HALT_FAIL_MAGIC) begin
      $display("RESULT %s FAIL cycles=%0d", test_name, cycles);
    end else begin
      $display("RESULT %s TIMEOUT cycles=%0d", test_name, cycles);
    end

    $finish;
  end

endmodule
