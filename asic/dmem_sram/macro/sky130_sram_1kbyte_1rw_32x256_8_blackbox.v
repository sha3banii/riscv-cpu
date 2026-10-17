// Blackbox port-only stub for sky130_sram_1kbyte_1rw_32x256_8, used only
// so OpenLane's Verilator lint/elaboration step (an earlier, separate
// check from Yosys synthesis) can resolve the module reference in
// dmem_sram.sv. Synthesis itself would treat the real macro as a hard
// IP via EXTRA_LIBS/EXTRA_LEFS (Liberty + LEF), not this file -- this
// stub's body is intentionally empty so Yosys never tries to synthesize
// fake internals for it. Port list copied verbatim from the real
// macro's own behavioral model (sky130_sram_1kbyte_1rw_32x256_8.v) to
// guarantee it matches exactly, not re-derived from naming convention.
//
// NOTE: as of 2026-10-17, this stub exists but the macro's Liberty
// (.lib) and GDS views do not -- only the LEF and behavioral Verilog
// have been obtained/fixed so far (see docs/design-notes.md). This
// stub alone is not sufficient to run the real OpenLane ASIC flow
// against dmem_sram yet; it only unblocks the lint/elaboration step.
(* blackbox *)
module sky130_sram_1kbyte_1rw_32x256_8 (
    clk0, csb0, web0, wmask0, spare_wen0, addr0, din0, dout0
);
  parameter DATA_WIDTH = 33;
  parameter ADDR_WIDTH = 9;

  input  clk0;
  input  csb0;
  input  web0;
  input  [3:0] wmask0;
  input  spare_wen0;
  input  [ADDR_WIDTH-1:0] addr0;
  input  [DATA_WIDTH-1:0] din0;
  output [DATA_WIDTH-1:0] dout0;
endmodule
