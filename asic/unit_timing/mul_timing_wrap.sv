`timescale 1ns / 1ps
// Timing harness for mul_unit: registered inputs (as in the core, where
// EX's operands come from flops through the forwarding AND-OR) and a
// registered output, so OpenSTA reports each stage as a reg-to-reg path:
// stage 1 = input regs -> diag_q, stage 2 = diag_q -> out_q.
module mul_timing_wrap (
    input  logic        clk_i,
    input  logic [31:0] a_i, b_i,
    input  logic        as_i, bs_i, hi_i,
    output logic [31:0] r_o
);
  logic [31:0] a_q, b_q, r;
  logic        as_q, bs_q, hi_q;
  always_ff @(posedge clk_i) begin
    a_q <= a_i; b_q <= b_i; as_q <= as_i; bs_q <= bs_i; hi_q <= hi_i; r_o <= r;
  end
  mul_unit #(.TILED(1'b1)) u_mul (.clk_i(clk_i), .en_i(1'b1), .a_i(a_q), .b_i(b_q), .a_signed_i(as_q),
                                  .b_signed_i(bs_q), .hi_i(hi_q), .result_o(r));
endmodule
