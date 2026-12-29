`timescale 1ns / 1ps

// Building blocks for sky130, shared by the core and the accelerator: clock gates, registers and
// latches behind them, adders, compressor trees, multiplexers. Each has a plain version with the same behaviour.
//   NN_CLKGATE   (ASIC) the library's own cells
//   NN_FAST_SIM  (simulation of whole programs; Icarus Verilog can't do without) and
//   NN_FPGA      (DSP blocks, carry chains, distributed RAM; fpga/README.md): plain arithmetic
/* verilator lint_off GENUNNAMED */
/* verilator lint_off DECLFILENAME */
`ifdef NN_FAST_SIM
`define NN_BEHAV
`endif
`ifdef NN_FPGA
`define NN_BEHAV
`endif

// Clock gate: clk_o has a pulse in the cycles where en_i was high just before
// the edge. Without NN_CLKGATE the clock always runs.
module nn_clkgate (
    input  logic clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic en_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic clk_o
);
`ifdef NN_CLKGATE
  sky130_fd_sc_hd__dlclkp_2 u_gate (.CLK(clk_i), .GATE(en_i), .GCLK(clk_o));
`else
  assign clk_o = clk_i;
`endif
endmodule

// Register with enable; with NN_CLKGATE one clock gate for all its bits.
module nn_reg #(
    parameter int W = 32
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
`ifdef NN_CLKGATE
  if (W >= 4) begin : g_gated
    logic gclk;
    nn_clkgate u_cg (.clk_i(clk_i), .en_i(en_i), .clk_o(gclk));
    always_ff @(posedge gclk) q_o <= d_i;
  end else begin : g_plain               // a gate costs more than it saves
    always_ff @(posedge clk_i) if (en_i) q_o <= d_i;
  end
`else
  always_ff @(posedge clk_i) if (en_i) q_o <= d_i;
`endif
endmodule

// A wide register with enable: one clock gate per 48 bits.
module nn_regw #(
    parameter int W = 96
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
  for (genvar k = 0; k < W; k += 48) begin : g_k
    localparam int B = (W - k < 48) ? W - k : 48;
    nn_reg #(.W(B)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(d_i[k +: B]), .q_o(q_o[k +: B]));
  end
endmodule

// Two of nn_reg that keep their names.
// nn_slow: its value is first used two cycles after it changes, and the layout's
// constraints rely on it (asic/caravel_wrapper/user_project_wrapper.sdc, two-cycle paths).
// NN_SLOW_CHECK shows garbage in the first cycle: the tests must still pass.
// nn_keep: synthesis may not merge it with an equal one, for deliberate copies
// (see keep_dup.sv; COPY makes each one a module of its own).
`ifndef NN_FPGA
(* keep_hierarchy *)
`endif
module nn_slow #(                          // see below
    parameter int W = 1,
    /* verilator lint_off UNUSEDPARAM */
    parameter int COPY = 0
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
`ifdef NN_SLOW_CHECK
  logic [W-1:0] q, junk;
  logic         fresh;
  nn_reg #(.W(W)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(d_i), .q_o(q));
  always_ff @(posedge clk_i) begin
    fresh <= en_i && d_i != q;
    for (int i = 0; i < W; i++) junk[i] <= 1'($urandom);
  end
  assign q_o = fresh ? junk : q;
`else
  nn_reg #(.W(W)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(d_i), .q_o(q_o));
`endif
endmodule

`ifndef NN_FPGA                            // there: free to move into the DSP blocks
(* keep_hierarchy *)
`endif
module nn_keep #(
    parameter int W = 1,
    /* verilator lint_off UNUSEDPARAM */
    parameter int COPY = 0
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
  nn_reg #(.W(W)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(d_i), .q_o(q_o));
endmodule

