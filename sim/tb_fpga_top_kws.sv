`timescale 1ns / 1ps

// fpga_top_kws from reset to its LEDs: fpga/sim.sh
module tb_fpga_top_kws #(
    parameter IMEM_HEX = "imem.hex",
    parameter DMEM_HEX = "dmem.hex"
);
  logic clk = 0, rst_n = 0;
  logic [3:0] led;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */
  fpga_top_kws #(.IMEM_HEX(IMEM_HEX), .DMEM_HEX(DMEM_HEX)) dut (.clk_i(clk), .rst_ni(rst_n), .led_o(led));
  int n = 0;
  initial begin
    repeat (10) @(posedge clk);
    rst_n <= 1;
    while (!dut.rst_n) @(posedge clk);
    while (led[1:0] == 0 && n < 1_000_000) begin @(posedge clk); n++; end
    $display("%0d core cycles, LEDs %b", n, led);
    if (led[1:0] == 2'b01 && !led[3]) $display("ALL TESTS PASSED"); else $display("FAIL");
    $finish;
  end
endmodule
