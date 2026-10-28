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

// The core's one-hot forwarding select (see core_pipelined.sv, stage
// 3m): y = (a & sel_a) | (b & sel_b) | c, with at most one term nonzero.
(* keep_hierarchy *)
module keep_fwd #(
    /* verilator lint_off UNUSEDPARAM */
    parameter int COPY = 0
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic        sel_a_i,
    input  logic [31:0] a_i,
    input  logic        sel_b_i,
    input  logic [31:0] b_i,
    input  logic [31:0] c_i,
    output logic [31:0] y_o
);
  assign y_o = ({32{sel_a_i}} & a_i) | ({32{sel_b_i}} & b_i) | c_i;
endmodule
