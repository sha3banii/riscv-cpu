`timescale 1ns / 1ps

// Minimal ASIC-only top level for core.sv, same role fpga_top.sv plays
// for the FPGA flow: core.sv's parameters (USE_SRAM_DMEM, INIT_FILE)
// need fixed values for a synthesis run, and passing a string-typed
// parameter (INIT_FILE) through OpenLane's SYNTH_PARAMETERS means
// round-tripping it through JSON -> Yosys chparam -> Verilog string
// literal parsing, which choked on an unquoted path (confirmed:
// "ERROR: Can't decode value '...'!") -- a wrapper with the value
// hardcoded in RTL sidesteps that entirely, same reasoning fpga_top.sv
// already established for this exact class of problem.
//
// USE_SRAM_DMEM=1: the real ASIC target is dmem_sram.sv (the sky130
// SRAM macro wrapper), not dmem.sv's flip-flop array -- same reasoning
// as fpga_top.sv choosing dmem.sv for its own (FPGA) target.
//
// INIT_FILE: diverse_opcodes.hex, not the default basic_test.hex --
// same reasoning as fpga_top.sv's own choice (see its header):
// imem.sv's combinational read means a trivial program risks Yosys
// proving most decode logic unreachable and deleting it, same class of
// collapse already confirmed on the Vivado/FPGA side.
//
// core.sv already has retired_o/pc_o as real ports (added after
// fpga_top.sv's own header comment was written, which still describes
// an earlier core.sv with only clk_i/rst_ni) -- this wrapper just
// passes them through, no LED-tapping trick needed.
//
// Deliberately NOT the eventual Caravel user_project_wrapper (still an
// open decision per CLAUDE.md) -- same reasoning as fpga_top.sv: that's
// a fixed, substantial contract that has nothing to do with getting a
// real baseline resource/timing number for the core itself.
module asic_core_top (
    input  logic        clk_i,
    input  logic        rst_ni,
    output logic        retired_o,
    output logic [31:0] pc_o
);

  core #(
      .INIT_FILE     ("/home/faisal/projects/riscv-cpu/sim/progs/diverse_opcodes.hex"),
      .USE_SRAM_DMEM (1)
  ) u_core (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .retired_o (retired_o),
      .pc_o      (pc_o)
  );

endmodule
