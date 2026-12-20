`timescale 1ns / 1ps

// Checks div_unit (both FAST settings, in lockstep) against the RISC-V
// spec's DIV/DIVU/REM/REMU, including divide by zero and -2^31 / -1:
// every pair from a list of edge values, then random operands (biased so
// small divisors and equal-magnitude operands show up). Each divide is
// started on the first idle cycle, so back-to-back divides are covered;
// done_o must come exactly 35 edges after the start edge (36 cycles in
// EX counting the start cycle), with busy_o high in between.
module tb_div_unit;

  logic clk = 0;
  initial forever #5 clk = ~clk;
  logic rst_n = 0;

  logic [31:0] a, b;
  logic        sg, rm, start = 0;
  logic        busy_f, done_f, busy_s, done_s;
  logic [31:0] r_f, r_s;

  div_unit #(.FAST(1'b1)) u_fast (.clk_i(clk), .rst_ni(rst_n), .start_i(start), .a_i(a), .b_i(b),
                                  .signed_i(sg), .rem_i(rm), .busy_o(busy_f), .done_o(done_f), .result_o(r_f));
  div_unit #(.FAST(1'b0)) u_slow (.clk_i(clk), .rst_ni(rst_n), .start_i(start), .a_i(a), .b_i(b),
                                  .signed_i(sg), .rem_i(rm), .busy_o(busy_s), .done_o(done_s), .result_o(r_s));

  // The ISA's definition (RISC-V unprivileged spec, M chapter, table of
  // division special cases).
  function automatic logic [31:0] ref_div(logic [31:0] x, logic [31:0] y, logic s, logic r);
    if (y == 0) return r ? x : 32'hFFFFFFFF;
    if (s && x == 32'h80000000 && y == 32'hFFFFFFFF) return r ? 32'h0 : 32'h80000000;
    if (s) return r ? 32'($signed(x) % $signed(y)) : 32'($signed(x) / $signed(y));
    return r ? x % y : x / y;
  endfunction

  localparam int NE = 16;
  logic [31:0] edges [NE] = '{32'h0, 32'h1, 32'hFFFFFFFF, 32'h80000000, 32'h7FFFFFFF,
                              32'h80000001, 32'hFFFFFFFE, 32'h2, 32'h3, 32'h0000FFFF,
                              32'hFFFF0000, 32'hAAAAAAAA, 32'h55555555, 32'h00010000,
                              32'hFFFFFFF9, 32'h7};
  int errors = 0, checks = 0;
  string names [4] = '{"DIV", "DIVU", "REM", "REMU"};

  task automatic run(logic [31:0] x, logic [31:0] y, int op);
    logic [31:0] exp;
    int lat;
    @(negedge clk);
    a = x; b = y; sg = (op == 0 || op == 2); rm = (op >= 2); start = 1;
    @(negedge clk);
    start = 0;
    a = $urandom; b = $urandom;   // operands must have been captured
    exp = ref_div(x, y, (op == 0 || op == 2), (op >= 2));
    lat = 1;
    while (!done_f) begin
      if (!busy_f || busy_s !== busy_f || done_s !== done_f) begin
        $display("FAIL handshake: %s %h %h at cycle %0d", names[op], x, y, lat); errors++; return;
      end
      @(negedge clk); lat++;
    end
    checks++;
    if (lat != 35 || !done_s || r_f !== exp || r_s !== exp) begin
      if (errors < 20)
        $display("FAIL %s %h / %h: expected %h, fast %h, slow %h, latency %0d", names[op], x, y, exp, r_f, r_s, lat);
      errors++;
    end
  endtask

  initial begin
    repeat (2) @(negedge clk);
    rst_n = 1;
    for (int i = 0; i < NE; i++)
      for (int j = 0; j < NE; j++)
        for (int op = 0; op < 4; op++)
          run(edges[i], edges[j], op);
    for (int n = 0; n < 40000; n++) begin
      logic [31:0] x, y;
      x = $urandom;
      case ($urandom % 4)
        0: y = $urandom;
        1: y = $urandom % 16;                   // small, incl. 0
        2: y = x ^ ($urandom % 4);              // about equal
        default: y = -($urandom % 16);          // small negative
      endcase
      run(x, y, $urandom % 4);
    end
    $display("%0d checks", checks);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
