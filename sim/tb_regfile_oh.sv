`timescale 1ns / 1ps

// Checks regfile_oh.sv (both ONEHOT settings) against regfile.sv in
// lockstep: random writes (including to x0) and random reads, with the
// read addresses often forced equal to the write address so the
// write-to-read bypass is exercised every few cycles.
module tb_regfile_oh;

  logic        clk = 0, rst_n = 0, we;
  logic [4:0]  wa, ra1, ra2;
  logic [31:0] wd;
  logic [31:0] r1_ref, r2_ref, r1_oh, r2_oh, r1_bin, r2_bin;

  initial forever #5 clk = ~clk;

  regfile #(.BYPASS_EN(1'b1)) u_ref (
      .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
      .raddr1_i(ra1), .rdata1_o(r1_ref), .raddr2_i(ra2), .rdata2_o(r2_ref));
  regfile_oh #(.BYPASS_EN(1'b1), .ONEHOT(1'b1)) u_oh (
      .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
      .raddr1_i(ra1), .raddr1_oh_i(32'b1 << ra1), .raddr2_i(ra2), .raddr2_oh_i(32'b1 << ra2),
      .rdata1_o(r1_oh), .rdata2_o(r2_oh));
  regfile_oh #(.BYPASS_EN(1'b1), .ONEHOT(1'b0)) u_bin (
      .clk_i(clk), .rst_ni(rst_n), .we_i(we), .waddr_i(wa), .wdata_i(wd),
      .raddr1_i(ra1), .raddr1_oh_i(32'b1 << ra1), .raddr2_i(ra2), .raddr2_oh_i(32'b1 << ra2),
      .rdata1_o(r1_bin), .rdata2_o(r2_bin));

  int errors = 0, checks = 0;

  initial begin
    we = 0; wa = 0; wd = 0; ra1 = 0; ra2 = 0;
    repeat (2) @(posedge clk);
    rst_n = 1;
    for (int c = 0; c < 200000; c++) begin
      @(negedge clk);
      we  = 1'($urandom);
      wa  = 5'($urandom);
      wd  = $urandom;
      ra1 = ($urandom % 4 == 0) ? wa : 5'($urandom);
      ra2 = ($urandom % 4 == 0) ? wa : 5'($urandom);
      #1; checks++;
      if (r1_oh !== r1_ref || r2_oh !== r2_ref || r1_bin !== r1_ref || r2_bin !== r2_ref) begin
        if (errors < 20)
          $display("FAIL: we=%b wa=%0d ra1=%0d ra2=%0d ref=%h/%h oh=%h/%h bin=%h/%h",
                   we, wa, ra1, ra2, r1_ref, r2_ref, r1_oh, r2_oh, r1_bin, r2_bin);
        errors++;
      end
    end
    $display("%0d checks", checks);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
