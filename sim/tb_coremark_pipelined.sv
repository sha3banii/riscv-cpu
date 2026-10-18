`timescale 1ns / 1ps

// Pipelined counterpart to tb_coremark.sv -- same program, same halt
// convention, run against core_pipelined.sv instead of core.sv. See
// tb_coremark.sv's own header for the CoreMark/MHz formula and why no
// real timer is needed.
module tb_coremark_pipelined;

  localparam int IMEM_WORDS = 'h10000;
  localparam int DMEM_BYTES = 'h10000;
  localparam int REPORT_INDEX = 'hFFC0;
  localparam int HALT_INDEX   = 'hFFF8;
  localparam logic [31:0] HALT_MAGIC = 32'hC001C0DE;

  logic clk;
  logic rst_n;

  core_pipelined #(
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

  logic [31:0] halt_word;
  assign halt_word = {DUT.u_dmem.mem[HALT_INDEX+3], DUT.u_dmem.mem[HALT_INDEX+2],
                       DUT.u_dmem.mem[HALT_INDEX+1], DUT.u_dmem.mem[HALT_INDEX+0]};

  function automatic logic [31:0] report_word(int idx);
    int base;
    base = REPORT_INDEX + idx * 4;
    report_word = {DUT.u_dmem.mem[base+3], DUT.u_dmem.mem[base+2],
                   DUT.u_dmem.mem[base+1], DUT.u_dmem.mem[base+0]};
  endfunction

  int cycles;
  localparam int MAX_CYCLES = 8_000_000;

  initial begin
    $readmemh("../sw/coremark/coremark.dmem.hex", DUT.u_dmem.mem);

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
    end else begin
      $display("TIMEOUT: CoreMark did not halt within %0d cycles", MAX_CYCLES);
      $display("1 TEST(S) FAILED");
    end

    $finish;
  end

endmodule
