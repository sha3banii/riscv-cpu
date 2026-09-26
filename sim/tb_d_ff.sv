`timescale 1ns / 1ps

module tb_d_ff; // No port list!

  // 1. Declare local signals to connect to the module under test
  logic clk;
  logic rst_n;
  logic we;
  logic r_d;
  logic r_q;
  int   errors;

  // 2. Instantiate your design (hook up the wires)
  d_ff #(.WIDTH(1)) uut (
    .clk_i  (clk),
    .rst_ni (rst_n),
    .we_i   (we),
    .d_i    (r_d),
    .q_o    (r_q)
  );

  // 3. Give the clock a starting value at time 0
  initial begin
      clk = 0;
  end
  
  // 4. Loop forever, toggling the clock every 5 time units
  /* verilator lint_off BLKSEQ */
  always begin
      #5 clk = ~clk; // Every 5ns, clk switches from 0 to 1, or 1 to 0
  end
  /* verilator lint_on BLKSEQ */

  // Checks r_q against an expected value. Call this only after #1 past a
  // posedge, so the non-blocking assignment inside d_ff has already landed.
  task automatic check_q(input logic expected, input string label);
    if (r_q !== expected) begin
      $display("FAIL: %s -> q=%b (expected %b)", label, r_q, expected);
      errors++;
    end else begin
      $display("PASS: %s -> q=%b", label, r_q);
    end
  endtask

  initial begin
    $dumpfile("tb_d_ff.vcd");
    $dumpvars(0, tb_d_ff);

    errors = 0;

    // Hold reset while d is high, to prove reset wins over d.
    rst_n = 0;
    r_d   = 1;
    we    = 1;
    @(posedge clk); #1;
    check_q(1'b0, "reset asserted (d=1 ignored)");

    // Release reset, capture d=1 on the next edge.
    rst_n = 1;
    @(posedge clk); #1;
    check_q(1'b1, "reset released, d=1 captured");

    // Change d to 0, confirm q follows on the next edge.
    r_d = 0;
    @(posedge clk); #1;
    check_q(1'b0, "d=0 captured");

    // Assert reset again mid-stream with d high, confirm it still wins.
    r_d   = 1;
    rst_n = 0;
    @(posedge clk); #1;
    check_q(1'b0, "reset re-asserted (d=1 ignored)");
    rst_n = 1;

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end
  
endmodule
