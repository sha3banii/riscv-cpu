`timescale 1ns / 1ps

// Fast adder for the pipelined core's EX stage (ALU and AGU),
// with a FAST parameter choosing the implementation per target:
//
//   FAST=1 (ASIC): Kogge-Stone parallel prefix, log2(W) = 5 levels at 32
//     bits. Yosys's only built-in mapping for `+` is Brent-Kung
//     (2*log2(W)-1 = 9 levels), and ABC's delay script then restructures
//     whatever it's given -- measured in isolation with OpenLane's exact
//     DELAY 4 script on sky130 hd (docs/design-notes.md, 2026-10-25):
//     `+` 2.46ns / 9 levels; this structure WITHOUT protection 2.89ns /
//     11 levels (ABC's area recovery folded it back into something worse
//     than Brent-Kung); WITH (* keep *) on every prefix level 1.94ns / 7
//     levels, at about twice the adder's cells. keep makes each level a
//     boundary ABC must preserve.
//   FAST=0 (FPGA): plain `+`, which Vivado maps to the dedicated CARRY4
//     chain -- faster than any LUT-built prefix network, and keep would
//     only stop LUT packing.
//
// Prefix recurrence: G = G_hi | (P_hi & G_lo), P = P_hi & P_lo, spans
// 2^(l-1) apart at level l. cin_i is folded into bit 0's generate, so
// gg[L][i] is the carry out of bit i (= the carry into bit i+1).
module ks_adder #(
    parameter int W    = 32,
    parameter bit FAST = 1'b1
) (
    input  logic [W-1:0] a_i,
    input  logic [W-1:0] b_i,
    input  logic         cin_i,
    output logic [W-1:0] sum_o,
    output logic         cout_o
);

  // The prefix arrays are declared at module scope, not inside the
  // generate block below: Yosys's frontend can't index a
  // multi-dimensional packed array declared inside a generate block.
  // With FAST=0 they're simply unused. split_var: each level is its own
  // signal to Verilator's scheduler (otherwise level l reading level l-1
  // of one array looks like a loop). The last level's propagate is never
  // needed.
  localparam int L = $clog2(W);
  // tracing_off: Verilator's --trace code generation miscompiles split
  // packed arrays (C++ type error), and the prefix nodes are of no
  // debugging interest anyway.
  /* verilator tracing_off */
  /* verilator lint_off UNDRIVEN */
  /* verilator lint_off UNUSEDSIGNAL */
  logic [W-1:0] h;
  (* keep *) logic [L:0][W-1:0]   gg /* verilator split_var */;
  (* keep *) logic [L-1:0][W-1:0] pp /* verilator split_var */;
  /* verilator lint_on UNUSEDSIGNAL */
  /* verilator lint_on UNDRIVEN */
  /* verilator tracing_on */

  // NN_FAST_SIM (whole programs, bench/caravel): Icarus Verilog re-evaluates every path of a
  // prefix tree by itself, minutes for a cycle.
`ifdef NN_FAST_SIM
  localparam bit TREE = 1'b0;
`else
  localparam bit TREE = FAST;
`endif
  if (TREE) begin : g_ks
    assign h     = a_i ^ b_i;
    assign gg[0] = {a_i[W-1:1] & b_i[W-1:1], (a_i[0] & b_i[0]) | (h[0] & cin_i)};
    assign pp[0] = h;

    for (genvar l = 1; l <= L; l++) begin : g_level
      for (genvar i = 0; i < W; i++) begin : g_bit
        if (i >= (1 << (l - 1))) begin : g_merge
          assign gg[l][i] = gg[l-1][i] | (pp[l-1][i] & gg[l-1][i - (1 << (l - 1))]);
          if (l < L) begin : g_p
            assign pp[l][i] = pp[l-1][i] & pp[l-1][i - (1 << (l - 1))];
          end
        end else begin : g_pass
          assign gg[l][i] = gg[l-1][i];
          if (l < L) begin : g_p
            assign pp[l][i] = pp[l-1][i];
          end
        end
      end
    end

    assign sum_o  = h ^ {gg[L][W-2:0], cin_i};
    assign cout_o = gg[L][W-1];
  end else begin : g_behavioral
    assign {cout_o, sum_o} = {1'b0, a_i} + {1'b0, b_i} + {{W{1'b0}}, cin_i};
  end

endmodule
