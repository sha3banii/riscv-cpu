`timescale 1ns / 1ps

module tb_and_gate;

  logic r_a, r_b;
  logic w_c;
  int   errors;

  and_gate DUT (
      .i_a(r_a),
      .i_b(r_b),
      .o_c(w_c)
  );

  task automatic check(input logic a, input logic b);
    logic expected;
    r_a = a;
    r_b = b;
    #10;
    expected = a & b;
    if (w_c !== expected) begin
      $display("FAIL: a=%b b=%b -> c=%b (expected %b)", a, b, w_c, expected);
      errors++;
    end else begin
      $display("PASS: a=%b b=%b -> c=%b", a, b, w_c);
    end
  endtask

  initial begin
    $dumpfile("tb_and_gate.vcd");
    $dumpvars(0, tb_and_gate);

    errors = 0;
    check(1'b0, 1'b0);
    check(1'b0, 1'b1);
    check(1'b1, 1'b0);
    check(1'b1, 1'b1);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
