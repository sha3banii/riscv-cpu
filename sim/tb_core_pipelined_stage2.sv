`timescale 1ns / 1ps

// Verifies core_pipelined.sv's Stage 2 (stall-only hazard handling --
// see core_pipelined.sv's header) against sim/progs/pipeline_stage2_test.hex
// (built from pipeline_stage2.S), which specifically exercises what
// stage 1's test deliberately avoided: back-to-back data hazards
// (1 and 2 instructions apart), a load immediately consumed by the
// next instruction, a not-taken branch, a taken branch, and a JAL and
// a JALR each landing on a dependent instruction. Expected values
// hand-traced from the program (see pipeline_stage2.S's own comments
// for each one's derivation).
module tb_core_pipelined_stage2;

  logic clk;
  logic rst_n;

  core_pipelined #(
      .INIT_FILE("progs/pipeline_stage2_test.hex")
  ) DUT (
      .clk_i (clk),
      .rst_ni(rst_n)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  int errors = 0;
  task check(string name, logic [31:0] actual, logic [31:0] expected);
    if (actual !== expected) begin
      $display("FAIL: %s - expected %0d (0x%h), got %0d (0x%h)", name, expected, expected, actual, actual);
      errors++;
    end else begin
      $display("PASS: %s = %0d (0x%h)", name, actual, actual);
    end
  endtask

  initial begin
    rst_n = 0;
    repeat (2) @(posedge clk);
    rst_n = 1;

    // 33 instructions, but stalls add real cycles on top of the usual
    // ~5-cycle fill -- generous margin given this stage trades
    // correctness for speed on purpose.
    repeat (120) @(posedge clk);
    #1;

    check("x6 (add x1,x1, hazard 1 instr back)",  DUT.u_regfile.gen_regs[6].reg_inst.q_o, 32'd10);
    check("x3",  DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'd1);
    check("x7 (add x2,x2, hazard 2 instrs back)", DUT.u_regfile.gen_regs[7].reg_inst.q_o, 32'd14);
    check("x4",  DUT.u_regfile.gen_regs[4].reg_inst.q_o, 32'd42);
    check("x5 (lw back what x4 stored)", DUT.u_regfile.gen_regs[5].reg_inst.q_o, 32'd42);
    check("x8 (add x5,x5, load-use hazard)", DUT.u_regfile.gen_regs[8].reg_inst.q_o, 32'd84);

    check("x9",  DUT.u_regfile.gen_regs[9].reg_inst.q_o, 32'd3);
    check("x10", DUT.u_regfile.gen_regs[10].reg_inst.q_o, 32'd3);
    check("x11 (bne not taken -> executes)", DUT.u_regfile.gen_regs[11].reg_inst.q_o, 32'd111);
    check("x12 (add x11,x11, hazard 1 instr back)", DUT.u_regfile.gen_regs[12].reg_inst.q_o, 32'd222);

    check("x13", DUT.u_regfile.gen_regs[13].reg_inst.q_o, 32'd8);
    check("x14", DUT.u_regfile.gen_regs[14].reg_inst.q_o, 32'd8);
    check("x15 (beq taken -> must be skipped, stays 0)", DUT.u_regfile.gen_regs[15].reg_inst.q_o, 32'd0);
    check("x16 (after the taken branch)", DUT.u_regfile.gen_regs[16].reg_inst.q_o, 32'd55);

    check("x17 (jal return addr = dead_a @0x50)", DUT.u_regfile.gen_regs[17].reg_inst.q_o, 32'h00000050);
    check("x18 (dead_a must be skipped, stays 0)", DUT.u_regfile.gen_regs[18].reg_inst.q_o, 32'd0);
    check("x19", DUT.u_regfile.gen_regs[19].reg_inst.q_o, 32'd20);
    check("x22 (add x19,x19, hazard 1 instr back, post-JAL)", DUT.u_regfile.gen_regs[22].reg_inst.q_o, 32'd40);

    check("x20 (la jalr_target = 0x6c)", DUT.u_regfile.gen_regs[20].reg_inst.q_o, 32'h0000006c);
    check("x23 (jalr return addr = dead_b @0x68)", DUT.u_regfile.gen_regs[23].reg_inst.q_o, 32'h00000068);
    check("x24 (dead_b must be skipped, stays 0)", DUT.u_regfile.gen_regs[24].reg_inst.q_o, 32'd0);
    check("x25", DUT.u_regfile.gen_regs[25].reg_inst.q_o, 32'd30);
    check("x26 (add x25,x25, hazard 1 instr back, post-JALR)", DUT.u_regfile.gen_regs[26].reg_inst.q_o, 32'd60);

    check("x27", DUT.u_regfile.gen_regs[27].reg_inst.q_o, 32'd1);
    check("x28", DUT.u_regfile.gen_regs[28].reg_inst.q_o, 32'd2);
    check("x29", DUT.u_regfile.gen_regs[29].reg_inst.q_o, 32'd3);
    check("x30", DUT.u_regfile.gen_regs[30].reg_inst.q_o, 32'd4);

    // Early-resolution residual case: branch depending on an
    // immediately-preceding LOAD (stall_branch_on_ex_load) -- the one
    // case forwarding can't cover, still needs a stall.
    check("x31 (lw back what x1=5 stored)", DUT.u_regfile.gen_regs[31].reg_inst.q_o, 32'd5);
    check("x1 (dead_c must be skipped, stays 5)", DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd5);
    check("x2 (stall_taken: branch-on-load correctly taken)", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd888);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