// Sum of two numbers, no carry out. Han-Carlson parallel prefix: Kogge-Stone
// on the odd bits only, and one more level for the even ones, so about half of
// ks_adder's prefix cells. Yosys and ABC turn a plain `+` into a slow ripple
// chain (15ns for 24 bits at the slow corner); (* keep *) on every level stops
// them from restructuring this one (see ks_adder.sv).
module nn_add #(
    parameter int W = 16
) (
    input  logic [W-1:0] a_i, b_i,
    input  logic         cin_i,
    output logic [W-1:0] sum_o
);
`ifdef NN_BEHAV                              // the FPGA's carry chain is faster than any prefix tree
  assign sum_o = a_i + b_i + W'(cin_i);
`else
  localparam int L = $clog2(W);
  for (genvar l = 0; l <= L + 1; l++) begin : g_lv
    /* verilator lint_off UNUSEDSIGNAL */
    (* keep *) logic [W-1:0] g, p;         // carry out of the span ending here, if generated / passed on
    /* verilator lint_on UNUSEDSIGNAL */
    if (l == 0) begin : g_in
      assign p = a_i ^ b_i;
      assign g = {a_i[W-1:1] & b_i[W-1:1], (a_i[0] & b_i[0]) | (p[0] & cin_i)};
    end else begin : g_l
      localparam int D = (l == 1 || l == L + 1) ? 1 : 1 << (l - 1);
      for (genvar i = 0; i < W; i++) begin : g_bit
        if (i >= D && ((l <= L) ? i % 2 == 1 : i % 2 == 0)) begin : g_merge
          assign g[i] = g_lv[l-1].g[i] | (g_lv[l-1].p[i] & g_lv[l-1].g[i-D]);
          assign p[i] = g_lv[l-1].p[i] & g_lv[l-1].p[i-D];
        end else begin : g_pass
          assign g[i] = g_lv[l-1].g[i];
          assign p[i] = g_lv[l-1].p[i];
        end
      end
    end
  end
  assign sum_o = g_lv[0].p ^ {g_lv[L+1].g[W-2:0], cin_i};
`endif
endmodule


// The same, as small as it gets: one inverting gate per bit in the carry chain,
// alternately AND-OR and OR-AND, so no inverters. (* keep *) as above.
module nn_rca #(
    parameter int W = 16
) (
    input  logic [W-1:0] a_i, b_i,
    output logic [W-1:0] sum_o,
    output logic         c_o                 // carry out (W even)
);
`ifdef NN_BEHAV
  assign {c_o, sum_o} = {1'b0, a_i} + {1'b0, b_i};
`else
  /* verilator lint_off UNUSEDSIGNAL */
  /* verilator lint_off UNOPTFLAT */
  (* keep *) logic [W:0] c;                  // carry into bit i; inverted for odd i
  /* verilator lint_on UNOPTFLAT */
  /* verilator lint_on UNUSEDSIGNAL */
  assign c[0] = 1'b0;
  assign c_o  = c[W];
  for (genvar i = 0; i < W; i++) begin : g_bit
    logic x;
    assign x = a_i[i] ^ b_i[i];
    if (i % 2 == 0) begin : g_even
      assign c[i+1]   = !((a_i[i] & b_i[i]) | ((a_i[i] | b_i[i]) & c[i]));
      assign sum_o[i] = x ^ c[i];
    end else begin : g_odd
      assign c[i+1]   = !(!(a_i[i] & b_i[i]) & (!(a_i[i] | b_i[i]) | c[i]));
      assign sum_o[i] = !(x ^ c[i]);
    end
  end
`endif
endmodule

// 24-bit a plus signed 17-bit b. The top 8 bits only go up or down by one, or
// stay: their carries are ready before the low half's carry arrives.
module nn_accadd (
    input  logic [23:0] a_i,
    input  logic [16:0] b_i,
    output logic [23:0] sum_o
);
`ifdef NN_FAST_SIM
  assign sum_o = a_i + 24'($signed(b_i));
`else
  logic       c, e;
  logic [7:0] f, up;                         // up[i]: a change reaches bit 16 + i
  nn_rca #(.W(16)) u_lo (.a_i(a_i[15:0]), .b_i(b_i[15:0]), .sum_o(sum_o[15:0]), .c_o(c));
  assign f = a_i[23:16] ^ {8{b_i[16]}};      // +1: all lower bits 1; -1: all 0
  always_comb begin
    up = '1;
    for (int i = 1; i < 8; i++) for (int j = 0; j < i; j++) up[i] &= f[j];
  end
  (* keep *) logic e_k;
  assign e   = c ^ b_i[16];
  assign e_k = e;
  assign sum_o[23:16] = a_i[23:16] ^ (up & {8{e_k}});
`endif
endmodule

// Full and half adder: the library's cells with NN_CLKGATE.
module nn_fa (
    input  logic a_i, b_i, c_i,
    output logic s_o, c_o
);
`ifdef NN_CLKGATE
  sky130_fd_sc_hd__fa_1 u_fa (.A(a_i), .B(b_i), .CIN(c_i), .SUM(s_o), .COUT(c_o));
`else
  assign {c_o, s_o} = 2'(a_i) + 2'(b_i) + 2'(c_i);
`endif
endmodule

