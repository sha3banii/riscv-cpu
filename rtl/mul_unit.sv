`timescale 1ns / 1ps

// Two-stage 32x32 multiplier for the M extension: MUL, MULH, MULHSU,
// MULHU. Stage 1 runs in EX and ends in internal registers; stage 2 runs
// in MEM and drives result_o combinationally, so the result is ready at
// the same point a load's data is (the core treats both as "late"
// results; see core_pipelined.sv).
//
//   a_signed_i / b_signed_i: treat that operand as two's complement
//     (MUL: either; MULH: both 1; MULHSU: a 1, b 0; MULHU: both 0).
//   hi_i: return product[63:32] (MULH*) instead of product[31:0] (MUL).
//
// TILED=1 (ASIC): long multiplication with bytes as digits. Each operand
// is split into four bytes, and the product is the sum of the sixteen
// byte-by-byte products, each shifted left by (i + j) bytes:
//
//   A * B = sum over i, j of  A[i] * B[j] * 256^(i+j)
//
// The bytes are unsigned, so this is the unsigned product; signed
// operands are handled by a correction term (see below). No carry chain
// is used until the very end: each byte product stays a sum/carry pair
// (mul8x8_cs), and all 35 terms (32 from the tiles, two corrections, one
// constant) go through a carry-save (Wallace) tree -- three layers in
// stage 1, five in stage 2 -- before one Kogge-Stone add.
//
// Measured standalone (asic/unit_timing, sky130 hd, no wires or buffering,
// 2026-12-20): stage 1 4.66ns TT / 9.26ns SS, stage 2 4.37ns TT / 8.57ns
// SS, against the core's 5.6ns TT / 14.4ns SS cycle. Stage 1's worst path
// spends 1.5ns on one unbuffered operand bit driving 81 gates, which the
// real flow's buffering shortens. A first version built with `*` and
// chained adds measured 8.6ns / 10.1ns per stage at TT.
//
// The sixteen byte multipliers are deliberately separate: the four with
// i == j are the terms of a 4-way INT8 dot product, which a later dot4
// instruction can reuse (docs/gemm_accelerator_scope.md).
//
// TILED=0 (FPGA): a plain 33x33 signed `*`, which Vivado maps to DSP48
// blocks, registered at the stage boundary.
module mul_unit #(
    parameter bit TILED = 1'b1
) (
    input  logic        clk_i,
    // Stage 1 (EX)
    input  logic [31:0] a_i,
    input  logic [31:0] b_i,
    input  logic        a_signed_i,
    input  logic        b_signed_i,
    input  logic        hi_i,
    // Stage 2 (MEM)
    output logic [31:0] result_o
);

  logic        hi_q;
  logic [63:0] product;

  always_ff @(posedge clk_i) hi_q <= hi_i;

  if (TILED) begin : g_tiled
    // Unsigned byte digits: product of the unsigned 32-bit values is the
    // sum of the sixteen byte products, tile (i, j) shifted i + j bytes.
    // Each tile is an 8x8 AND array (8 rows) reduced to a sum/carry pair
    // by a 4-layer carry-save tree (mul8x8_cs), so no carry propagates in
    // stage 1 at all.
    logic [16*2*64-1:0] terms1;   // 32 terms: each tile's sum and carry, shifted
    for (genvar i = 0; i < 4; i++) begin : g_ti
      for (genvar j = 0; j < 4; j++) begin : g_tj
        logic [15:0] ts, tc;
        mul8x8_cs u_tile (.a_i(a_i[8*i +: 8]), .b_i(b_i[8*j +: 8]), .sum_o(ts), .carry_o(tc));
        assign terms1[64*(2*(4*i + j))     +: 64] = 64'(ts) << (8 * (i + j));
        assign terms1[64*(2*(4*i + j) + 1) +: 64] = 64'(tc) << (8 * (i + j));
      end
    end

    // Signs: if an operand is signed and negative, its true value is the
    // unsigned value minus 2^32, so the product needs  - 2^32 * (other
    // operand, unsigned)  for each such operand (the 2^64 cross term
    // vanishes mod 2^64). Subtracting x is adding ~x + 1; with the
    // correction 0 that is ~0 + 1 = 0, so both terms are always added and
    // the two "+1"s become the constant term 2.
    logic [63:0] corr_a, corr_b;
    assign corr_a = (a_signed_i & a_i[31]) ? {b_i, 32'b0} : 64'b0;
    assign corr_b = (b_signed_i & b_i[31]) ? {a_i, 32'b0} : 64'b0;

    // 35 terms -> 11 in stage 1 (three carry-save layers: 35 -> 24 -> 16
    // -> 11), registered; 11 -> 2 in stage 2 (five layers), then one
    // Kogge-Stone add. The split balances the stages: stage 1 also has
    // the core's operand forwarding in front of it.
    logic [35*64-1:0] terms_s1;
    assign terms_s1 = {64'd2, ~corr_b, ~corr_a, terms1};
    logic [24*64-1:0] r24;
    logic [16*64-1:0] r16;
    logic [11*64-1:0] r11, r11_q;
    csa_layer #(.N(35)) u_l1 (.in_i(terms_s1), .out_o(r24));
    csa_layer #(.N(24)) u_l2 (.in_i(r24), .out_o(r16));
    csa_layer #(.N(16)) u_l3 (.in_i(r16), .out_o(r11));

    // EX/MEM boundary: eleven partial sums.
    always_ff @(posedge clk_i) r11_q <= r11;

    logic [8*64-1:0] r8;
    logic [6*64-1:0] r6;
    logic [4*64-1:0] r4;
    logic [3*64-1:0] r3;
    logic [2*64-1:0] r2;
    csa_layer #(.N(11)) u_l4 (.in_i(r11_q), .out_o(r8));
    csa_layer #(.N(8)) u_l5 (.in_i(r8), .out_o(r6));
    csa_layer #(.N(6)) u_l6 (.in_i(r6), .out_o(r4));
    csa_layer #(.N(4)) u_l7 (.in_i(r4), .out_o(r3));
    csa_layer #(.N(3)) u_l8 (.in_i(r3), .out_o(r2));
    logic sum_unused_cout;
    ks_adder #(.W(64), .FAST(1'b1)) u_final (
        .a_i(r2[63:0]), .b_i(r2[127:64]), .cin_i(1'b0), .sum_o(product), .cout_o(sum_unused_cout));
  end else begin : g_dsp
    logic signed [32:0] a33, b33;
    logic [63:0] p_q;   // a 32x32 product (with signs) always fits in 64 bits
    assign a33 = {a_signed_i & a_i[31], a_i};
    assign b33 = {b_signed_i & b_i[31], b_i};
    always_ff @(posedge clk_i) p_q <= 64'(a33 * b33);
    assign product = p_q;
  end

  assign result_o = hi_q ? product[63:32] : product[31:0];

endmodule


// One layer of a carry-save (Wallace) tree: N 64-bit terms in, groups of
// three replaced by a sum and a carry (x + y + z == s + c mod 2^64, one
// full adder per bit, no carry propagation), leftover terms passed
// through: N - N/3 terms out.
module csa_layer #(
    parameter int N = 3
) (
    input  logic [N*64-1:0]           in_i,
    output logic [(N - N/3)*64-1:0]   out_o
);
  localparam int G = N / 3;
  for (genvar g = 0; g < G; g++) begin : g_fa
    logic [63:0] x, y, z;
    assign x = in_i[64*(3*g)     +: 64];
    assign y = in_i[64*(3*g + 1) +: 64];
    assign z = in_i[64*(3*g + 2) +: 64];
    assign out_o[64*(2*g)     +: 64] = x ^ y ^ z;
    assign out_o[64*(2*g + 1) +: 64] = ((x & y) | (x & z) | (y & z)) << 1;
  end
  for (genvar r = 0; r < N - 3*G; r++) begin : g_pass
    assign out_o[64*(2*G + r) +: 64] = in_i[64*(3*G + r) +: 64];
  end
endmodule

// Unsigned 8x8 multiply left as a carry-save pair (product = sum_o +
// carry_o mod 2^16): eight AND rows, reduced 8 -> 6 -> 4 -> 3 -> 2.
module mul8x8_cs (
    input  logic [7:0]  a_i,
    input  logic [7:0]  b_i,
    output logic [15:0] sum_o,
    output logic [15:0] carry_o
);
  logic [15:0] row [8];
  for (genvar k = 0; k < 8; k++) begin : g_row
    assign row[k] = b_i[k] ? (16'(a_i) << k) : 16'b0;
  end
  function automatic logic [31:0] fa3(logic [15:0] x, logic [15:0] y, logic [15:0] z);
    fa3 = {x ^ y ^ z, ((x & y) | (x & z) | (y & z)) << 1};
  endfunction
  logic [15:0] s1a, c1a, s1b, c1b, s2a, c2a, s3, c3;
  assign {s1a, c1a} = fa3(row[0], row[1], row[2]);   // 8 -> 6: s1a c1a s1b c1b r6 r7
  assign {s1b, c1b} = fa3(row[3], row[4], row[5]);
  logic [15:0] s2b, c2b;
  assign {s2a, c2a} = fa3(s1a, c1a, s1b);            // 6 -> 4: s2a c2a s2b c2b
  assign {s2b, c2b} = fa3(c1b, row[6], row[7]);
  assign {s3, c3}   = fa3(s2a, c2a, s2b);            // 4 -> 3: s3 c3 c2b
  assign {sum_o, carry_o} = fa3(s3, c3, c2b);        // 3 -> 2
endmodule
