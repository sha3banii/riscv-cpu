`timescale 1ns / 1ps

// Deliberate logic duplication that synthesis must not undo.
//
// Why these exist: on the sky130 flow, several of the pipelined core's
// critical paths are dominated not by logic depth but by fanout -- one
// flop or gate driving both a timing-critical consumer and a large,
// non-critical load (e.g. rs1[0] driving the hazard compare AND the
// whole regfile read mux), so the critical sink sits behind several
// buffer levels. The standard fix is a dedicated copy for the critical
// consumer. Yosys removes plain duplicates, though: opt_merge merges
// structurally identical cells even with (* keep *) on the nets
// (verified 2026-10-27 on a 5-bit test: 5 flops, not 10). A module
// boundary it may not flatten through -- keep_hierarchy -- is what
// survives; Yosys's flatten pass honours it, and OpenROAD reads the
// resulting hierarchical netlist as-is.
//
// COPY gives every instance its own module name after elaboration, so
// two instances with identical connections are distinct cell types and
// can never be merged with each other either.

// Register with write enable.
(* keep_hierarchy *)
module keep_reg #(
    parameter int W    = 1,
    /* verilator lint_off UNUSEDPARAM */
    parameter int COPY = 0
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
  always_ff @(posedge clk_i) begin
    if (en_i) q_o <= d_i;
  end
endmodule

// Constant match. A wide compare against a constant is mapped by ABC as a
// chain of 4-input gates; keeping each byte's match as its own module
// makes the tree balanced by construction.
(* keep_hierarchy *)
module keep_match #(
    parameter int         W   = 8,
    parameter logic [W-1:0] VAL = '0
) (
    input  logic [W-1:0] d_i,
    output logic         hit_o
);
  assign hit_o = d_i == VAL;
endmodule

// The core's one-hot forwarding select (see core_pipelined.sv, stage
// 3m): y = (a & sel_a) | (b & sel_b) | c, with at most one term nonzero.
// NSEL > 1 splits the 32 bits into NSEL slices, each with its own copy of
// the selects (all copies carry the same value), so no select drives more
// than 32/NSEL bits.
(* keep_hierarchy *)
module keep_fwd #(
    /* verilator lint_off UNUSEDPARAM */
    parameter int COPY = 0,
    /* verilator lint_on UNUSEDPARAM */
    parameter int NSEL = 1
) (
    input  logic [NSEL-1:0] sel_a_i,
    input  logic [31:0]     a_i,
    input  logic [NSEL-1:0] sel_b_i,
    input  logic [31:0]     b_i,
    input  logic [31:0]     c_i,
    output logic [31:0]     y_o
);
  localparam int SW = 32 / NSEL;
  for (genvar k = 0; k < NSEL; k++) begin : g_slice
    assign y_o[SW*k +: SW] = ({SW{sel_a_i[k]}} & a_i[SW*k +: SW]) |
                             ({SW{sel_b_i[k]}} & b_i[SW*k +: SW]) | c_i[SW*k +: SW];
  end
endmodule

// Equality of two words, compared in groups of 4 bits that synthesis keeps
// apart: tuned for area it would build one serial chain of gates.
(* keep_hierarchy *)
module keep_eq4 #(
    parameter int W = 4
) (
    input  logic [W-1:0] a_i,
    input  logic [W-1:0] b_i,
    output logic         eq_o
);
  assign eq_o = a_i == b_i;
endmodule

module fast_eq #(
    parameter int W = 32
) (
    input  logic [W-1:0] a_i,
    input  logic [W-1:0] b_i,
    output logic         eq_o
);
  localparam int N = (W + 3) / 4;
  logic [N-1:0] eq;
  for (genvar k = 0; k < N; k++) begin : g_k
    localparam int B = (4*k + 4 > W) ? W - 4*k : 4;
    keep_eq4 #(.W(B)) u_eq (.a_i(a_i[4*k +: B]), .b_i(b_i[4*k +: B]), .eq_o(eq[k]));
  end
  assign eq_o = &eq;
endmodule

// A buffer of our own, for trees the layout tool builds badly. A plain wire
// unless NN_CLKGATE is defined (the ASIC).
module keep_buf #(
    /* verilator lint_off UNUSEDPARAM */
    parameter bit BIG = 1'b0
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic a_i,
    output logic y_o
);
`ifdef NN_CLKGATE
  if (BIG) begin : g_big
    sky130_fd_sc_hd__buf_12 u_buf (.A(a_i), .X(y_o));
  end else begin : g_small
    sky130_fd_sc_hd__buf_4 u_buf (.A(a_i), .X(y_o));
  end
`else
  assign y_o = a_i;
`endif
endmodule

// AND of W inputs that synthesis keeps as a gate of its own.
(* keep_hierarchy *)
module keep_and #(
    parameter int W = 2
) (
    input  logic [W-1:0] a_i,
    output logic         y_o
);
  assign y_o = &a_i;
endmodule

// y = (hit && use) ? a : b, one gate of its own per output.
(* keep_hierarchy *)
module keep_sel (
    input  logic hit_i,
    input  logic use_i,
    input  logic a_i,
    input  logic b_i,
    output logic y_o
);
  assign y_o = (hit_i && use_i) ? a_i : b_i;
endmodule
