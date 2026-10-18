`timescale 1ns / 1ps

// Minimal FPGA-only top level, for ONE purpose: give core.sv a
// synthesis-visible effect. core.sv's only ports are clk_i/rst_ni, so
// synthesized standalone it collapses to 2 IBUF cells and nothing
// else (see docs/design-notes.md's 2026-10-03 entry) -- a correct
// finding, not a bug, since nothing inside it has any observable
// effect at its own module boundary. This wrapper doesn't change
// core.sv at all; it just taps a few of its internal signals
// (hierarchical access, same pattern this project's testbenches
// already use) out to LEDs, so a full-core synth+pack run has
// something real to report a LUT/FF count for.
//
// Deliberately NOT the eventual Caravel user_project_wrapper (ASIC
// track, still an open decision per CLAUDE.md) -- that's a fixed,
// substantial contract (wishbone bus, harness-mandated housekeeping
// signals) that has nothing to do with Arty A7 bring-up and would
// pollute this resource count with logic that serves no function on
// a real board. This wrapper is FPGA-only, kept intentionally thin.
module fpga_top (
    input  logic clk_i,
    input  logic rst_ni,
    output logic [3:0] led_o
);

  logic        retired;
  logic [31:0] pc;

  // INIT_FILE overridden to an absolute path: imem.sv's $readmemh is
  // resolved relative to symbiflow_synth's own working directory
  // (build/fpga/fpga_top/), not this repo -- confirmed the hard way,
  // the relative default errors out there with "Can not open file".
  //
  // Deliberately NOT basic_test.hex (4 real instructions, the rest
  // implicitly zero) -- a first attempt with that collapsed to 38
  // LUTs/36 FFs, because imem.sv's read is purely combinational and
  // never mapped to a real BRAM primitive in this flow ("Number of
  // memories: 0" in the synth log), so its $readmemh content is a
  // synthesis-time constant Yosys can see straight through: with
  // only 4 simple ALU ops exercised, it correctly proved every
  // branch/jump/load/store/LUI/AUIPC decode path unreachable and
  // deleted them. diverse_opcodes.hex (sim/progs/, built from
  // diverse.S via the installed riscv32-unknown-elf toolchain)
  // exercises every RV32I instruction type at least once with
  // non-constant operands specifically to prevent that -- not a
  // real fix (true BRAM inference, which needs imem's read to be
  // registered first, is the real fix -- see docs/design-notes.md),
  // just enough to keep this one number meaningful.
  core #(
      .INIT_FILE("/home/faisal/projects/riscv-cpu/sim/progs/diverse_opcodes.hex"),
      .DMEM_DEPTH_BYTES(65536)
  ) u_core (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .retired_o (retired),
      .pc_o      (pc)
  );

  // led_o[0]: retired-instruction heartbeat, divided down so it's
  // visible to the eye rather than just a flicker -- proof the core
  // is actually running, not just present.
  logic [23:0] heartbeat_div;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) heartbeat_div <= 24'b0;
    else if (retired) heartbeat_div <= heartbeat_div + 24'd1;
  end

  // led_o[3:1]: PC bits [11:9] -- high enough to change slowly across
  // imem's real address range, giving a second, independently-useful
  // visual signal that execution is progressing (not just looping at
  // the reset vector).
  assign led_o = {pc[11:9], heartbeat_div[23]};

endmodule
