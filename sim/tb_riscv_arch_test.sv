`timescale 1ns / 1ps

// Generalized version of tb_riscv_arch_test_I_add.sv: runs ANY
// riscv-arch-test self-checking ELF (converted to hex via
// riscv-arch-test-config/elf_to_hex.py), chosen at RUNTIME via
// plusargs rather than compile-time parameters -- lets one compiled
// binary sweep all 44 generated ELFs without recompiling per test.
// See tb_riscv_arch_test_I_add.sv's header for the halt convention
// and address-truncation reasoning this reuses unchanged.
//
// Usage: ./obj_dir/Vtb_riscv_arch_test \
//          +IMEM_HEX=path/to/test.imem.hex \
//          +DMEM_HEX=path/to/test.dmem.hex \
//          +TEST_NAME=I-add-00
module tb_riscv_arch_test;

  localparam int IMEM_WORDS = 'h10000;
  localparam int DMEM_BYTES = 'h10000;
  localparam int HALT_INDEX = 'hFFF8;  // 0x8FFF8 & (DMEM_BYTES-1)
  localparam logic [31:0] HALT_PASS_MAGIC = 32'hC001C0DE;
  localparam logic [31:0] HALT_FAIL_MAGIC = 32'hBAADC0DE;

  logic clk;
  logic rst_n;

  core #(
      .IMEM_DEPTH_WORDS(IMEM_WORDS),
      .DMEM_DEPTH_BYTES(DMEM_BYTES)
  ) DUT (
      .clk_i  (clk),
      .rst_ni (rst_n)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  logic [31:0] halt_word;
  assign halt_word = {DUT.gen_dmem_ff.u_dmem.mem[HALT_INDEX+3],
                       DUT.gen_dmem_ff.u_dmem.mem[HALT_INDEX+2],
                       DUT.gen_dmem_ff.u_dmem.mem[HALT_INDEX+1],
                       DUT.gen_dmem_ff.u_dmem.mem[HALT_INDEX+0]};

  int cycles;
  int retired;
  int loads_executed;
  localparam int MAX_CYCLES = 200_000;

  /* verilator lint_off BLKSEQ */
  always @(posedge clk) begin
    if (rst_n) begin
      if (!DUT.load_stall) retired++;
      if (DUT.mem_read && !DUT.load_wait) loads_executed++;
    end
  end
  /* verilator lint_on BLKSEQ */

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

    // #0 re-queues this initial block to run after every other initial
    // block's time-0 statements -- specifically imem.sv's own
    // $readmemh(INIT_FILE, mem), whose INIT_FILE default we don't
    // control from here and don't need to: this always overwrites it
    // with the real content right after.
    #0;
    $readmemh(imem_hex, DUT.u_imem.mem);
    $readmemh(dmem_hex, DUT.gen_dmem_ff.u_dmem.mem);

    rst_n = 0;
    @(posedge clk); #1;
    rst_n = 1;

    cycles = 0;
    retired = 0;
    loads_executed = 0;
    while (halt_word !== HALT_PASS_MAGIC && halt_word !== HALT_FAIL_MAGIC
           && cycles < MAX_CYCLES) begin
      @(posedge clk); #1;
      cycles++;
    end

    if (halt_word === HALT_PASS_MAGIC) begin
      $display("RESULT %s PASS cycles=%0d retired=%0d loads=%0d", test_name, cycles, retired, loads_executed);
    end else if (halt_word === HALT_FAIL_MAGIC) begin
      $display("RESULT %s FAIL cycles=%0d retired=%0d loads=%0d", test_name, cycles, retired, loads_executed);
    end else begin
      $display("RESULT %s TIMEOUT cycles=%0d retired=%0d loads=%0d", test_name, cycles, retired, loads_executed);
    end

    $finish;
  end

endmodule
