`timescale 1ns / 1ps

// Verifies core_pipelined.sv's Stage 1 (pipeline registers only, no
// hazard handling -- see core_pipelined.sv's header) against a
// deliberately hazard-free program: sim/progs/pipeline_stage1_test.hex
// (built from pipeline_stage1.S) keeps at least 10 independent
// instructions between any register write and its later read (well
// past the 4-instruction minimum this no-forwarding 5-stage pipeline
// needs to be safe) and never branches/jumps (PC redirect isn't wired
// yet). Expected values hand-traced from the program; see the comments
// below for each one's derivation.
module tb_core_pipelined_stage1;

  logic clk;
  logic rst_n;

  core_pipelined #(
      .INIT_FILE("progs/pipeline_stage1_test.hex")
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

    // 42 instructions, 5 stages -> last instruction reaches WB by
    // roughly cycle 46 after reset release; 60 is a generous margin.
    repeat (60) @(posedge clk);
    #1;

    // Phase 1 base values, untouched by anything later except x9.
    check("x1 (overwritten by lb)",  DUT.u_regfile.gen_regs[1].reg_inst.q_o, 32'd3);
    check("x2 (overwritten by lbu)", DUT.u_regfile.gen_regs[2].reg_inst.q_o, 32'd3);
    check("x3 (overwritten by lh)",  DUT.u_regfile.gen_regs[3].reg_inst.q_o, 32'd10);
    check("x4 (overwritten by lhu)", DUT.u_regfile.gen_regs[4].reg_inst.q_o, 32'd10);
    check("x5 unchanged",  DUT.u_regfile.gen_regs[5].reg_inst.q_o, 32'd1);
    check("x6 unchanged",  DUT.u_regfile.gen_regs[6].reg_inst.q_o, 32'd2);
    check("x7 unchanged",  DUT.u_regfile.gen_regs[7].reg_inst.q_o, 32'd7);
    check("x8 unchanged",  DUT.u_regfile.gen_regs[8].reg_inst.q_o, 32'd8);
    check("x9 (overwritten by filler addi x9,x0,0)", DUT.u_regfile.gen_regs[9].reg_inst.q_o, 32'd0);
    check("x10 unchanged", DUT.u_regfile.gen_regs[10].reg_inst.q_o, 32'd11);

    // Phase 2: R-type ALU on x1=5, x2=3 (values at the time these ran,
    // before x1/x2 were later overwritten by the load-back phase).
    check("x11 = add 5,3",  DUT.u_regfile.gen_regs[11].reg_inst.q_o, 32'd8);
    check("x12 = sub 5,3",  DUT.u_regfile.gen_regs[12].reg_inst.q_o, 32'd2);
    check("x13 = and 5,3",  DUT.u_regfile.gen_regs[13].reg_inst.q_o, 32'd1);
    check("x14 = or 5,3",   DUT.u_regfile.gen_regs[14].reg_inst.q_o, 32'd7);
    check("x15 = xor 5,3",  DUT.u_regfile.gen_regs[15].reg_inst.q_o, 32'd6);
    check("x16 = sll 5,3",  DUT.u_regfile.gen_regs[16].reg_inst.q_o, 32'd40);
    check("x17 = srl 5,3",  DUT.u_regfile.gen_regs[17].reg_inst.q_o, 32'd0);
    check("x18 = sra 5,3",  DUT.u_regfile.gen_regs[18].reg_inst.q_o, 32'd0);
    check("x19 = slt 5,3",  DUT.u_regfile.gen_regs[19].reg_inst.q_o, 32'd0);
    check("x20 = sltu 5,3", DUT.u_regfile.gen_regs[20].reg_inst.q_o, 32'd0);

    // Phase 3: I-type ALU on x1=5.
    check("x21 = andi 5,3",  DUT.u_regfile.gen_regs[21].reg_inst.q_o, 32'd1);
    check("x22 = ori 5,3",   DUT.u_regfile.gen_regs[22].reg_inst.q_o, 32'd7);
    check("x23 = xori 5,3",  DUT.u_regfile.gen_regs[23].reg_inst.q_o, 32'd6);
    check("x24 = slti 5,3",  DUT.u_regfile.gen_regs[24].reg_inst.q_o, 32'd0);
    check("x25 = sltiu 5,3", DUT.u_regfile.gen_regs[25].reg_inst.q_o, 32'd0);
    check("x26 = slli 5,1",  DUT.u_regfile.gen_regs[26].reg_inst.q_o, 32'd10);
    check("x27 = srli 5,1",  DUT.u_regfile.gen_regs[27].reg_inst.q_o, 32'd2);
    check("x28 = srai 5,1",  DUT.u_regfile.gen_regs[28].reg_inst.q_o, 32'd2);

    // Phase 4: LUI/AUIPC. auipc is at address 0x74 (confirmed via
    // objdump when this program was assembled) -> x30 = 0x74 + 0x1000.
    check("x29 = lui 0x12345",  DUT.u_regfile.gen_regs[29].reg_inst.q_o, 32'h12345000);
    check("x30 = auipc 1",      DUT.u_regfile.gen_regs[30].reg_inst.q_o, 32'h00001074);

    // Phase 5: store x1=5/x2=3/x3=10 to addresses 0/4/8, then load
    // them back (x31=lw word@0, x1=lb byte@4, x2=lbu byte@4,
    // x3=lh half@8, x4=lhu half@8) -- values already asserted above
    // reflect the LOADED-BACK results, this just confirms the extra
    // destination register from the word load.
    check("x31 = lw word@0 (stored x1=5)", DUT.u_regfile.gen_regs[31].reg_inst.q_o, 32'd5);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
