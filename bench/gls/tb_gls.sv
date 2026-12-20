`timescale 1ns / 1ps

// Gate-level lockstep: the RTL asic_core_pipelined_top against a
// synthesized netlist of the same design (its sky130 cells turned into
// plain logic from their liberty functions by Yosys; see run_gls.sh).
// Both run the same built-in program; pc_o and retired_o are compared
// every cycle, and the two data memories word by word at the end.
//   +define+NCYC=<cycles>   how long to run
//   +define+GATE_RST=<sig>  the netlist's reset (rst_n; rst_d2 delays it
//                           two cycles, a self-test that must mismatch)
module tb_gls;
  logic clk = 0, rst_n = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */
  logic [31:0] pc_r, pc_g;
  logic        ret_r, ret_g;
  logic        rst_d1 = 0, rst_d2 = 0;
  always @(posedge clk) begin rst_d1 <= rst_n; rst_d2 <= rst_d1; end

  asic_core_pipelined_top      u_rtl (.clk_i(clk), .rst_ni(rst_n), .retired_o(ret_r), .pc_o(pc_r));
  asic_core_pipelined_top_gate u_gl  (.clk_i(clk), .rst_ni(`GATE_RST), .retired_o(ret_g), .pc_o(pc_g));

  int cyc = 0, mism = 0, nret = 0, nz = 0;
  initial begin
    repeat (3) @(negedge clk);
    rst_n = 1;
    repeat (`NCYC) begin
      @(negedge clk); cyc++;
      if (ret_r) nret++;
      if (pc_r !== pc_g || ret_r !== ret_g) begin
        if (mism < 10) $display("MISMATCH cycle %0d: rtl pc=%h ret=%b  gate pc=%h ret=%b", cyc, pc_r, ret_r, pc_g, ret_g);
        mism++;
      end
    end
    for (int w = 0; w < 256; w++) begin
      if (u_rtl.u_core.gen_dmem_sram.u_dmem.u_dmem_macro.mem[w] !==
          u_gl.\u_core.gen_dmem_sram.u_dmem.u_dmem_macro .mem[w]) begin
        if (mism < 20) $display("MEM MISMATCH word %0d: rtl %h gate %h", w,
            u_rtl.u_core.gen_dmem_sram.u_dmem.u_dmem_macro.mem[w],
            u_gl.\u_core.gen_dmem_sram.u_dmem.u_dmem_macro .mem[w]);
        mism++;
      end
      if (u_rtl.u_core.gen_dmem_sram.u_dmem.u_dmem_macro.mem[w] != 0) nz++;
    end
    $display("%0d cycles, %0d retired (RTL), %0d nonzero data words, %0d mismatches; final pc rtl %h gate %h",
             cyc, nret, nz, mism, pc_r, pc_g);
    if (mism == 0) $display("ALL TESTS PASSED"); else $display("TEST FAILED");
    $finish;
  end
endmodule
