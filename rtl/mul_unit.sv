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
// FINAL_LATE=1 adds a third stage: the final carry-propagate add (and the
// hi/lo select) moves to WB, so result_o is ready one cycle later. The
// ASIC core uses this with LOAD_FMT_WB: in the routed layout, stage 2 plus
// the result mux into the MEM/WB register took 6.2ns at TT against the
// 5.6ns cycle (2026-12-20).
//
// TILED=1 (ASIC): one compressor tree (nn_heap) over the bits of all 33 partial products,
// built from the library's full adders, with the EX/MEM register where nine bits per column
// are left, and one Kogge-Stone add at the end. Signs: the operands are taken as 33 bits,
// the 33rd being the sign or 0; the products with exactly one of these count negative, so they
// are inverted and a constant corrects for it (Baugh-Wooley).
// Until 2026-12-29 it was sixteen 8x8 tiles, each reduced to a sum and a carry of its own, and
// word-wide carry-save layers: 28% larger at the same stage-1 delay (71,500 against 51,200um2 alone).
//
// TILED=0 (FPGA, and simulation of whole programs): four 17x17 multiplies, see below.
`ifdef NN_FAST_SIM
`define NN_BEHAV
`endif
`ifdef NN_FPGA
`define NN_BEHAV
`endif
module mul_unit #(
    parameter bit TILED      = 1'b1,
    parameter bit FINAL_LATE = 1'b0
) (
    input  logic        clk_i,
    /* verilator lint_off UNUSEDSIGNAL */   // NN_CLKGATE and TILED only
    input  logic        en_i,   // a multiply is in stage 1; else its registers may keep their value
    /* verilator lint_on UNUSEDSIGNAL */
    // Stage 1 (EX)
    input  logic [31:0] a_i,
    input  logic [31:0] b_i,
    // Second copies of the same operands (TILED only; tie to a_i/b_i if
    // there are none): tiles with j >= 2 take a from a2_i, tiles with
    // i >= 2 take b from b2_i, so each copy's bits drive half the tiles.
    // Measured 2026-12-20: with one copy, each operand bit fanned out to
    // ~33 gates and its buffer tree cost ~1.2ns of the TT stage-1 path.
    /* verilator lint_off UNUSEDSIGNAL */   // TILED only
    input  logic [31:0] a2_i,
    input  logic [31:0] b2_i,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic        a_signed_i,
    input  logic        b_signed_i,
    input  logic        hi_i,
    // Stage 2 (MEM), or stage 3 (WB) with FINAL_LATE
    output logic [31:0] result_o
);

  logic        hi_q, hi_out;
  logic [63:0] product;

  always_ff @(posedge clk_i) hi_q <= hi_i;
  if (FINAL_LATE) begin : g_hi_late
    logic hi_q2;
    always_ff @(posedge clk_i) hi_q2 <= hi_q;
    assign hi_out = hi_q2;
  end else begin : g_hi
    assign hi_out = hi_q;
  end

  /* verilator lint_off UNUSEDSIGNAL */
  /* verilator lint_off UNDRIVEN */
  logic [63:0][32:0] pp;                     // TREE: the partial products' bits, by column
  /* verilator lint_on UNDRIVEN */
  /* verilator lint_on UNUSEDSIGNAL */
  // Partial-product bits per column, for the tree.
  function automatic logic [383:0] cnt();
    for (int b = 0; b < 64; b++) cnt[6*b +: 6] = (b < 33) ? 6'(b + 1) : 6'(65 - b);
  endfunction
`ifdef NN_BEHAV
  localparam bit TREE = 1'b0;
`else
  localparam bit TREE = TILED;
