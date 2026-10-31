`timescale 1ns / 1ps

// Checks regfile_oh.sv against regfile.sv in lockstep, in every mode:
// one-hot and binary reads with flip-flop storage, and the latch array
// (LATCH=1) with both read structures, and the FPGA distributed-RAM
// array (LUTRAM=1). Random writes (including to x0)
// and random reads, with read addresses often forced equal to the write
// address so the write-to-read bypass -- or, for the latch array, the
// transparent-latch path that replaces it -- is exercised every few
// cycles. Inputs change just after the rising edge, as wdata_wb/rd_wb/
// reg_we_wb do in the core, and we_next/wa_next carry next cycle's
// write one cycle ahead (reg_we_mem/rd_mem in the core). Outputs are
// checked just before the next rising edge. Reset is applied twice, mid
// run as well, to check the latch array's zeroing. No write is issued
// during reset or in the first cycle after it (regfile_oh's documented
// precondition, which the core meets because reg_we_wb is reset).
module tb_regfile_oh;

  logic        clk = 0, rst_n = 0, we = 0, we_next = 0;
  logic [4:0]  wa = 0, wa_next = 0, ra1 = 0, ra2 = 0;
  logic [31:0] wd = 0;
  logic [31:0] r1_ref, r2_ref;
  logic [31:0] r1 [5], r2 [5];

  initial forever #5 clk = ~clk;

  regfile #(.BYPASS_EN(1'b1)) u_ref (
      .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
      .raddr1_i(ra1), .rdata1_o(r1_ref), .raddr2_i(ra2), .rdata2_o(r2_ref));

  for (genvar k = 0; k < 4; k++) begin : g_dut
    regfile_oh #(.BYPASS_EN(1'b1), .ONEHOT(k[0]), .LATCH(k[1])) u_dut (
        .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
        .we_next_i(we_next), .waddr_next_i(wa_next),
        .raddr1_i(ra1), .raddr1_oh_i(32'b1 << ra1), .raddr2_i(ra2), .raddr2_oh_i(32'b1 << ra2),
        .rdata1_o(r1[k]), .rdata2_o(r2[k]));
  end
  // LUTRAM (FPGA) mode: powers up zeroed but is not cleared by a later
  // reset (see regfile_oh.sv), so it is checked only up to the mid-run
  // reset.
  regfile_oh #(.BYPASS_EN(1'b1), .ONEHOT(1'b0), .LATCH(1'b0), .LUTRAM(1'b1)) u_lutram (
      .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
      .we_next_i(we_next), .waddr_next_i(wa_next),
      .raddr1_i(ra1), .raddr1_oh_i(32'b1 << ra1), .raddr2_i(ra2), .raddr2_oh_i(32'b1 << ra2),
      .rdata1_o(r1[4]), .rdata2_o(r2[4]));

  int errors = 0, checks = 0;

  function automatic bit no_write(int cyc);
    return cyc <= 3 || (cyc >= 100000 && cyc <= 100003);
  endfunction

  initial begin
    for (int c = 0; c < 200000; c++) begin
      @(posedge clk); #1;
      rst_n   = !(c < 3 || (c >= 100000 && c < 100003));
      we      = we_next;
      wa      = wa_next;
      wd      = $urandom;
      we_next = no_write(c + 1) ? 1'b0 : 1'($urandom);
      wa_next = 5'($urandom);
      ra1     = ($urandom % 4 == 0) ? wa : 5'($urandom);
      ra2     = ($urandom % 4 == 0) ? wa : 5'($urandom);
      #7;
      if (rst_n) begin
        checks++;
        for (int k = 0; k < ((c < 100000) ? 5 : 4); k++)
          if (r1[k] !== r1_ref || r2[k] !== r2_ref) begin
            if (errors < 20)
              $display("FAIL: mode %0d cycle %0d we=%b wa=%0d ra1=%0d ra2=%0d ref=%h/%h got=%h/%h",
                       k, c, we, wa, ra1, ra2, r1_ref, r2_ref, r1[k], r2[k]);
            errors++;
          end
      end
    end
    $display("%0d checks", checks);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
