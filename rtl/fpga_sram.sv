`timescale 1ns / 1ps

// One 4KB bank on an FPGA (NN_FPGA): a single-port block RAM (RAMB36E1 as 1024 x 32,
// byte writes) in place of CF_SRAM_1024x32, with the same timing: address
// and data taken at the clock edge, the word read out after it.
(* keep_hierarchy *)                       // or Yosys removes the banks a program leaves empty
module fpga_sram #(
    parameter     INIT_FILE = "",          // the bank's words: <INIT_FILE>.<BANK as 2 digits>
    parameter int BANK      = 0
) (
    input  logic        clk_i,
    input  logic        en_i,
    input  logic        we_i,
    input  logic [3:0]  ben_i,
    input  logic [9:0]  addr_i,
    input  logic [31:0] di_i,
    output logic [31:0] do_o
);
  localparam logic [15:0] DIGITS = {8'(48 + BANK / 10), 8'(48 + BANK % 10)};
  (* ram_style = "block" *) logic [31:0] mem [1024];
  if (INIT_FILE != "") begin : g_init
    initial $readmemh({INIT_FILE, ".", DIGITS}, mem);
  end
  always_ff @(posedge clk_i) begin
    if (en_i) begin
      for (int i = 0; i < 4; i++) if (we_i && ben_i[i]) mem[addr_i][8*i +: 8] <= di_i[8*i +: 8];
      if (!we_i) do_o <= mem[addr_i];
    end
  end
endmodule
