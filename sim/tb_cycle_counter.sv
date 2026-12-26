`timescale 1ns / 1ps
// cycle_counter against one plain counter: 4 parts of 2, 3 and 4 bits (short,
// so every carry chain wraps many times), with random stops and clears.
module tb_cycle_counter;
  logic clk = 0, clear = 1, en = 0;
  always #5 clk = ~clk;
  logic [2:0] bad = '0;
  longint checks = 0, wraps = 0;
  for (genvar i = 0; i < 3; i++) begin : g
    localparam int W = i + 2;
    logic [4*W-1:0] q, ref_q;
    cycle_counter #(.W(W), .N(4)) u (.clk_i(clk), .clear_i(clear), .en_i(en), .q_o(q));
    always @(posedge clk) begin
      if (clear) ref_q <= '0; else if (en) ref_q <= ref_q + 1'b1;
      if (q !== ref_q && checks > 2) bad[i] <= 1'b1;
      if (en && &ref_q) wraps <= wraps + 1;
    end
  end
  initial begin
    for (int c = 0; c < 2_000_000; c++) begin
      @(posedge clk); #1; checks++;
      clear = c < 2 || $urandom_range(0, 199_999) == 0;
      en = (c / 300_000) % 2 == 0 ? 1'b1 : $urandom_range(0, 3) != 0;
    end
    $display("%0d cycles, %0d full wraps, wrong: %b", checks, wraps, bad);
    if (bad == 0 && wraps > 100) $display("ALL TESTS PASSED"); else $display("FAIL");
    $finish;
  end
endmodule
