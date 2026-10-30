`timescale 1ns / 1ps

// Integrated clock gate: gclk_o = clk_i & (en_i latched while clk_i is
// low), so gclk_o only ever pulses for whole high phases of clk_i and
// en_i may change at any time during the high phase without glitching
// it. On the ASIC this is the library cell built for exactly this
// (sky130_fd_sc_hd__dlclkp_1, which STA and CTS know as a clock gate);
// the behavioral model below is that cell's function, for simulation.
module clk_gate (
    input  logic clk_i,
    input  logic en_i,
    output logic gclk_o
);
`ifdef SYNTHESIS
  sky130_fd_sc_hd__dlclkp_1 u_icg (.CLK(clk_i), .GATE(en_i), .GCLK(gclk_o));
`else
  logic en_l;
  always_latch begin
    if (!clk_i) en_l = en_i;
  end
  assign gclk_o = clk_i & en_l;
`endif
endmodule