`endif
  if (TREE) begin : g_tiled
    // Column b holds x[i] * y[b-i]. The upper half of each operand's rows uses the second copies.
    logic a32, b32, en_q;
    assign a32 = a_signed_i & a_i[31];
    assign b32 = b_signed_i & b_i[31];
    always_ff @(posedge clk_i) en_q <= en_i;
    for (genvar b = 0; b < 64; b++) begin : g_col
      localparam int I0 = (b > 32) ? b - 32 : 0;
      for (genvar k = 0; k < 33; k++) begin : g_t
        localparam int I = I0 + k, J = b - I;
        if (I > 32 || J < 0) assign pp[b][k] = 1'b0;
        else begin : g_and
          logic x, y;
          assign x = (I == 32) ? a32 : (J >= 16) ? a2_i[I % 32] : a_i[I % 32];
          assign y = (J == 32) ? b32 : (I >= 16) ? b2_i[J % 32] : b_i[J % 32];
          assign pp[b][k] = (x && y) ^ ((I == 32) != (J == 32));
        end
      end
    end
    logic [2*64-1:0] r2;
    nn_heap #(.W(64), .H(33), .N(cnt()), .C(64'h2_0000_0000), .REG(9)) u_heap (
        .clk_i(clk_i), .en_i(en_i), .in_i(pp), .s_o(r2[63:0]), .c_o(r2[127:64]));
    // FINAL_LATE: MEM/WB boundary, the last sum/carry pair.
    logic [2*64-1:0] r2_add;
    if (FINAL_LATE) begin : g_r2_q
      logic [2*64-1:0] r2_q;
      nn_regw #(.W(128)) u_r (.clk_i(clk_i), .en_i(en_q), .d_i(r2), .q_o(r2_q));
      assign r2_add = r2_q;
    end else begin : g_r2
      assign r2_add = r2;
    end
    logic sum_unused_cout;
    ks_adder #(.W(64), .FAST(1'b1)) u_final (
        .a_i(r2_add[63:0]), .b_i(r2_add[127:64]), .cin_i(1'b0), .sum_o(product), .cout_o(sum_unused_cout));
  end else begin : g_dsp
    // Split into four 17x17 signed multiplies, one DSP48 each (no DSP
    // cascade inside a cycle): with an operand as hi * 2^16 + lo (hi the
    // top 16 bits plus the sign or zero extension bit, 17 bits signed; lo
    // the bottom 16 bits, zero-extended to 17),
    //   a * b = ah*bh * 2^32 + (ah*bl + al*bh) * 2^16 + al*bl.
    // The four products are registered at the EX/MEM boundary (Vivado
    // puts them in the DSPs' M registers) and added in fabric in MEM. A
    // single 33x33 `*` became four chained DSPs in one cycle: 6.2ns
    // against the 5.56ns 180MHz cycle (Vivado, 2026-12-20).
    logic signed [16:0] ah, al, bh, bl;
    assign ah = {a_signed_i & a_i[31], a_i[31:16]};
    assign al = {1'b0, a_i[15:0]};
    assign bh = {b_signed_i & b_i[31], b_i[31:16]};
    assign bl = {1'b0, b_i[15:0]};
    // p_hh only matters mod 2^32 (it is shifted up 32), and p_ll < 2^32.
    logic signed [33:0] p_hl, p_lh;
    logic        [31:0] p_hh, p_ll;
    always_ff @(posedge clk_i) begin
      p_hh <= 32'(ah * bh);
      p_hl <= ah * bl;
      p_lh <= al * bh;
      p_ll <= 32'(al * bl);
    end
    // al*bl is non-negative and below 2^32, so ah*bh * 2^32 + al*bl is a
    // concatenation, and the low 16 bits need no add: two chained adds
    // (35 then 48 bits) instead of three 64-bit ones -- at 170MHz the
    // three-add version missed by 0.29ns (Vivado, 2026-12-20).
    logic [34:0] p_mid;
    logic [47:0] sum_hi;
    logic [63:0] sum_dsp;
    assign p_mid   = 35'(p_hl) + 35'(p_lh);
    assign sum_hi  = {p_hh, p_ll[31:16]} + 48'(signed'(p_mid));
    assign sum_dsp = {sum_hi, p_ll[15:0]};
    if (FINAL_LATE) begin : g_sum_q
      always_ff @(posedge clk_i) product <= sum_dsp;
    end else begin : g_sum
      assign product = sum_dsp;
    end
  end

  assign result_o = hi_out ? product[63:32] : product[31:0];

endmodule
