// Simulation model of the clock gate for netlists built with NN_CLKGATE:
// latch open while CLK is low, output = CLK and latch.
module sky130_fd_sc_hd__dlclkp_2 (input CLK, input GATE, output GCLK);
  reg q;
  always @(CLK or GATE) if (!CLK) q = GATE;
  assign GCLK = CLK & q;
endmodule
