`timescale 1ns / 1ps
// Runs the operations of layers.py on the whole user design and counts the core's cycles.
module tb_layers #(parameter string DIR = ".", parameter int IWORDS = 100, parameter int NC = 1);
  logic wb_clk = 0, core_clk = 0, rst = 1;
  /* verilator lint_off BLKSEQ */
  always #4 wb_clk = ~wb_clk;       // fast: loading isn't measured here
  always #4 core_clk = ~core_clk;
  /* verilator lint_on BLKSEQ */
  logic stb = 0, we = 0, ack, done;
  logic [31:0] adr = 0, dw = 0, dr;
  riscv_soc #(.ACCEL(1'b1)) dut (
      .wb_clk_i(wb_clk), .wb_rst_i(rst), .wbs_stb_i(stb), .wbs_cyc_i(stb), .wbs_we_i(we),
      .wbs_sel_i(4'hF), .wbs_adr_i(adr), .wbs_dat_i(dw), .wbs_ack_o(ack), .wbs_dat_o(dr),
      .core_clk_i(core_clk), .la_data_out(), .done_o(done));
  task automatic bus(input logic w, input logic [31:0] a, input logic [31:0] d, output logic [31:0] q);
    @(posedge wb_clk); #1; adr = 32'h3000_0000 + a; dw = d; we = w; stb = 1;
    do @(posedge wb_clk); while (!ack);
    q = dr; #1 stb = 0; we = 0;
  endtask
  logic [31:0] im [IWORDS], q, st, lo;
  logic [47:0] ld [12288];
  int errors = 0, bad, nl, nw, macs, f; string s;
  initial begin
    $readmemh({DIR, "/imem.hex"}, im); f = $fopen({DIR, "/cases.txt"}, "r");
    repeat (5) @(posedge wb_clk); #1 rst = 0; repeat (5) @(posedge wb_clk);
    for (int i = 0; i < IWORDS; i++) bus(1, 32'h1_0000 + 4*i, im[i], q);
    for (int c = 0; c < NC; c++) begin
      void'($fscanf(f, "%d %d %d ", nl, nw, macs)); void'($fgets(s, f)); bad = 0;
      $readmemh($sformatf("%s/c%0d.hex", DIR, c), ld);
      for (int i = 0; i < nl; i++) bus(1, 32'h2_0000 + 32'(ld[i][47:32]), ld[i][31:0], q);
      bus(1, 0, 1, q); do bus(0, 4, 0, st); while (!st[1]); bus(1, 0, 0, q); bus(0, 8, 0, lo);
      $readmemh($sformatf("%s/w%0d.hex", DIR, c), ld);
      for (int i = 0; i < nw; i++) begin bus(0, 32'h2_0000 + 32'(ld[i][47:32]), 0, q); if (q !== ld[i][31:0]) bad++; end
      if (bad != 0 || st[3:2] != 0) errors++;
      $write("%0d %0d %0d %s", lo, macs, bad, s);
    end
    if (errors == 0) $display("ALL TESTS PASSED"); else $display("%0d ERROR(S)", errors);
    $finish;
  end
endmodule
