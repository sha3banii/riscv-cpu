`timescale 1ns / 1ps

// Keyword spotting with the accelerator on the whole user design (riscv_soc,
// ACCEL=1), driven only through its pins, like Caravel's firmware: load the
// program and its data over Wishbone, start, let it classify the inputs that
// are part of the program image (kws_bench.c, SELFTEST), poll STATUS, stop, read the
// result back. Core and bus clocks are unrelated.
module tb_kws_soc #(
    parameter     IMEM_HEX = "imem.hex",
    parameter     DMEM_HEX = "dmem.hex",
    parameter int IWORDS = 4096,
    parameter int DWORDS = 16384
);
  logic wb_clk = 0, core_clk = 0, rst = 1;
  /* verilator lint_off BLKSEQ */
  always #12.5 wb_clk = ~wb_clk;
  always #4.1 core_clk = ~core_clk;
  /* verilator lint_on BLKSEQ */
  logic stb = 0, we = 0, ack, done;
  logic [31:0] adr = 0, dw = 0, dr;
`ifdef GLS   // the laid-out netlist (bench/gls/run_accel_gls.sh)
  wire [37:0] io_out;
  assign done = io_out[16];
  user_project_wrapper dut (
      .wb_clk_i(wb_clk), .wb_rst_i(rst), .wbs_stb_i(stb), .wbs_cyc_i(stb), .wbs_we_i(we),
      .wbs_sel_i(4'hF), .wbs_adr_i(adr), .wbs_dat_i(dw), .wbs_ack_o(ack), .wbs_dat_o(dr),
      .la_data_in(128'b0), .la_oenb(128'b0), .io_in(38'b0), .io_out(io_out), .user_clock2(core_clk));
`else
`ifdef DATA_64K
  riscv_soc #(.ACCEL(1'b1), .IMEM_BANKS(1), .DMEM_BANKS(16)) dut (
`else
  riscv_soc #(.ACCEL(1'b1)) dut (
`endif
      .wb_clk_i(wb_clk), .wb_rst_i(rst), .wbs_stb_i(stb), .wbs_cyc_i(stb), .wbs_we_i(we),
      .wbs_sel_i(4'hF), .wbs_adr_i(adr), .wbs_dat_i(dw), .wbs_ack_o(ack), .wbs_dat_o(dr),
      .core_clk_i(core_clk), .la_data_out(), .done_o(done));
`endif
  task automatic bus(input logic w, input logic [31:0] a, input logic [31:0] d, output logic [31:0] q);
    @(posedge wb_clk); #1; adr = 32'h3000_0000 + a; dw = d; we = w; stb = 1;
    do @(posedge wb_clk); while (!ack);
    q = dr; #1 stb = 0; we = 0;
  endtask
  logic [31:0] im [IWORDS], dm [DWORDS], q, st, lo, n;
  int errors = 0;
  initial begin   // a hang must fail, not run on
    repeat (4) begin repeat (1000000) @(posedge core_clk); $display("%0t: still running", $time); $fflush; end
    $display("FAIL: no end after 4,000,000 core cycles"); $finish;
  end
  initial begin
    $readmemh(IMEM_HEX, im); $readmemh(DMEM_HEX, dm);
    repeat (5) @(posedge wb_clk); #1 rst = 0; repeat (5) @(posedge wb_clk);
    for (int run = 0; run < 2; run++) begin
      // Second run: stopped in the middle of an inference, then reloaded, to
      // check that the core's reset also stops the accelerator.
      for (int i = 0; i < IWORDS; i++) bus(1, 32'h1_0000 + 4*i, im[i], q);
      for (int i = 0; i < DWORDS; i++) bus(1, 32'h2_0000 + 4*i, dm[i], q);
      for (int i = 0; i < DWORDS; i++) begin
        bus(0, 32'h2_0000 + 4*i, 0, q);
        if (q !== dm[i]) begin errors++; if (errors < 5) $display("FAIL readback %h: %h vs %h", 4*i, q, dm[i]); end
      end
      $display("%0t: load %0d done, %0d wrong", $time, run, errors); $fflush;
      bus(1, 0, 1, q);
      if (run == 0) begin repeat (60000) @(posedge wb_clk); bus(1, 0, 0, q); end
    end
    do bus(0, 4, 0, st); while (!st[1]);
    if (st[2] || !done) begin errors++; $display("FAIL status %h done %b", st, done); end
    bus(1, 0, 0, q);
    bus(0, 8, 0, lo);
    bus(0, 32'h2_FFC0, 0, q); bus(0, 32'h2_FFC4, 0, n);
    $display("%0d inferences in %0d core cycles, %0d outputs wrong", n, lo, q);
    if (q != 0 || n != 4) errors++;
    if (errors == 0) $display("ALL TESTS PASSED"); else $display("%0d ERROR(S)", errors);
    $finish;
  end
endmodule
