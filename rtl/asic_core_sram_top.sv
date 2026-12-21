`timescale 1ns / 1ps

// ASIC top for the loadable-memory core (stage 1b, 2026-12-20): the
// pipelined core with 32KB instruction and 64KB data memory in 2KB SRAM
// macros, its loader and management read-back ports brought out as pins.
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
    input  logic [31:0] ld_data_i,
    input  logic        mclk_i,
    input  logic        m_en_i,
    input  logic        m_imem_i,
    input  logic [16:0] m_addr_i,
    output logic [31:0] m_rdata_o
);

  logic rst_sync_n;
  rst_sync u_rst_sync (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .rst_no (rst_sync_n)
  );

  core_pipelined #(
      .INIT_FILE    (""),
      .LOAD_FMT_WB  (1'b1),
      .USE_SRAM_IMEM(1'b1),
      .USE_SRAM_DMEM(1),
      .IMEM_BANKS   (16),
      .DMEM_BANKS   (32)
  ) u_core (
      .clk_i     (clk_i),
      .rst_ni    (rst_sync_n),
      .retired_o (retired_o),
      .pc_o      (pc_o),
      .ld_en_i   (ld_en_i),
      .ld_imem_i (ld_imem_i),
      .ld_we_i   (ld_we_i),
      .ld_addr_i ({15'b0, ld_addr_i}),
      .ld_data_i (ld_data_i),
      .mclk_i    (mclk_i),
      .m_en_i    (m_en_i),
      .m_imem_i  (m_imem_i),
      .m_addr_i  ({15'b0, m_addr_i}),
      .m_rdata_o (m_rdata_o)
  );

endmodule
