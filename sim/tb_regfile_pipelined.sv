`timescale 1ns / 1ps

// Checks regfile_pipelined.sv against regfile.sv in lockstep, in both
// storage modes: flip-flops and the FPGA distributed-RAM array
// (LUTRAM=1). Random writes (including to x0) and random reads, with read
// addresses often forced equal to the write address so the write-to-read
// bypass is exercised every few cycles. Inputs change just after the
// rising edge, as wdata_wb/rd_wb/reg_we_wb do in the core; outputs are
// checked just before the next rising edge. Reset is applied twice, mid
// run as well; the LUTRAM array is not cleared by a later reset (see
// regfile_pipelined.sv), so it is checked only up to the mid-run reset.
module tb_regfile_pipelined;

  logic        clk = 0, rst_n = 0, we = 0;
  logic [4:0]  wa = 0, ra1 = 0, ra2 = 0;
  logic [31:0] wd = 0;
  logic [31:0] r1_ref, r2_ref;
  logic [31:0] r1 [2], r2 [2];

  initial forever #5 clk = ~clk;

  regfile #(.BYPASS_EN(1'b1)) u_ref (
      .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
      .raddr1_i(ra1), .rdata1_o(r1_ref), .raddr2_i(ra2), .rdata2_o(r2_ref));

  for (genvar k = 0; k < 2; k++) begin : g_dut
    regfile_pipelined #(.BYPASS_EN(1'b1), .LUTRAM(k[0])) u_dut (
        .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
        .raddr1_i(ra1), .raddr2_i(ra2), .rdata1_o(r1[k]), .rdata2_o(r2[k]));
  end

  int errors = 0, checks = 0;

  initial begin
    for (int c = 0; c < 200000; c++) begin
      @(posedge clk); #1;
      rst_n = !(c < 3 || (c >= 100000 && c < 100003));
      we    = rst_n ? 1'($urandom) : 1'b0;
      wa    = 5'($urandom);
      wd    = $urandom;
      ra1   = ($urandom % 4 == 0) ? wa : 5'($urandom);
      ra2   = ($urandom % 4 == 0) ? wa : 5'($urandom);
      #7;
      if (rst_n) begin
        checks++;
        for (int k = 0; k < ((c < 100000) ? 2 : 1); k++)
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
