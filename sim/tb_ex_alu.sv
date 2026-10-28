`timescale 1ns / 1ps

// Checks ex_alu.sv (+ ex_alu_decode.sv) against the reference alu.sv and
// the pipelined core's previous result mux, for every alu_op and for the
// JAL/JALR/LUI/AUIPC overrides: directed corner values (0, 1, -1, the
// sign boundaries, shift amounts 0/1/31) crossed with every op, plus
// 20,000 random operand pairs per op. Also checks ks_adder.sv directly
// (both FAST settings) against `+` with random carry-in.
module tb_ex_alu;

  logic [31:0] a, b, pc4, imm, pcimm;
  logic [3:0]  op;
  logic        jal, jalr, lui, auipc;
  logic [11:0] sel;
  logic        sub;
  logic [31:0] got, ref_alu, expected;

  ex_alu_decode u_dec (
      .alu_op_i(op), .jal_i(jal), .jalr_i(jalr), .lui_i(lui), .auipc_i(auipc),
      .sel_o(sel), .sub_o(sub)
  );
  ex_alu #(.FAST(1'b1)) u_dut (
      .a_i(a), .b_i(b), .a_add_i(a), .b_add_i(b), .sub_i(sub), .sel_i(sel),
      .pc_plus_4_i(pc4), .imm_i(imm), .pc_plus_imm_i(pcimm), .result_o(got)
  );
  alu u_ref (.a_i(a), .b_i(b), .op_i(op), .result_o(ref_alu));

  logic [31:0] ka, kb, ksum;
  logic        kcin, kcout;
  ks_adder #(.W(32), .FAST(1'b1)) u_ks  (.a_i(ka), .b_i(kb), .cin_i(kcin), .sum_o(ksum), .cout_o(kcout));
  logic [31:0] ksum0; logic kcout0;
  ks_adder #(.W(32), .FAST(1'b0)) u_ks0 (.a_i(ka), .b_i(kb), .cin_i(kcin), .sum_o(ksum0), .cout_o(kcout0));

  int errors = 0;
  int checks = 0;

  task automatic check_one;
    #1;
    expected = (jal || jalr) ? pc4 : lui ? imm : auipc ? pcimm : ref_alu;
    checks++;
    if (got !== expected) begin
      if (errors < 20)
        $display("FAIL: op=%b jal=%b jalr=%b lui=%b auipc=%b a=%h b=%h -> got %h expected %h",
                 op, jal, jalr, lui, auipc, a, b, got, expected);
      errors++;
    end
  endtask

  logic [31:0] corners [0:9];

  initial begin
    corners[0] = 32'h0000_0000; corners[1] = 32'h0000_0001; corners[2] = 32'hFFFF_FFFF;
    corners[3] = 32'h8000_0000; corners[4] = 32'h7FFF_FFFF; corners[5] = 32'h0000_001F;
    corners[6] = 32'h8000_0001; corners[7] = 32'hAAAA_AAAA; corners[8] = 32'h5555_5555;
    corners[9] = 32'h0000_0020;
    pc4 = 32'h1234_5678; imm = 32'hABCD_E000; pcimm = 32'h0F0F_0F0F;
    {jal, jalr, lui, auipc} = 4'b0000;

    for (int o = 0; o < 16; o++) begin
      op = o[3:0];
      for (int i = 0; i < 10; i++)
        for (int j = 0; j < 10; j++) begin
          a = corners[i]; b = corners[j]; check_one();
        end
      for (int r = 0; r < 20000; r++) begin
        a = $urandom; b = $urandom; check_one();
      end
    end

    // Non-ALU results override any alu_op.
    for (int k = 0; k < 4; k++)
      for (int o = 0; o < 16; o++) begin
        {jal, jalr, lui, auipc} = 4'b1000 >> k;
        op = o[3:0];
        a = $urandom; b = $urandom; pc4 = $urandom; imm = $urandom; pcimm = $urandom;
        check_one();
      end
    {jal, jalr, lui, auipc} = 4'b0000;

    for (int r = 0; r < 200000; r++) begin
      ka = $urandom; kb = $urandom; kcin = 1'($urandom);
      #1;
      checks++;
      if ({kcout, ksum} !== ({1'b0, ka} + {1'b0, kb} + {32'b0, kcin}) ||
          {kcout0, ksum0} !== {kcout, ksum}) begin
        if (errors < 20) $display("FAIL: %h + %h + %b -> ks %b_%h beh %b_%h",
                                  ka, kb, kcin, kcout, ksum, kcout0, ksum0);
        errors++;
      end
    end

    $display("%0d checks", checks);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
