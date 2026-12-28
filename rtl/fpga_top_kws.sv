`timescale 1ns / 1ps

// Keyword spotting on the Arty A7-35T: the chip's core, memories (16KB + 48KB in block RAM)
// and accelerator, in the chip's configuration, so cycle for cycle the same. The program (kws_bench.c
// with SELFTEST) and its data are in the bitstream. It classifies 4 stored inputs and
// checks the results. LEDs: 0 passed, 1 failed, 2 heartbeat, 3 running.
// Build with NN_FPGA defined: fpga/README.md.
module fpga_top_kws #(
    parameter IMEM_HEX = "imem.hex",      // split per bank by fpga/split_hex.py
    parameter DMEM_HEX = "dmem.hex",
    // Core clock: 100MHz * CLK_MULT / (CLK_DIV8 / 8); the product before the
    // division must stay in 600..1200MHz.
    /* verilator lint_off UNUSEDPARAM */
    parameter int CLK_MULT = 10,
    parameter int CLK_DIV8 = 80
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic       clk_i,
    input  logic       rst_ni,
    output logic [3:0] led_o
);
  logic clk, locked;
`ifdef SYNTHESIS
  logic clk_mmcm, clk_fb, clk_fb_buf;
  MMCME2_BASE #(
      .CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(CLK_MULT * 1.0), .CLKOUT0_DIVIDE_F(CLK_DIV8 / 8.0)
  ) u_mmcm (
      .CLKIN1(clk_i), .CLKFBIN(clk_fb_buf), .CLKFBOUT(clk_fb), .CLKOUT0(clk_mmcm), .LOCKED(locked),
      .RST(1'b0), .PWRDWN(1'b0),
      .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(),
      .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6());
  BUFG u_bufg_fb   (.I(clk_fb),   .O(clk_fb_buf));
  BUFG u_bufg_core (.I(clk_mmcm), .O(clk));
`else
  assign clk    = clk_i;
  assign locked = 1'b1;
`endif

  // From a flop of its own, like riscv_soc's core_rst_n.
  logic rst_s, rst_n;
  rst_sync u_rst (.clk_i(clk), .rst_ni(rst_ni && locked), .rst_no(rst_s));
  always_ff @(posedge clk) rst_n <= rst_s;

  logic halt, fail;
  /* verilator lint_off PINCONNECTEMPTY */
  core_pipelined #(
      .INIT_FILE(IMEM_HEX), .DMEM_INIT_FILE(DMEM_HEX), .LOAD_FMT_WB(1'b1),
      .USE_SRAM_IMEM(1'b1), .USE_SRAM_DMEM(1), .IMEM_BANKS(4), .DMEM_BANKS(12), .ACCEL(1'b1),
      .FAST_ADDERS(1'b0), .DUP_CRITICAL(1'b0), .LUTRAM_RF(1'b1)
  ) u_core (
      .clk_i(clk), .rst_ni(rst_n), .retired_o(), .pc_o(),
      .ld_en_i(1'b0), .ld_imem_i(1'b0), .ld_we_i(1'b0), .ld_re_i(1'b0), .ld_addr_i(32'b0), .ld_data_i(32'b0),
      .ld_rdata_o(), .halt_o(halt), .halt_fail_o(fail));
  /* verilator lint_on PINCONNECTEMPTY */

  logic [25:0] beat;
  always_ff @(posedge clk) begin
    beat  <= rst_n ? beat + 26'd1 : 26'd0;
    led_o <= {rst_n && !halt, beat[25], halt && fail, halt && !fail};
  end
endmodule