// Adds bits of different weights: N bits (per column j) in_i[j][N-1:0] of weight 2^j and
// the constant C, into s_o + c_o (modulo 2^W). Dadda's scheme: each layer
// brings the highest column down to the next of 28, 19, 13, 9, 6, 4, 3, 2 with as few adders as
// possible. Late inputs belong at a column's high indices, they enter last.
// REG = 9, 6, 4 or 3: a register where the columns have come down to that height, loaded with en_i;
// s_o and c_o are then a cycle later. One register anywhere in the tree, instead of finished partial sums.
module nn_heap #(
    parameter int W = 17,
    parameter int H = 9,                     // highest column, constant included (at most 42)
    parameter logic [6*W-1:0] N = '0,        // 6 bits per column
    parameter logic [W-1:0]   C = '0,
    parameter int REG = 0
) (
    /* verilator lint_off UNUSEDSIGNAL */    // clock and enable: REG only; bits above N
    input  logic                clk_i, en_i,
    input  logic [W-1:0][H-1:0] in_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [W-1:0]        s_o, c_o
);
`ifdef NN_BEHAV
  logic [W-1:0] s;
  always_comb begin
    s = C;
    for (int j = 0; j < W; j++)
      for (int i = 0; i < H; i++) if (i < int'(N[6*j +: 6])) s = s + (W'(in_i[j][i]) << j);
  end
  if (REG != 0) begin : g_reg
    nn_reg #(.W(W)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(s), .q_o(s_o));
  end else begin : g_comb
    assign s_o = s;
  end
  assign c_o = '0;
`else
  function automatic int target(input int l);  // height after layer l counted from the last (0)
    target = (l == 0) ? 2 : (l == 1) ? 3 : (l == 2) ? 4 : (l == 3) ? 6 : (l == 4) ? 9 : (l == 5) ? 13 : (l == 6) ? 19 : 28;
  endfunction
  localparam int LV = (H <= 3) ? 1 : (H <= 4) ? 2 : (H <= 6) ? 3 : (H <= 9) ? 4 : (H <= 13) ? 5 : (H <= 19) ? 6 : (H <= 28) ? 7 : 8;
  // For layer l and column j, 6 bits each at 24*(W*l + j): the column's height
  // before the layer, the half adders in it (0 or 1), the full adders, and the
  // carries that enter from column j-1. One table: Yosys is slow at functions.
  function automatic logic [24*W*LV-1:0] plan();
    logic [W*6-1:0] m;
    int ci, ex, h, f, a;
    m = '0;
    for (int i = 0; i < W; i++) m[6*i +: 6] = N[6*i +: 6] + 6'(C[i]);
    for (int k = 0; k < LV; k++) begin
      ci = 0;
      for (int i = 0; i < W; i++) begin
        h  = int'({26'b0, m[6*i +: 6]});
        ex = h + ci - target(LV - 1 - k);
        f  = (ex > 0) ? ex / 2 : 0;
        a  = (ex > 0) ? ex % 2 : 0;
        plan[24*(W*k + i) +: 24] = {6'(ci), 6'(f), 6'(a), 6'(h)};
        m[6*i +: 6] = 6'(h + ci - 2*f - a);
        ci = f + a;
      end
    end
  endfunction
  localparam logic [24*W*LV-1:0] PLAN = plan();
  localparam int M = H + 1;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [W*M-1:0] t0;                        // the bits before the first layer, M per column: the constant first
  /* verilator lint_on UNUSEDSIGNAL */
  for (genvar j = 0; j < W; j++) begin : g_in
    localparam int NI = int'(N[6*j +: 6]), K = int'(C[j]);
    if (K == 1) assign t0[M*j] = 1'b1;
    if (NI > 0) assign t0[M*j + K +: NI] = in_i[j][NI-1:0];
    if (NI + K < M) assign t0[M*j + K + NI +: M - NI - K] = '0;
  end
  for (genvar l = 0; l < LV; l++) begin : g_lv
    /* verilator lint_off UNUSEDSIGNAL */
    logic [W*M-1:0] t, n;                    // before and after layer l
    /* verilator lint_on UNUSEDSIGNAL */
    if (l == 0) begin : g_first
      assign t = t0;
    end else if (REG != 0 && target(LV - l) == REG) begin : g_reg
      localparam int GC = 64 / REG;          // columns per clock gate; bits that are always 0 cost nothing
      for (genvar j = 0; j < W; j += GC) begin : g_r
        localparam int B = M * ((W - j < GC) ? W - j : GC);
        nn_reg #(.W(B)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(g_lv[l-1].n[M*j +: B]), .q_o(t[M*j +: B]));
      end
    end else begin : g_wire
      assign t = g_lv[l-1].n;
    end
    nn_heap_layer #(.W(W), .M(M), .PLAN(PLAN[24*W*l +: 24*W]), .C((l == 0) ? C : '0)) u_l (.t_i(t), .n_o(n));
  end
  for (genvar j = 0; j < W; j++) begin : g_out
    assign s_o[j] = g_lv[LV-1].n[M*j];
    assign c_o[j] = g_lv[LV-1].n[M*j + 1];
  end
