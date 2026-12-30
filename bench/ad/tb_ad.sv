`timescale 1ns / 1ps
// Anomaly detection on the whole user design, driven over Wishbone as the firmware would: the network's
// weights don't fit, so the host stops the core, loads the next piece and starts it again (ad_model.py).
module tb_ad #(parameter string DIR = ".", parameter int IWORDS = 100, parameter int NP = 7, parameter int NI = 2, parameter bit ACC = 0);
  logic wb_clk = 0, core_clk = 0, rst = 1;
  /* verilator lint_off BLKSEQ */
  always #12.5 wb_clk = ~wb_clk;    // 40MHz
  always #4 core_clk = ~core_clk;   // 125MHz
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
  logic [31:0] im [IWORDS], ld [NP][11200], in [NI*160], want [NI*160], q, st, lo;
  logic [47:0] al [NP][12288]; logic [31:0] ain [1280], awant [1280];   // accelerator: address and data
  int errors = 0; longint cyc, words; realtime t0, tl;
  initial begin
    $readmemh({DIR, "/imem.hex"}, im);
    if (!ACC) begin $readmemh({DIR, "/in.hex"}, in); $readmemh({DIR, "/want.hex"}, want); end
    if (!ACC) for (int p = 0; p < NP; p++) begin
      for (int i = 0; i < 11200; i++) ld[p][i] = 32'hx;
      $readmemh($sformatf("%s/load%0d.hex", DIR, p), ld[p]);
    end
    repeat (5) @(posedge wb_clk); #1 rst = 0; repeat (5) @(posedge wb_clk);
    for (int i = 0; i < IWORDS; i++) bus(1, 32'h1_0000 + 4*i, im[i], q);
    if (ACC) begin     // 8 inputs at once
      $readmemh({DIR, "/ain.hex"}, ain); $readmemh({DIR, "/awant.hex"}, awant);
      for (int p = 0; p < NP; p++) $readmemh($sformatf("%s/aload%0d.hex", DIR, p), al[p]);
      cyc = 0; words = 0; tl = 0;
      for (int i = 0; i < 1280; i++) bus(1, 32'h2_A000 + 4*i, ain[i], q);
      for (int p = 0; p < NP; p++) begin
        automatic int len; len = 0;
        void'($value$plusargs($sformatf("L%0d=%%d", p), len));
        t0 = $realtime;
        for (int i = 0; i < len; i++) bus(1, 32'h2_0000 + 32'(al[p][i][47:32]), al[p][i][31:0], q);
        words += len; tl += $realtime - t0;
        bus(1, 0, 1, q); do bus(0, 4, 0, st); while (!st[1]); bus(1, 0, 0, q); bus(0, 8, 0, lo);
        if (st[2] || st[3]) errors++;
        cyc += lo;
      end
      for (int i = 0; i < 1280; i++) begin
        bus(0, 32'h2_A000 + 4*i, 0, q);
        for (int b = 0; b < 4; b++) if (q[8*b+:8] !== awant[i][8*b+:8]) begin errors++; if (errors < 5) $display("output %0d: %h, not %h", 4*i + b, q[8*b+:8], awant[i][8*b+:8]); end
      end
      $display("8 inputs: %0d core cycles, %0d words loaded in %0.2fms at 40MHz bus, %0d outputs wrong", cyc, words, tl / 1e6, errors);
    end else
    for (int n = 0; n < NI; n++) begin
      cyc = 0; words = 0; tl = 0;
      for (int i = 0; i < 160; i++) bus(1, 32'h2_B000 + 4*i, in[n*160 + i], q);
      for (int p = 0; p < NP; p++) begin
        automatic int len; len = 0;
        void'($value$plusargs($sformatf("L%0d=%%d", p), len));
        t0 = $realtime;
        for (int i = 0; i < len; i++) bus(1, 32'h2_0100 + 4*i, ld[p][i], q);
        words += len; tl += $realtime - t0;
        bus(1, 0, 1, q); do bus(0, 4, 0, st); while (!st[1]); bus(1, 0, 0, q); bus(0, 8, 0, lo);
        if (st[2] || st[3]) errors++;
        cyc += lo;
      end
      for (int i = 0; i < 160; i++) begin
        bus(0, 32'h2_B000 + 4*i, 0, q);          // ten layers: the result is back in buffer A
        for (int b = 0; b < 4; b++) if (q[8*b+:8] !== want[n*160 + i][8*b+:8]) begin errors++; if (errors < 5) $display("output %0d: %h, not %h", 4*i + b, q[8*b+:8], want[n*160 + i][8*b+:8]); end
      end
      $display("input %0d: %0d core cycles, %0d words loaded in %0.2fms at 40MHz bus, %0d outputs wrong so far", n, cyc, words, tl / 1e6, errors);
    end
    if (errors == 0) $display("ALL TESTS PASSED"); else $display("%0d ERROR(S)", errors);
    $finish;
  end
endmodule
