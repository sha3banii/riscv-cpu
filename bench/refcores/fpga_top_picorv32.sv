`timescale 1ns / 1ps

// Board-level tops for the PicoRV32 comparison build, with the same
// ports and reset synchronizer as rtl/fpga_top_pipelined.sv (whose MMCM
// is bypassed in Fmax-exploration builds, so both are timed from clk_i).
// fpga_top_picorv32: PicoRV32 defaults (two-stage shifter).
// fpga_top_picorv32_bs: single-cycle barrel shifter (its fastest RV32I).
module fpga_top_picorv32_core #(
    parameter bit BARREL_SHIFTER = 1'b0
) (
    input  logic       clk_i,
    input  logic       rst_ni,
    output logic [3:0] led_o
);
  logic rst_sync_n;
  rst_sync u_rst_sync (.clk_i(clk_i), .rst_ni(rst_ni), .rst_no(rst_sync_n));
  picorv32_bram_sys #(
      .BARREL_SHIFTER(BARREL_SHIFTER),
      .IMEM_INIT("/home/faisal/projects/riscv-cpu/sw/coremark/coremark.imem.hex"),
      .DMEM_INIT("/home/faisal/projects/riscv-cpu/sw/coremark/coremark.dmem.hex")
  ) u_sys (.clk(clk_i), .resetn(rst_sync_n), .led_o(led_o));
endmodule

module fpga_top_picorv32 (input logic clk_i, input logic rst_ni, output logic [3:0] led_o);
  fpga_top_picorv32_core #(.BARREL_SHIFTER(1'b0)) u (.clk_i(clk_i), .rst_ni(rst_ni), .led_o(led_o));
endmodule

module fpga_top_picorv32_bs (input logic clk_i, input logic rst_ni, output logic [3:0] led_o);
  fpga_top_picorv32_core #(.BARREL_SHIFTER(1'b1)) u (.clk_i(clk_i), .rst_ni(rst_ni), .led_o(led_o));
endmodule
