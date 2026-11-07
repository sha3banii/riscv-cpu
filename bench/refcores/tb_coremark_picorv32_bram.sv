`timescale 1ns / 1ps

// CoreMark on picorv32_bram_sys (the exact system built for the FPGA
// comparison): cycles from reset release to the halt word, same CRC
// report as sim/tb_coremark_pipelined.sv.
module tb_coremark_picorv32_bram #(
    parameter bit BARREL_SHIFTER = 1'b0
);
  localparam logic [31:0] HALT_MAGIC = 32'hC001C0DE;
  logic clk = 0, resetn = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */
  /* verilator lint_off PINCONNECTEMPTY */
  picorv32_bram_sys #(
      .BARREL_SHIFTER(BARREL_SHIFTER),
      .IMEM_INIT("../../sw/coremark/coremark.imem.hex"),
      .DMEM_INIT("../../sw/coremark/coremark.dmem.hex")
  ) DUT (.clk(clk), .resetn(resetn), .led_o());
  /* verilator lint_on PINCONNECTEMPTY */

  function automatic logic [31:0] rep(int idx);
    rep = DUT.imem[(('hFFC0 >> 2) + idx) & 'hFFF];
  endfunction

  longint cycles;
  initial begin
    cycles = 0;
    repeat (2) @(posedge clk);
    #1 resetn = 1;
    while (DUT.imem[('hFFF8 >> 2) & 'hFFF] !== HALT_MAGIC && cycles < 20_000_000) begin
      @(posedge clk); #1;
      cycles++;
    end
    $display("PicoRV32+BRAM (BARREL_SHIFTER=%0d) halted at cycle %0d", BARREL_SHIFTER, cycles);
    $display("  crc=0x%04h crclist=0x%04h crcmatrix=0x%04h crcstate=0x%04h iterations=%0d err=%0d",
             rep(0), rep(1), rep(2), rep(3), rep(4), rep(5));
    $display("CoreMark/MHz = %0f", (rep(4) * 1_000_000.0) / cycles);
    $finish;
  end
endmodule
