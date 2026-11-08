`timescale 1ns / 1ps

// Board-level top for the VexRiscv comparison builds, with the same
// ports and reset synchronizer as rtl/fpga_top_pipelined.sv. Which
// generated VexRiscv configuration is inside is chosen by the build
// script (fpga/vivado_synth.tcl), by top name:
//   fpga_top_vexriscv_sp: GenSmallAndProductive (RV32I, bypassed)
//   fpga_top_vexriscv_mp: GenNoCacheNoMmuMaxPerf (built with VEX_HAS_DEBUG)
module fpga_top_vexriscv (
    input  logic       clk_i,
    input  logic       rst_ni,
    output logic [3:0] led_o
);
  logic rst_sync_n;
  rst_sync u_rst_sync (.clk_i(clk_i), .rst_ni(rst_ni), .rst_no(rst_sync_n));
  vexriscv_bram_sys #(
      .IMEM_INIT("/home/faisal/projects/riscv-cpu/sw/coremark/coremark.imem.hex"),
      .DMEM_INIT("/home/faisal/projects/riscv-cpu/sw/coremark/coremark.dmem.hex")
  ) u_sys (.clk(clk_i), .resetn(rst_sync_n), .led_o(led_o));
endmodule

module fpga_top_vexriscv_sp (input logic clk_i, input logic rst_ni, output logic [3:0] led_o);
  fpga_top_vexriscv u (.clk_i(clk_i), .rst_ni(rst_ni), .led_o(led_o));
endmodule

module fpga_top_vexriscv_mp (input logic clk_i, input logic rst_ni, output logic [3:0] led_o);
  fpga_top_vexriscv u (.clk_i(clk_i), .rst_ni(rst_ni), .led_o(led_o));
endmodule
