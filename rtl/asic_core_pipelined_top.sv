`timescale 1ns / 1ps

// Minimal ASIC-only top level for core_pipelined.sv, mirroring
// asic_core_top.sv's exact role for core.sv (see its own header for
// the full reasoning -- same SYNTH_PARAMETERS/Yosys chparam issue with
// a string-typed INIT_FILE, sidestepped the same way: hardcode it in
// RTL instead).
//
// USE_SRAM_DMEM=1: the real ASIC target is dmem_sram.sv, not dmem.sv's
// flip-flop array -- added to core_pipelined.sv alongside this run
// (see its own parameter declaration for why no pipeline timing
// changes were needed: dmem_sram.sv's external timing contract is
// identical to dmem.sv's, confirmed by both the existing
// tb_core_loadstore_sram.sv and this session's new
// tb_core_pipelined_loadstore_sram.sv).
//
// INIT_FILE: diverse_opcodes.hex, same reasoning as asic_core_top.sv's
// own choice -- a trivial program risks Yosys proving most decode
// logic unreachable and deleting it.
//
// Deliberately NOT the eventual Caravel user_project_wrapper, same as
// asic_core_top.sv -- this is about getting a real baseline resource/
// timing number for the pipelined core itself, nothing more.
module asic_core_pipelined_top #(
    // Passed through to core_pipelined (latch-based register file); set
    // per run with OpenLane's SYNTH_PARAMETERS.
    parameter bit LATCH_RF = 1'b0
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    output logic        retired_o,
    output logic [31:0] pc_o
);

  // The pad-level reset is asynchronous; the core needs one that
  // deasserts synchronously to clk_i (see rst_sync.sv).
  logic rst_sync_n;
  rst_sync u_rst_sync (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .rst_no (rst_sync_n)
  );

  core_pipelined #(
      .INIT_FILE     ("/home/faisal/projects/riscv-cpu/sim/progs/diverse_opcodes.hex"),
      .USE_SRAM_DMEM (1),
      .LATCH_RF      (LATCH_RF)
  ) u_core (
      .clk_i     (clk_i),
      .rst_ni    (rst_sync_n),
      .retired_o (retired_o),
      .pc_o      (pc_o)
  );

endmodule
