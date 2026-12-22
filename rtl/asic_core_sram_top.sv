`timescale 1ns / 1ps

// ASIC top for the loadable-memory core (stage 1b, 2026-12-20): the
// pipelined core with 16KB instruction and 64KB data memory in 4KB SRAM
// macros, its loader port (write and read) brought out as pins through
// registers, as in the chip: riscv_soc drives the loader's inputs from
// registers and captures its read data in one. Straight from the pins,
// hold repair put a 0.6ns delay cell on the fetch address, which the
// loader shares (runs/fl3, 2026-12-21).
// A timing/area vehicle until the Caravel user_project_wrapper (which
// drives these same ports from Wishbone) replaces it.
module asic_core_sram_top (
    input  logic        clk_i,
    input  logic        rst_ni,
    output logic        retired_o,
    output logic [31:0] pc_o,
    input  logic        ld_en_i,
    input  logic        ld_imem_i,
    input  logic        ld_we_i,
    input  logic [16:0] ld_addr_i,   // byte address (64KB dmem)
    input  logic        ld_re_i,
    input  logic [31:0] ld_data_i,
    output logic [31:0] ld_rdata_o,
    output logic        halt_o
);

  logic rst_sync_n;
  rst_sync u_rst_sync (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .rst_no (rst_sync_n)
  );

  logic        ld_en_q, ld_imem_q, ld_we_q, ld_re_q;
  logic [16:0] ld_addr_q;
  logic [31:0] ld_data_q, ld_rdata;
  always_ff @(posedge clk_i) begin
    ld_en_q    <= ld_en_i;
    ld_imem_q  <= ld_imem_i;
    ld_we_q    <= ld_we_i;
    ld_re_q    <= ld_re_i;
    ld_addr_q  <= ld_addr_i;
    ld_data_q  <= ld_data_i;
    ld_rdata_o <= ld_rdata;
  end

  core_pipelined #(
      .INIT_FILE    (""),
      .LOAD_FMT_WB  (1'b1),
      .USE_SRAM_IMEM(1'b1),
      .USE_SRAM_DMEM(1),
      .IMEM_BANKS   (4),
      .DMEM_BANKS   (16)
  ) u_core (
      .clk_i     (clk_i),
      .rst_ni    (rst_sync_n),
      .retired_o (retired_o),
      .pc_o      (pc_o),
      .ld_en_i   (ld_en_q),
      .ld_imem_i (ld_imem_q),
      .ld_we_i   (ld_we_q),
      .ld_addr_i ({15'b0, ld_addr_q}),
      .ld_re_i   (ld_re_q),
      .ld_data_i (ld_data_q),
      .ld_rdata_o(ld_rdata),
      .halt_o    (halt_o),
      /* verilator lint_off PINCONNECTEMPTY */
      .halt_fail_o()
      /* verilator lint_on PINCONNECTEMPTY */
  );

endmodule
