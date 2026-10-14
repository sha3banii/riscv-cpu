`timescale 1ns / 1ps

// Same shape of tests as tb_dmem.sv, adapted for dmem_sram's two real
// differences: one extra cycle of latency (the macro's own internal
// posedge-capture/negedge-access, plus our own byte_sel/size latch —
// still settles well before the next posedge, same contract core.sv
// already expects), and halfword accesses here must be naturally
// aligned (tb_dmem.sv's neighbor-safety test used address 25, odd —
// that's exactly what dmem_sram can't do; this version uses 26 instead).
module tb_dmem_sram;

  logic        clk;
  logic [31:0] r_addr;
  logic        r_we;
  logic [31:0] r_wdata;
  logic [1:0]  r_size;
  logic [31:0] w_rdata;
  int          errors;

  dmem_sram DUT (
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

  // Two full posedges, not one: the first captures the new address into
  // the macro's own input register; the macro's actual read happens at
  // the negedge *within* that same cycle, so sampling right after that
  // first posedge (like tb_dmem.sv's single-edge wait) catches the
  // macro mid-access, not settled. This is exactly the two-cycle
  // pattern core.sv's load_wait already uses for real instruction
  // fetch/decode (present address, wait a cycle, then use the result)
  // — a testbench driving addresses procedurally has to mirror that
  // same shape explicitly, which this didn't do on the first attempt.
  task automatic check_read(string label, logic [31:0] addr, logic [1:0] size, logic [31:0] expected);
    r_addr = addr;
    r_size = size;
    @(posedge clk);
    @(posedge clk); #1;
    if (w_rdata !== expected) begin
      $display("FAIL: %s -> got=%h (expected %h)", label, w_rdata, expected);
      errors++;
    end else begin
      $display("PASS: %s -> got=%h", label, w_rdata);
    end
  endtask

  initial begin
    $dumpfile("tb_dmem_sram.vcd");
    $dumpvars(0, tb_dmem_sram);

    errors = 0;
    r_we   = 0;

    // Word write/read, little-endian: 0x12345678's LSB (0x78) at
    // address 0, not 0x12.
    write_mem(32'd0, 32'h12345678, 2'b10);
    check_read("word readback",        32'd0, 2'b10, 32'h12345678);
    check_read("byte 0 is LSB (0x78)", 32'd0, 2'b00, 32'h00000078);
    check_read("byte 3 is MSB (0x12)", 32'd3, 2'b00, 32'h00000012);

    // Aligned halfword write/read (address 8, even) at a separate word.
    write_mem(32'd8, 32'h0000ABCD, 2'b01);
    check_read("halfword readback", 32'd8, 2'b01, 32'h0000ABCD);

    // Byte write must not disturb its neighbors — no alignment
    // constraint for a single byte.
    write_mem(32'd16, 32'hAABBCCDD, 2'b10);
    write_mem(32'd17, 32'h000000FF, 2'b00);  // byte 17: 0xCC -> 0xFF
    check_read("byte write doesn't disturb neighbors",
               32'd16, 2'b10, 32'hAABBFFDD);

    // Aligned halfword write into the middle of a word (address 26,
    // even — NOT 25, which dmem_sram can't do).
    write_mem(32'd24, 32'h11223344, 2'b10);
    write_mem(32'd26, 32'h0000FFEE, 2'b01);  // bytes 26-27: 0x22,0x11 -> 0xEE,0xFF
    check_read("aligned halfword write doesn't disturb neighbors",
               32'd24, 2'b10, 32'hFFEE3344);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
