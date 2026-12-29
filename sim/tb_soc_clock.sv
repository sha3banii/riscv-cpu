`timescale 1ns / 1ps

// The core clock's switch (riscv_soc: clk_on, clk_c): random starts, stops, aborted runs and
// memory accesses over Wishbone, with pauses of all lengths between them, so that they meet the clock
// on, off, and on its way off. Checks every word read against a model, the
// program's result and its cycle count (the same every time), and that after 40 core cycles with nothing
// to do (also after the program's halt word) the clock has stopped and stays so until the next access or start.
// At the end STATUS bit 3, accesses across a word boundary (needs +ALLOW_CROSSING).
// WB_PERIOD, CORE_PERIOD: the two unrelated clocks. Build and run: sim/run_soc_clock.sh
module tb_soc_clock #(
    parameter real WB_PERIOD   = 25.0,
    parameter real CORE_PERIOD = 8.2,
    parameter int  STEPS       = 1500
);
  logic wb_clk = 0, core_clk = 0, rst = 1;
  /* verilator lint_off BLKSEQ */
  always #(WB_PERIOD / 2) wb_clk = ~wb_clk;
  always #(CORE_PERIOD / 2) core_clk = ~core_clk;
  /* verilator lint_on BLKSEQ */
  logic stb = 0, we = 0, ack, done;
  logic [31:0] adr = 0, dw = 0, dr;
  riscv_soc #(.ACCEL(1'b1)) dut (
      .wb_clk_i(wb_clk), .wb_rst_i(rst), .wbs_stb_i(stb), .wbs_cyc_i(stb), .wbs_we_i(we),
      .wbs_sel_i(4'hF), .wbs_adr_i(adr), .wbs_dat_i(dw), .wbs_ack_o(ack), .wbs_dat_o(dr),
      .core_clk_i(core_clk), .la_data_out(), .done_o(done));

  int errors = 0, bus_t = 0;
  task automatic bus(input logic w, input logic [31:0] a, input logic [31:0] d, output logic [31:0] q);
    @(posedge wb_clk); #1; adr = 32'h3000_0000 + a; dw = d; we = w; stb = 1; bus_t = 0;
    do begin
      @(posedge wb_clk); bus_t++;
      if (bus_t > 2000) begin $display("FAIL: no acknowledge, address %h", a); $finish; end
    end while (!ack);
    q = dr; #1 stb = 0; we = 0;
  endtask

  // Edges of the switched clock, and how long there has been nothing to do.
  longint total = 0, on = 0;
  int quiet = 0;
  logic running = 0;
  always @(posedge core_clk) begin
    total++;
    quiet <= (rst || running || stb) ? 0 : quiet + 1;
  end
  always @(posedge dut.clk_c) begin
    on++;
    if (quiet > 40) begin errors++; if (errors < 10) $display("FAIL %0t: clock runs with nothing to do", $time); end
  end

  // Sums N, N-1 .. 1 with N from data word 0; result to word 1, then the halt word.
  localparam int NP = 11;
  localparam logic [31:0] PROG [NP] = '{
      32'h0000_0193,    // li   x3, 0
      32'h0000_2103,    // lw   x2, 0(x0)
      32'h0021_81b3,    // add  x3, x3, x2     loop:
      32'hfff1_0113,    // addi x2, x2, -1
      32'hfe01_1ce3,    // bnez x2, loop
      32'h0030_2223,    // sw   x3, 4(x0)
      32'h0001_02b7,    // lui  x5, 0x10
      32'hc001_c337,    // lui  x6, 0xc001c
      32'h0de3_0313,    // addi x6, x6, 0xde
      32'hfe62_ac23,    // sw   x6, -8(x5)    the halt word
      32'h0000_006f};   // j    .
  logic [31:0] model [64], q, st, cyc0 = 0, n0 = 200;
  int a, k, runs = 0, aborts = 0, reads = 0;
  initial begin
    void'($urandom(32'd7));
    repeat (5) @(posedge wb_clk); #1 rst = 0;
    repeat ($urandom_range(60, 1)) @(posedge wb_clk);
    for (int i = 0; i < NP; i++) bus(1, 32'h1_0000 + 4*i, PROG[i], q);
    for (int i = 0; i < 64; i++) begin model[i] = (i == 0) ? n0 : $urandom; bus(1, 32'h2_0000 + 4*i, model[i], q); end
    for (int s = 0; s < STEPS && errors < 10; s++) begin
      // Pauses: none, about the time the clock takes to stop, or long.
      case ($urandom_range(3, 0))
        1: repeat ($urandom_range(20, 1)) @(posedge core_clk);
        2: repeat ($urandom_range(30, 14)) @(posedge core_clk);
        3: repeat ($urandom_range(300, 50)) @(posedge core_clk);
        default: ;
      endcase
      k = $urandom_range(9, 0); a = $urandom_range(63, 2);
      if (k < 4) begin model[a] = $urandom; bus(1, 32'h2_0000 + 4*a, model[a], q); end
      else if (k < 8) begin
        bus(0, 32'h2_0000 + 4*a, 0, q); reads++;
        if (q !== model[a]) begin errors++; $display("FAIL word %0d: %h, want %h", a, q, model[a]); end
      end else begin
        running = 1; bus(1, 0, 1, q);
        if (k == 8) begin                     // aborted after a random time, also at once
          repeat ($urandom_range(150, 0)) @(posedge core_clk);
          bus(1, 0, 0, q); running = 0; aborts++;
        end else begin
          do bus(0, 4, 0, st); while (!st[1]);
          running = 0;                        // the halt word stops the clock too, without the bus
          repeat ($urandom_range(1, 0) == 1 ? 30 : $urandom_range(120, 0)) @(posedge core_clk);
          running = 1;
          bus(1, 0, 0, q); running = 0; runs++;
          bus(0, 8, 0, q);
          if (cyc0 == 0) cyc0 = q;
          if (q !== cyc0) begin errors++; $display("FAIL cycles %0d, want %0d", q, cyc0); end
          bus(0, 4, 0, q);
          if (q !== 32'h2) begin errors++; $display("FAIL status %h", q); end
          bus(0, 32'h2_0004, 0, q);
          if (q !== n0 * (n0 + 1) / 2) begin errors++; $display("FAIL sum %0d", q); end
        end
        // An aborted run may or may not have stored its sum; the rest must be untouched.
        bus(0, 32'h2_0000, 0, q); if (q !== n0) begin errors++; $display("FAIL word 0"); end
      end
    end
    // STATUS bit 3: each access that crosses a word, just before the halt word; not the legal ones; and
    // gone in the next run. The access goes in two instructions before the halt word's store.
    for (int m = 0; m < 10; m++) begin
      static logic [31:0] acc [10] = '{
          32'h0010_2383, 32'h0020_2383, 32'h0030_2383, 32'h0030_1383, 32'h0030_5383,   // lw @1,2,3; lh, lhu @3
          32'h0070_2123, 32'h0070_11a3,                                                // sw @2, sh @3
          32'h0010_1383, 32'h0030_0383, 32'h0040_2383};                                // lh @1, lb @3, lw @4: legal
      bus(1, 32'h1_0000 + 4*8, acc[m], q); bus(1, 32'h1_0000 + 4*7, 32'hc001_c337, q);
      bus(1, 32'h1_0000 + 4*9, 32'h0de3_0313, q); bus(1, 32'h1_0000 + 4*10, 32'hfe62_ac23, q); bus(1, 32'h1_0000 + 4*11, 32'h0000_006f, q);
      running = 1; bus(1, 0, 1, q);
      do bus(0, 4, 0, st); while (!st[1]);
      bus(1, 0, 0, q); running = 0;
      bus(0, 4, 0, q);
      if (q !== (m < 7 ? 32'hA : 32'h2)) begin errors++; $display("FAIL status %h after access %0d", q, m); end
      if (m < 7 || m == 9) begin bus(0, 32'h2_0000, 0, q); if (q !== n0) begin errors++; $display("FAIL word 0 changed by access %0d", m); end end
    end
    for (int i = 0; i < NP; i++) bus(1, 32'h1_0000 + 4*i, PROG[i], q);
    total = 0; on = 0;
    repeat (60) @(posedge core_clk); total = 0; on = 0;
    repeat (5000) @(posedge core_clk);
    if (on != 0) begin errors++; $display("FAIL: %0d clock edges in 5,000 idle cycles", on); end
    bus(0, 32'h2_0000, 0, q); if (q !== n0 || on == 0 || on > 60) begin errors++; $display("FAIL after a long idle: %h, %0d edges", q, on); end
    $display("%0d runs of %0d cycles, %0d aborted, %0d words read; idle: 0 of 5,000 clock edges, one read after it %0d edges", runs, cyc0, aborts, reads, on);
    if (errors == 0) $display("ALL TESTS PASSED"); else $display("%0d ERROR(S)", errors);
    $finish;
  end
endmodule
