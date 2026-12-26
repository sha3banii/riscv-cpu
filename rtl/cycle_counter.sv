`timescale 1ns / 1ps

// Up counter in N parts of W bits, always exact: q_o is what one N*W-bit
// counter would show. Each part's carry in is a flop, worked out a cycle early,
// so no carry runs further than one part (as one 64-bit counter it was the
// chip's slowest path). full_q[k] = "all parts below k are all ones". A part
// only changes in the cycle after that, so when the lowest part is about to
// be all ones, the parts above it hold still and can be compared as they are.
module cycle_counter #(
    parameter int W = 16,
    parameter int N = 4
) (
    input  logic           clk_i,
    input  logic           clear_i,
    input  logic           en_i,
    output logic [N*W-1:0] q_o
);
  logic [N-1:1] full_q;
  logic         low_full_d;   // the lowest part is all ones in the next cycle
  assign low_full_d = q_o[W-1:0] == (en_i ? {{(W-1){1'b1}}, 1'b0} : {W{1'b1}});

  always_ff @(posedge clk_i) begin
    if (clear_i)   q_o[W-1:0] <= '0;
    else if (en_i) q_o[W-1:0] <= q_o[W-1:0] + 1'b1;
  end
  for (genvar k = 1; k < N; k++) begin : g_part
    logic below_full;
    if (k == 1) begin : g_1
      assign below_full = 1'b1;
    end else begin : g_n
      logic [k-1:1] ones;
      for (genvar j = 1; j < k; j++) begin : g_j
        assign ones[j] = &q_o[j*W +: W];
      end
      assign below_full = &ones;
    end
    always_ff @(posedge clk_i) begin
      full_q[k] <= !clear_i && low_full_d && below_full;
      if (clear_i)                q_o[k*W +: W] <= '0;
      else if (en_i && full_q[k]) q_o[k*W +: W] <= q_o[k*W +: W] + 1'b1;
    end
  end
endmodule
