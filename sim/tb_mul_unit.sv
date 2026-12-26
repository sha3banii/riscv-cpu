`timescale 1ns / 1ps

// Checks mul_unit (both TILED settings) against a reference 33x33 signed
// multiply for MUL, MULH, MULHSU and MULHU: every pair from a list of edge
// values (0, 1, -1, the 32-bit extremes, single bits, alternating
// patterns), then random operands, a new operation every cycle so the
// two pipeline stages always hold different operations. The result for
// the operation presented at edge N is checked after edge N+1 (N+2 with
// -GLATE=1, which tests mul_unit's FINAL_LATE three-stage version).
module tb_mul_unit #(parameter int LATE = 0);

  logic clk = 0;
  initial forever #5 clk = ~clk;

  logic [31:0] a, b;
  logic        as, bs, hi;
  logic [31:0] r_tiled, r_dsp;

  mul_unit #(.TILED(1'b1), .FINAL_LATE(LATE != 0)) u_tiled (.clk_i(clk), .en_i(1'b1), .a_i(a), .b_i(b), .a2_i(a), .b2_i(b), .a_signed_i(as),
                                    .b_signed_i(bs), .hi_i(hi), .result_o(r_tiled));
  mul_unit #(.TILED(1'b0), .FINAL_LATE(LATE != 0)) u_dsp   (.clk_i(clk), .en_i(1'b1), .a_i(a), .b_i(b), .a2_i(a), .b2_i(b), .a_signed_i(as),
                                    .b_signed_i(bs), .hi_i(hi), .result_o(r_dsp));

  function automatic logic [31:0] ref_mul(logic [31:0] x, logic [31:0] y,
                                          logic xs, logic ys, logic h);
    logic [63:0] p;
    p = 64'($signed({xs & x[31], x}) * $signed({ys & y[31], y}));
    return h ? p[63:32] : p[31:0];
  endfunction

  localparam int NE = 14;
  logic [31:0] edges [NE] = '{32'h0, 32'h1, 32'hFFFFFFFF, 32'h80000000, 32'h7FFFFFFF,
                              32'h80000001, 32'hFFFFFFFE, 32'h00000002, 32'h0000FFFF,
                              32'hFFFF0000, 32'hAAAAAAAA, 32'h55555555, 32'h00800000,
                              32'h000000FF};

  int errors = 0, checks = 0;
  logic [31:0] exp_q, exp_q2, exp_chk;
  logic        have_q = 0, have_q2 = 0, have_chk;
  string       op_q, op_q2, op_chk;

  // Present one operation; check the previous one (whose result is now on
  // result_o) just before the edge that presents the next.
  task automatic issue(logic [31:0] x, logic [31:0] y, int op);
    logic xs, ys, h;
    string name;
    case (op)
      0: begin xs = 1; ys = 1; h = 0; name = "MUL";    end
      1: begin xs = 1; ys = 1; h = 1; name = "MULH";   end
      2: begin xs = 1; ys = 0; h = 1; name = "MULHSU"; end
      default: begin xs = 0; ys = 0; h = 1; name = "MULHU"; end
    endcase
    @(negedge clk);
    exp_chk  = (LATE != 0) ? exp_q2  : exp_q;
    have_chk = (LATE != 0) ? have_q2 : have_q;
    op_chk   = (LATE != 0) ? op_q2   : op_q;
    if (have_chk) begin
      checks++;
      if (r_tiled !== exp_chk || r_dsp !== exp_chk) begin
        if (errors < 20)
          $display("FAIL %s: expected %h, tiled %h, dsp %h", op_chk, exp_chk, r_tiled, r_dsp);
        errors++;
      end
    end
    a = x; b = y; as = xs; bs = ys; hi = h;
    @(posedge clk);
    exp_q2 = exp_q; op_q2 = op_q; have_q2 = have_q;
    exp_q = ref_mul(x, y, xs, ys, h); op_q = name; have_q = 1;
  endtask

  initial begin
    for (int i = 0; i < NE; i++)
      for (int j = 0; j < NE; j++)
        for (int op = 0; op < 4; op++)
          issue(edges[i], edges[j], op);
    for (int n = 0; n < 200000; n++)
      issue($urandom, $urandom, $urandom % 4);
    issue(0, 0, 0);   // flush the last real check(s)
    issue(0, 0, 0);
    $display("%0d checks", checks);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
