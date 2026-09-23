`timescale 1ns / 1ps

module d_ff (
    input logic clk,    // System clock
    input logic rst_n,  // Active-low synchronous reset
    input logic d,      // input
    output logic q      // output
);

  always_ff @(posedge clk) begin
    if (!rst_n) q <= 1'b0;
    else        q <= d;
  end

endmodule
