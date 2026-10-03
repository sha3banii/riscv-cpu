`timescale 1ns / 1ps

module tb_regfile;

  logic        clk;
  logic        rst_n;
  logic        r_we;
  logic [4:0]  r_waddr;
  logic [31:0] r_wdata;
  logic [4:0]  r_raddr1;
  logic [4:0]  r_raddr2;
  logic [31:0] w_rdata1;
  logic [31:0] w_rdata2;
  int          errors;

  regfile DUT (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .we_i     (r_we),
    .waddr_i  (r_waddr),
    .wdata_i  (r_wdata),
    .raddr1_i (r_raddr1),
    .rdata1_o (w_rdata1),
    .raddr2_i (r_raddr2),
    .rdata2_o (w_rdata2)
  );

  // Second instance with the bypass disabled — the configuration
  // core.sv actually uses, since a single-cycle core has no pipeline
  // overlap and forwarding wdata_i combinationally would create a loop
  // whenever rd==rs1/rs2 (see rtl/regfile.sv's BYPASS_EN comment).
  // Driven by the exact same stimulus as DUT above.
  logic [31:0] w_rdata1_nb, w_rdata2_nb;

  regfile #(.BYPASS_EN(1'b0)) DUT_NOBYPASS (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .we_i     (r_we),
    .waddr_i  (r_waddr),
    .wdata_i  (r_wdata),
    .raddr1_i (r_raddr1),
    .rdata1_o (w_rdata1_nb),
    .raddr2_i (r_raddr2),
    .rdata2_o (w_rdata2_nb)
  );

  initial clk = 0;

  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  // Drives a write for one clock edge, then deasserts we.
  task automatic write_reg(input logic [4:0] addr, input logic [31:0] data);
    r_we    = 1;
    r_waddr = addr;
    r_wdata = data;
    @(posedge clk); #1;
    r_we    = 0;
  endtask

  // Reads are combinational, so a short delay after changing addresses is enough.
  task automatic check_read(
    input logic [4:0]  a1,
    input logic [4:0]  a2,
    input logic [31:0] exp1,
    input logic [31:0] exp2,
    input string       label
  );
    r_raddr1 = a1;
    r_raddr2 = a2;
    #1;
    if (w_rdata1 !== exp1 || w_rdata2 !== exp2) begin
      $display("FAIL: %s -> rdata1=%h (exp %h) rdata2=%h (exp %h)",
               label, w_rdata1, exp1, w_rdata2, exp2);
      errors++;
    end else begin
      $display("PASS: %s -> rdata1=%h rdata2=%h", label, w_rdata1, w_rdata2);
    end
  endtask

  // Same shape as check_read, but against the BYPASS_EN=0 instance.
  task automatic check_read_nobypass(
    input logic [31:0] exp1,
    input logic [31:0] exp2,
    input string       label
  );
    if (w_rdata1_nb !== exp1 || w_rdata2_nb !== exp2) begin
      $display("FAIL: %s -> rdata1=%h (exp %h) rdata2=%h (exp %h)",
                label, w_rdata1_nb, exp1, w_rdata2_nb, exp2);
      errors++;
    end else begin
      $display("PASS: %s -> rdata1=%h rdata2=%h", label, w_rdata1_nb, w_rdata2_nb);
    end
  endtask

  initial begin
    $dumpfile("tb_regfile.vcd");
    $dumpvars(0, tb_regfile);

    errors   = 0;
    rst_n    = 0;
    r_we     = 0;
    r_waddr  = '0;
    r_wdata  = '0;
    r_raddr1 = '0;
    r_raddr2 = '0;

    // Reset takes effect on a clock edge (synchronous reset).
    @(posedge clk); #1;
    rst_n = 1;

    check_read(5'd5, 5'd31, 32'h0, 32'h0, "all registers read 0 after reset");

    write_reg(5'd5, 32'hDEADBEEF);
    check_read(5'd5, 5'd5, 32'hDEADBEEF, 32'hDEADBEEF, "write x5, read on both ports");

    write_reg(5'd31, 32'h12345678);
    check_read(5'd5, 5'd31, 32'hDEADBEEF, 32'h12345678, "write x31 does not clobber x5");

    write_reg(5'd0, 32'hFFFFFFFF);
    check_read(5'd0, 5'd0, 32'h0, 32'h0, "x0 ignores writes");

    // we=0 with waddr==raddr: bypass must stay off, read the stored value.
    r_waddr = 5'd5;
    r_wdata = 32'hAAAAAAAA;
    @(posedge clk); #1;
    check_read(5'd5, 5'd5, 32'hDEADBEEF, 32'hDEADBEEF, "we=0 leaves x5 unchanged, no bypass");

    // we=1 with waddr==raddr: BYPASS_EN=1 forwards wdata before the edge;
    // BYPASS_EN=0 must NOT forward — it should still show the stale
    // stored value (0, x7 was never written) until the edge actually
    // writes it.
    r_we    = 1;
    r_waddr = 5'd7;
    r_wdata = 32'hCAFEF00D;
    check_read(5'd7, 5'd7, 32'hCAFEF00D, 32'hCAFEF00D, "bypass: read sees wdata before the edge");
    check_read_nobypass(32'h0, 32'h0, "no-bypass: still reads stale value before the edge");
    @(posedge clk); #1;
    r_we = 0;
    check_read(5'd7, 5'd7, 32'hCAFEF00D, 32'hCAFEF00D, "after the edge, x7 holds the written value");
    check_read_nobypass(32'hCAFEF00D, 32'hCAFEF00D, "no-bypass: updates after the edge like any normal write");

    // Bypass must not forward writes to x0.
    r_we    = 1;
    r_waddr = 5'd0;
    r_wdata = 32'h00000001;
    check_read(5'd0, 5'd0, 32'h0, 32'h0, "bypass does not forward to x0");
    @(posedge clk); #1;
    r_we = 0;

    // Reset clears everything.
    rst_n = 0;
    @(posedge clk); #1;
    rst_n = 1;
    check_read(5'd5, 5'd31, 32'h0, 32'h0, "reset clears x5 and x31");

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
