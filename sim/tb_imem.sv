`timescale 1ns / 1ps

module tb_imem;

  logic [31:0] r_addr;
  logic [31:0] w_instr;
  int          errors;

  imem DUT (
    .addr_i  (r_addr),
    .instr_o (w_instr)
  );

  // Purely combinational DUT: no clock, just settle and sample.
  task automatic check(string label, logic [31:0] addr, logic [31:0] expected);
    r_addr = addr;
    #1;
    if (w_instr !== expected) begin
      $display("FAIL: %s addr=%0d -> instr=%h (expected %h)", label, addr, w_instr, expected);
      errors++;
    end else begin
      $display("PASS: %s addr=%0d -> instr=%h", label, addr, w_instr);
    end
  endtask

  initial begin
    $dumpfile("tb_imem.vcd");
    $dumpvars(0, tb_imem);

    errors = 0;

    // The four words loaded from progs/basic_test.hex, at their natural
    // word addresses (byte address = word index * 4).
    check("word 0 (ADDI x1,x0,5)",  32'd0,  32'h00500093);
    check("word 1 (ADDI x2,x0,3)",  32'd4,  32'h00300113);
    check("word 2 (ADD x3,x1,x2)",  32'd8,  32'h002081B3);
    check("word 3 (SUB x4,x1,x2)",  32'd12, 32'h40208233);

    // addr_i[1:0] must be ignored: a misaligned address still reads the
    // word it falls inside, since nothing here checks alignment yet.
    check("addr=2 reads word 0 (bits[1:0] ignored)", 32'd2, 32'h00500093);
    check("addr=15 reads word 3 (bits[1:0] ignored)", 32'd15, 32'h40208233);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
