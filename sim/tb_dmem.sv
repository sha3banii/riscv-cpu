`timescale 1ns / 1ps

module tb_dmem;

  logic        clk;
  logic [31:0] r_addr;
  logic        r_we;
  logic [31:0] r_wdata;
  logic [1:0]  r_size;
  logic [31:0] w_rdata;
  int          errors;

  dmem DUT (
    .clk_i   (clk),
    .addr_i  (r_addr),
    .we_i    (r_we),
    .wdata_i (r_wdata),
    .size_i  (r_size),
    .rdata_o (w_rdata)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  task automatic write_mem(logic [31:0] addr, logic [31:0] data, logic [1:0] size);
    r_addr  = addr;
    r_wdata = data;
    r_size  = size;
    r_we    = 1;
    @(posedge clk); #1;
    r_we    = 0;
  endtask

  // Read is now registered (one cycle of latency, same as the real SRAM
  // macro this will eventually be backed by): present the address, wait
  // a clock edge, then sample — same shape as check_q in tb_d_ff.sv.
  task automatic check_read(string label, logic [31:0] addr, logic [1:0] size, logic [31:0] expected);
    r_addr = addr;
    r_size = size;
    @(posedge clk); #1;
    if (w_rdata !== expected) begin
      $display("FAIL: %s -> got=%h (expected %h)", label, w_rdata, expected);
      errors++;
    end else begin
      $display("PASS: %s -> got=%h", label, w_rdata);
    end
  endtask

  initial begin
    $dumpfile("tb_dmem.vcd");
    $dumpvars(0, tb_dmem);

    errors = 0;
    r_we   = 0;

    // Word write/read, and confirm little-endian byte order: writing
    // 0x12345678 should land byte 0 (addr 0) = 0x78 (LSB), not 0x12.
    write_mem(32'd0, 32'h12345678, 2'b10);
    check_read("word readback",        32'd0, 2'b10, 32'h12345678);
    check_read("byte 0 is LSB (0x78)", 32'd0, 2'b00, 32'h00000078);
    check_read("byte 3 is MSB (0x12)", 32'd3, 2'b00, 32'h00000012);

    // Halfword write/read at a different address, isolated from the
    // word above.
    write_mem(32'd8, 32'h0000ABCD, 2'b01);
    check_read("halfword readback", 32'd8, 2'b01, 32'h0000ABCD);

    // Byte write must not disturb its neighbors. Start from a known
    // word, overwrite one byte in the middle, confirm only that byte
    // changed and the other three are untouched.
    write_mem(32'd16, 32'hAABBCCDD, 2'b10);
    write_mem(32'd17, 32'h000000FF, 2'b00);  // overwrite just byte 17 (0xCC -> 0xFF)
    check_read("byte write doesn't disturb neighbors",
               32'd16, 2'b10, 32'hAABBFFDD);

    // Same check for a halfword write into the middle of a word.
    write_mem(32'd24, 32'h11223344, 2'b10);
    write_mem(32'd25, 32'h0000FFEE, 2'b01);  // overwrite bytes 25-26 (0x33,0x22 -> 0xEE,0xFF)
    check_read("halfword write doesn't disturb neighbors",
               32'd24, 2'b10, 32'h11FFEE44);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
