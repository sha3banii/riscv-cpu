// Blackbox port-only stub for sky130_sram_1kbyte_1rw1r_32x256_8, used
// only so OpenLane's Verilator lint/elaboration step (an earlier,
// separate check from Yosys synthesis) can resolve the module
// reference in dmem_sram.sv. Synthesis itself treats the real macro
// as a hard IP via EXTRA_LIBS/EXTRA_LEFS (Liberty + LEF), not this
// file -- this stub's body is intentionally empty so Yosys never
// tries to synthesize fake internals for it. Port list copied
// verbatim from the real macro's own behavioral model
// (sky130_sram_1kbyte_1rw1r_32x256_8.v) to guarantee it matches
// exactly, not re-derived from naming convention.
(* blackbox *)
module sky130_sram_1kbyte_1rw1r_32x256_8 (
    clk0, csb0, web0, wmask0, addr0, din0, dout0,
    clk1, csb1, addr1, dout1
);
  parameter DATA_WIDTH = 32;
  parameter ADDR_WIDTH = 8;

  input  clk0;
  input  csb0;
  input  web0;
  input  [3:0] wmask0;
  input  [ADDR_WIDTH-1:0] addr0;
  input  [DATA_WIDTH-1:0] din0;
  output [DATA_WIDTH-1:0] dout0;
  input  clk1;
  input  csb1;
  input  [ADDR_WIDTH-1:0] addr1;
  output [DATA_WIDTH-1:0] dout1;
endmodule
