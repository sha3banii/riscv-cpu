`timescale 1ns / 1ps
`default_nettype wire

// Caravel's fixed user-area interface (port list exactly as in
// efabless/caravel_user_project's user_project_wrapper.v), around our
// riscv_soc. Programs are loaded and results read by the management core
// over Wishbone (see riscv_soc.sv); the core runs on user_clock2.
//
//   GPIO: mprj_io[16] drives "done" (an LED on the board); every other
//   user pad is an input (output disabled), left to the management core.
//   Logic analyzer: la_data_out carries pc, retired, halt, fail, run and
//   the cycle counter for debug; la_data_in / la_oenb are unused.
module user_project_wrapper #(
    /* verilator lint_off UNUSEDPARAM */   // Caravel's template parameter
    parameter BITS = 32
    /* verilator lint_on UNUSEDPARAM */
) (
`ifdef USE_POWER_PINS
    inout vdda1,	// User area 1 3.3V supply
    inout vdda2,	// User area 2 3.3V supply
    inout vssa1,	// User area 1 analog ground
    inout vssa2,	// User area 2 analog ground
    inout vccd1,	// User area 1 1.8V supply
    inout vccd2,	// User area 2 1.8v supply
    inout vssd1,	// User area 1 digital ground
    inout vssd2,	// User area 2 digital ground
`endif
    // Wishbone Slave ports (WB MI A)
    input wb_clk_i,
    input wb_rst_i,
    input wbs_stb_i,
    input wbs_cyc_i,
    input wbs_we_i,
    input [3:0] wbs_sel_i,
    input [31:0] wbs_dat_i,
    input [31:0] wbs_adr_i,
    output wbs_ack_o,
    output [31:0] wbs_dat_o,
    // Logic Analyzer Signals
    /* verilator lint_off UNUSEDSIGNAL */
    input  [127:0] la_data_in,
    output [127:0] la_data_out,
    input  [127:0] la_oenb,
    // IOs
    input  [37:0] io_in,
    /* verilator lint_on UNUSEDSIGNAL */
    output [37:0] io_out,
    output [37:0] io_oeb,
    // Analog (direct connection to GPIO pad---use with caution)
    /* verilator lint_off UNDRIVEN */
    inout [28:0] analog_io,
    /* verilator lint_on UNDRIVEN */
    // Independent clock (on independent integer divider)
    input   user_clock2,
    // User maskable interrupt signals
    output [2:0] user_irq
);

  wire done;

`ifdef WITH_ACCEL   // the neural-network accelerator (docs/nn_accel.md)
`ifdef DATA_64K   // 4KB for programs, 64KB for data, instead of 16KB and 48KB
  riscv_soc #(.ACCEL(1'b1), .IMEM_BANKS(1), .DMEM_BANKS(16)) u_soc (
`else
  riscv_soc #(.ACCEL(1'b1)) u_soc (
`endif
`else
  riscv_soc u_soc (
`endif
      .wb_clk_i   (wb_clk_i),
      .wb_rst_i   (wb_rst_i),
      .wbs_stb_i  (wbs_stb_i),
      .wbs_cyc_i  (wbs_cyc_i),
      .wbs_we_i   (wbs_we_i),
      .wbs_sel_i  (wbs_sel_i),
      .wbs_adr_i  (wbs_adr_i),
      .wbs_dat_i  (wbs_dat_i),
      .wbs_ack_o  (wbs_ack_o),
      .wbs_dat_o  (wbs_dat_o),
      .core_clk_i (user_clock2),
      .la_data_out(la_data_out),
      .done_o     (done)
  );

  assign io_out   = {21'b0, done, 16'b0};
  assign io_oeb   = ~(38'b1 << 16);
  assign user_irq = 3'b0;

endmodule
