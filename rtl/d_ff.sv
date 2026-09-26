`timescale 1ns / 1ps

module d_ff #(
    parameter int WIDTH = 1
)(
    input logic clk_i,             // System clock
    input logic rst_ni,            // Active-low synchronous reset
    input logic we_i,              // write-en
    input logic [WIDTH-1:0] d_i,   // input
    output logic [WIDTH-1:0] q_o   // output
);

  always_ff @(posedge clk_i) begin
    if (!rst_ni)   q_o <= '0;
    else if (we_i) q_o <= d_i;
  end

endmodule
