`timescale 1ns / 1ps

// Reset synchronizer: asynchronous assertion, synchronous deassertion.
//
// The cores treat rst_ni as synchronous to clk_i (every reset is an
// `if (!rst_ni)` inside a posedge block), but a chip-level reset pin --
// a push button on the Arty, a pad on the ASIC -- has no relationship
// to the clock. Releasing it at an arbitrary point lets different
// flops see the release on different cycles, or go metastable, and the
// raw pin's own input delay sits in series with the reset fanout. Two
// flops with an asynchronous clear fix both: reset still asserts
// immediately, but deasserts only on a clock edge, a full cycle after
// the second flop resolves.
module rst_sync (
    input  logic clk_i,
    input  logic rst_ni,   // asynchronous, active low (the raw pin)
    output logic rst_no    // active low, deassertion synchronous to clk_i
);

  logic meta;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      meta   <= 1'b0;
      rst_no <= 1'b0;
    end else begin
      meta   <= 1'b1;
      rst_no <= meta;
    end
  end

endmodule
