`timescale 1ns / 1ps

// The chip's user design (user_project_wrapper -> riscv_soc) driven the way
// Caravel's management firmware will drive it, over Wishbone:
//   1. hold the core (run = 0), write the program into instruction memory
//      and its initialized data into data memory, read some words back;
//   2. set run, poll STATUS until done;
//   3. stop the core (run = 0: done and the cycle count stay), then read the
//      cycle counter and CoreMark's result words over Wishbone.
// Also checks that while running a memory write is ignored and a memory
// read returns 0. The two clocks
// are unrelated: WB_PERIOD and CORE_PERIOD set them (core faster or slower
// than the bus both work).
module tb_soc #(
    parameter real WB_PERIOD   = 25.0,
    parameter real CORE_PERIOD = 10.0,
    parameter      IMEM_HEX    = "../sw/coremark/coremark_rv32im.imem.hex",
    parameter      DMEM_HEX    = "../sw/coremark/coremark_rv32im.dmem.hex",
    parameter int  IMEM_WORDS  = 2389,
    parameter int  DMEM_WORDS  = 337
);
  logic wb_clk = 0, core_clk = 0, wb_rst = 1;
  /* verilator lint_off BLKSEQ */
  always #(WB_PERIOD / 2) wb_clk = ~wb_clk;
  always #(CORE_PERIOD / 2) core_clk = ~core_clk;
  /* verilator lint_on BLKSEQ */

  logic        stb = 0, cyc = 0, we = 0;
  logic [31:0] adr = 0, dat_w = 0;
  logic        ack;
  logic [31:0] dat_r;
  logic [127:0] la_out;
  logic [37:0]  io_out, io_oeb;
  logic [2:0]   irq;

  user_project_wrapper dut (
      .wb_clk_i(wb_clk), .wb_rst_i(wb_rst), .wbs_stb_i(stb), .wbs_cyc_i(cyc), .wbs_we_i(we),
      .wbs_sel_i(4'hF), .wbs_dat_i(dat_w), .wbs_adr_i(adr), .wbs_ack_o(ack), .wbs_dat_o(dat_r),
      .la_data_in(128'b0), .la_data_out(la_out), .la_oenb(128'b0),
      .io_in(38'b0), .io_out(io_out), .io_oeb(io_oeb), .analog_io(),
      .user_clock2(core_clk), .user_irq(irq));

  task automatic wb_write(input logic [31:0] a, input logic [31:0] d);
    @(posedge wb_clk); #1;
    adr = a; dat_w = d; we = 1; cyc = 1; stb = 1;
    do @(posedge wb_clk); while (!ack);
    #1 cyc = 0; stb = 0; we = 0;
  endtask

  task automatic wb_read(input logic [31:0] a, output logic [31:0] d);
    @(posedge wb_clk); #1;
    adr = a; we = 0; cyc = 1; stb = 1;
    do @(posedge wb_clk); while (!ack);
    d = dat_r;
    #1 cyc = 0; stb = 0;
  endtask

  localparam logic [31:0] BASE = 32'h3000_0000, IMEM = BASE + 32'h1_0000, DMEM = BASE + 32'h2_0000;
  logic [31:0] imem_img [8192], dmem_img [16384];
  int errors = 0;

  initial begin
    logic [31:0] v, st, clo, chi;
    longint t0;
    $readmemh(IMEM_HEX, imem_img);
    $readmemh(DMEM_HEX, dmem_img);
    repeat (5) @(posedge wb_clk);
    #1 wb_rst = 0;
    repeat (5) @(posedge wb_clk);

    // 1. Load (core held in reset).
    for (int w = 0; w < IMEM_WORDS; w++) wb_write(IMEM + 32'(4*w), imem_img[w]);
    for (int w = 0; w < DMEM_WORDS; w++) wb_write(DMEM + 32'(4*w), dmem_img[w]);
    for (int w = 0; w < IMEM_WORDS; w += 97) begin
      wb_read(IMEM + 32'(4*w), v);
      if (v !== imem_img[w]) begin errors++; $display("FAIL imem readback word %0d: %h vs %h", w, v, imem_img[w]); end
    end
    for (int w = 0; w < DMEM_WORDS; w += 13) begin
      wb_read(DMEM + 32'(4*w), v);
      if (v !== dmem_img[w]) begin errors++; $display("FAIL dmem readback word %0d: %h vs %h", w, v, dmem_img[w]); end
    end
    $display("loaded %0d + %0d words, read-back checked", IMEM_WORDS, DMEM_WORDS);

    // 2. Run.
    wb_write(BASE + 32'h0, 32'h1);
    wb_write(IMEM + 32'h0, 32'hDEADBEEF);       // must be ignored while running
    wb_read(IMEM + 32'h4, v);                   // must read 0 while running
    if (v !== 32'b0) begin errors++; $display("FAIL: memory read while running returned %h", v); end
    t0 = 0;
    do begin
      wb_read(BASE + 32'h4, st);
      t0++;
    end while (!st[1] && t0 < 2_000_000);
    if (!st[1]) begin errors++; $display("FAIL: no done (STATUS %h)", st); end
    if (st[2]) begin errors++; $display("FAIL: STATUS.fail set"); end
    if (io_out[16] !== 1'b1 || io_oeb[16] !== 1'b0) begin errors++; $display("FAIL: done GPIO not driven"); end

    // 3. Stop the core, then read the results over Wishbone.
    wb_write(BASE + 32'h0, 32'h0);
    wb_read(BASE + 32'h4, st);
    if (st !== 32'h2) begin errors++; $display("FAIL: STATUS after stop %h (want done only)", st); end
    wb_read(BASE + 32'h8, clo);
    wb_read(BASE + 32'hC, chi);
    $display("core cycles (reset release to done): %0d", {chi, clo});
    for (int k = 0; k < 6; k++) begin
      wb_read(DMEM + 32'hFFC0 + 32'(4*k), v);
      $display("  report word %0d = %h", k, v);
      if (k == 1 && v != 32'he714) errors++;
      if (k == 2 && v != 32'h1fd7) errors++;
      if (k == 3 && v != 32'h8e3a) errors++;
      if (k == 5 && v != 0) errors++;
    end
    wb_read(IMEM + 32'h0, v);
    if (v !== imem_img[0]) begin errors++; $display("FAIL: write while running changed imem"); end

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end
endmodule