`endif
endmodule

// One layer of nn_heap. A module of its own only because Yosys takes minutes over one large generate loop.
module nn_heap_layer #(
    parameter int W = 17,
    parameter int M = 10,
    parameter logic [24*W-1:0] PLAN = '0,    // per column: carries in, full adders, half adders, height
    parameter logic [W-1:0]    C = '0        // bit 0 of these columns is a constant 1
) (
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [W*M-1:0] t_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [W*M-1:0] n_o
);
  /* verilator lint_off UNUSEDSIGNAL */
  /* verilator lint_off UNDRIVEN */
  logic [W*M-1:0] cy;                        // the carries, by column of origin
  /* verilator lint_on UNDRIVEN */
  /* verilator lint_on UNUSEDSIGNAL */
  for (genvar j = 0; j < W; j++) begin : g_col
    localparam logic [23:0] PL = PLAN[24*j +: 24];
    localparam int NB = int'(PL[5:0]), HA = int'(PL[11:6]), FA = int'(PL[17:12]), CI = int'(PL[23:18]);
    localparam int NX = NB - 3*FA - 2*HA;    // bits that pass through
    localparam int CO = FA + HA;
    localparam int NO = CO + CI + NX;        // the column's height after the layer
    /* verilator lint_off UNUSEDSIGNAL */
    logic [M-1:0] t;
    /* verilator lint_on UNUSEDSIGNAL */
    assign t = t_i[M*j +: M];
    for (genvar i = 0; i < FA; i++) begin : g_fa
      if (i == 0 && C[j]) begin : g_c        // a + b + 1
        assign n_o[M*j] = !(t[1] ^ t[2]);
        assign cy[M*j]  = t[1] | t[2];
      end else begin : g_f
        nn_fa u_fa (.a_i(t[3*i]), .b_i(t[3*i + 1]), .c_i(t[3*i + 2]), .s_o(n_o[M*j + i]), .c_o(cy[M*j + i]));
      end
    end
    if (HA == 1) begin : g_ha
      assign n_o[M*j + FA] = t[3*FA] ^ t[3*FA + 1];
      assign cy[M*j + FA]  = t[3*FA] & t[3*FA + 1];
    end
    if (CI > 0) begin : g_ci
      assign n_o[M*j + CO +: CI] = cy[M*(j - 1) +: CI];
    end
    if (NX > 0) begin : g_nx
      assign n_o[M*j + CO + CI +: NX] = t[NB-1 -: NX];
    end
    if (NO < M) begin : g_z
      assign n_o[M*j + NO +: M - NO] = '0;
    end
  end
endmodule



// A word of storage that is written rarely. With NN_CLKGATE it is latches, a
// quarter smaller than flip-flops: open in the first half of the cycle after
// en_i, when dq_i, d_i a cycle later from a register, holds still. Without, a
// register that takes d_i. The same to the outside: q_o has the value from the
// cycle after en_i.
module nn_lat #(
    parameter int W = 32
) (
    input  logic         clk_i,
    input  logic         en_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [W-1:0] d_i, dq_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [W-1:0] q_o
);
`ifdef NN_CLKGATE
  logic gclk;
  nn_clkgate u_cg (.clk_i(clk_i), .en_i(en_i), .clk_o(gclk));
  for (genvar i = 0; i < W; i++) begin : g_b
    sky130_fd_sc_hd__dlxtp_1 u_l (.D(dq_i[i]), .GATE(gclk), .Q(q_o[i]));
  end
`else
  always_ff @(posedge clk_i) if (en_i) q_o <= d_i;
`endif
endmodule

// Multiplexers out of the library's 4-to-1 cell (NN_CLKGATE).
module nn_mux4 #(
    parameter int W = 32
) (
    input  logic [3:0][W-1:0] d_i,
    input  logic [1:0]        sel_i,
    output logic [W-1:0]      q_o
);
`ifdef NN_CLKGATE
  for (genvar i = 0; i < W; i++) begin : g_b
    sky130_fd_sc_hd__mux4_1 u_m (.A0(d_i[0][i]), .A1(d_i[1][i]), .A2(d_i[2][i]), .A3(d_i[3][i]),
                                 .S0(sel_i[0]), .S1(sel_i[1]), .X(q_o[i]));
  end
`else
  assign q_o = d_i[sel_i];
`endif
endmodule

module nn_mux16 #(
    parameter int W = 32
) (
    input  logic [15:0][W-1:0] d_i,
    input  logic [3:0]         sel_i,
    output logic [W-1:0]       q_o
);
  logic [3:0][W-1:0] m;
  for (genvar i = 0; i < 4; i++) begin : g_m
    nn_mux4 #(.W(W)) u_m (.d_i(d_i[4*i +: 4]), .sel_i(sel_i[1:0]), .q_o(m[i]));
  end
  nn_mux4 #(.W(W)) u_o (.d_i(m), .sel_i(sel_i[3:2]), .q_o(q_o));
endmodule
