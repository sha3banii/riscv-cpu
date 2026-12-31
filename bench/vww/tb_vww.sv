`timescale 1ns / 1ps
// Visual wake words on the whole user design (4KB program, 64KB data memory), driven through its pins like Caravel's
// firmware does: load once, then per image 12 times: write 8 image rows, start, wait for STATUS, stop.
module tb_vww #(parameter string DIR = ".", parameter int IWORDS = 100, parameter int LW = 1, parameter int NI = 1);
  logic wb_clk = 0, core_clk = 0, rst = 1;
  /* verilator lint_off BLKSEQ */
  always #5 wb_clk = ~wb_clk;
  always #4 core_clk = ~core_clk;
  /* verilator lint_on BLKSEQ */
  logic stb = 0, we = 0, ack, done;
  logic [31:0] adr = 0, dw = 0, dr;
  wire [37:0] io_out;
  assign done = io_out[16];
  user_project_wrapper dut (
      .wb_clk_i(wb_clk), .wb_rst_i(rst), .wbs_stb_i(stb), .wbs_cyc_i(stb), .wbs_we_i(we),
      .wbs_sel_i(4'hF), .wbs_adr_i(adr), .wbs_dat_i(dw), .wbs_ack_o(ack), .wbs_dat_o(dr),
      .la_data_in(128'b0), .la_data_out(), .la_oenb(128'b0), .io_in(38'b0), .io_out(io_out), .io_oeb(), .analog_io(), .user_clock2(core_clk), .user_irq());
  task automatic bus(input logic w, input logic [31:0] a, input logic [31:0] d, output logic [31:0] q);
    @(posedge wb_clk); #1; adr = 32'h3000_0000 + a; dw = d; we = w; stb = 1;
    do @(posedge wb_clk); while (!ack);
    q = dr; #1 stb = 0; we = 0;
  endtask
  logic [31:0] im [IWORDS], q, st, lo;
  logic [47:0] ld [LW], x [6912*NI];
  logic [15:0] want [NI];
  int errors = 0, xi = 0, n; longint cyc, total = 0;
  initial begin
    $readmemh({DIR, "/imem.hex"}, im); $readmemh({DIR, "/load.hex"}, ld); $readmemh({DIR, "/x.hex"}, x); $readmemh({DIR, "/want.hex"}, want);
    repeat (5) @(posedge wb_clk); #1 rst = 0; repeat (5) @(posedge wb_clk);
    for (int i = 0; i < IWORDS; i++) bus(1, 32'h1_0000 + 4*i, im[i], q);
    for (int i = 0; i < LW; i++) bus(1, 32'h2_0000 + 32'(ld[i][47:32]), ld[i][31:0], q);
    for (int i = 0; i < LW; i += 37) begin bus(0, 32'h2_0000 + 32'(ld[i][47:32]), 0, q); if (q !== ld[i][31:0]) errors++; end
    for (int k = 0; k < NI; k++) begin
      cyc = 0;
      for (int s = 0; s < 12; s++) begin
        n = s == 0 ? 648 : s == 11 ? 504 : 576;
        repeat (n) begin bus(1, 32'h2_0000 + 32'(x[xi][47:32]), x[xi][31:0], q); xi++; end
        bus(1, 0, 1, q);
        n = 0;
        do begin bus(0, 4, 0, st); n++; end while (!st[1] && n < 200000);
        if (!st[1] || st[3:2] != 0 || !done) begin errors++; $display("FAIL image %0d strip %0d: status %h", k, s, st); $finish; end
        bus(1, 0, 0, q); bus(0, 8, 0, lo); cyc += 64'(lo);
        if (k == 0) $display("  pass %0d: %0d cycles", s, lo);
      end
      bus(0, 32'h2_FFC0, 0, q); total += cyc;
      if (q[15:0] !== want[k]) begin errors++; $display("FAIL image %0d: %h, not %h", k, q[15:0], want[k]); end
    end
    $display("%0d images, %0d core cycles each, %0d wrong", NI, total / NI, errors);
    if (errors == 0) $display("ALL TESTS PASSED"); else $display("%0d ERROR(S)", errors);
    $finish;
  end
endmodule
