`timescale 1ns / 1ps

// Runs kws_bench.c on the chip's core configuration (16KB + 64KB of SRAM,
// 48KB with the accelerator, LOAD_FMT_WB) and measures each inference: from the input being ready to the
// core having stored all 12 outputs. Compares every output with the vectors.
module tb_kws_accel #(
    parameter bit ACCEL = 1'b1,
    parameter     IMEM_HEX = "imem.hex",
    parameter     DMEM_HEX = "dmem.hex",
    parameter     VEC_HEX  = "vectors.hex",
    parameter int NVEC = 4
);
  logic clk = 0, rst_n = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */
  core_pipelined #(
      .INIT_FILE(IMEM_HEX), .IMEM_DEPTH_WORDS(4096), .DMEM_DEPTH_BYTES('h10000), .DMEM_INIT_FILE(DMEM_HEX), .LOAD_FMT_WB(1'b1),
      .USE_SRAM_IMEM(1'b1), .USE_SRAM_DMEM(1), .IMEM_BANKS(4), .DMEM_BANKS(ACCEL ? 12 : 16), .ACCEL(ACCEL)
  ) DUT (.clk_i(clk), .rst_ni(rst_n), .ld_en_i(1'b0), .ld_imem_i(1'b0), .ld_we_i(1'b0),
         .ld_re_i(1'b0), .ld_addr_i(32'b0), .ld_data_i(32'b0));

  // The mailbox, at 0xF000: in the last bank, or, with the accelerator, in the
  // last two of 12, which its words alternate between.
  localparam int B1 = ACCEL ? 11 : 15, B0 = B1 - 1;
  `define BANK(b) DUT.gen_dmem_sram.u_dmem.u_banks.g_bank[b].u_macro.mem
  function automatic logic [31:0] mb(int w);
    return !ACCEL ? `BANK(B1)[w] : w % 2 == 1 ? `BANK(B1)[512 + w/2] : `BANK(B0)[512 + w/2];
  endfunction
  function automatic void mb_set(int w, logic [31:0] x);
    if (!ACCEL) `BANK(B1)[w] = x; else if (w % 2 == 1) `BANK(B1)[512 + w/2] = x; else `BANK(B0)[512 + w/2] = x;
  endfunction
  logic [7:0] vec [NVEC*502];
  longint cyc = 0, t0, total = 0, tmark, best = 0, worst = 0;
  int bad = 0;
  logic [31:0] mark_q = 0;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (mb('hC1) != mark_q) begin
      mark_q <= mb('hC1);
      if (t0 != 0 && total == 0) $display("  mark %0d at %0d", mb('hC1), cyc - t0);
    end
  end
`ifndef NL    // NL: nn_accel is a netlist without these names
  if (ACCEL) begin : g_mon
    `define ACC DUT.gen_dmem_sram.g_accel.u_accel_port.u_accel
    int op = 0;
    longint macs = 0, port = 0, blocked = 0, busy = 0, idle = 0;
    always @(posedge clk) if (total == 0) begin
      if (`ACC.state == 3) begin
        $display("  accelerator operation %0d starts at %0d", op, cyc - t0);
        op <= op + 1;
      end
      if (`ACC.busy_o) begin
        busy <= busy + 1;
        if (`ACC.gnt) port <= port + 1;
        if (`ACC.core_req_i && `ACC.req_v) blocked <= blocked + 1;
        if (`ACC.mem_re_o && `ACC.req_tag.mac) macs <= macs + 8*(`ACC.c_dw ? 64'($countones(`ACC.req_tag.rv)) : 64'(`ACC.req_tag.nr) + 1);
      end
    end
  end
`endif

`ifdef POWER_VCD
  // Activity for asic/nn_accel/power.sh (power_main.cpp writes the VCD while
  // it is on): 100 windows of 50 cycles spread over the first inference; with
  // +idle, 2,000 cycles before the accelerator's first operation.
  import "DPI-C" function void vcd_on(input bit on);
  initial begin
    wait (t0 != 0);
    if ($test$plusargs("idle") != 0) begin
      repeat (2000) @(negedge clk);
      vcd_on(1); repeat (2000) @(negedge clk); vcd_on(0);
    end else for (int w = 0; w < 100; w++) begin
      while (cyc - t0 < 64'(w) * 2470 + 1210) @(negedge clk);
      vcd_on(1); repeat (50) @(negedge clk); vcd_on(0);
    end
  end
`endif

  initial begin
    $readmemh(VEC_HEX, vec);
    t0 = 0;
    repeat (3) @(posedge clk);
    #1 rst_n = 1;
    for (int v = 0; v < NVEC; v++) begin
      while (mb('hC0) != 1) @(posedge clk);
      #1;
      for (int i = 0; i < 492; i += 4) mb_set(i/4, {i < 488 ? vec[v*502 + i + 3] : 8'b0, i < 488 ? vec[v*502 + i + 2] : 8'b0, vec[v*502 + i + 1], vec[v*502 + i]});
      mb_set('h80, 32'hA5A5A5A5); mb_set('h81, 32'hA5A5A5A5); mb_set('h82, 32'hA5A5A5A5);
      mb_set('hC0, 2);
      t0 = cyc;
      while (mb('hC0) != 1) begin
        @(posedge clk);
        if (cyc - t0 > 60_000_000) begin $display("TIMEOUT"); $finish; end
        #1;
      end
      if (v == 0) best = cyc - t0;
      if (cyc - t0 < best) best = cyc - t0;
      if (cyc - t0 > worst) worst = cyc - t0;
      total += cyc - t0;
      for (int i = 0; i < 12; i++)
        if (8'(mb('h80 + i/4) >> 8*(i%4)) !== vec[v*502 + 490 + i]) bad++;
    end
    $display("%0d inferences, %0d of %0d outputs wrong; cycles per inference: mean %0d (min %0d, max %0d)",
             NVEC, bad, 12*NVEC, total/NVEC, best, worst);
    if (bad == 0) $display("ALL TESTS PASSED"); else $display("FAILED");
    $finish;
  end
`ifndef NL
  if (ACCEL) begin : g_rep
    final $display("  accelerator, first inference: busy %0d cycles, %0d port accesses, %0d MACs, %0d cycles lost to the core",
                   g_mon.busy, g_mon.port, g_mon.macs, g_mon.blocked);
  end
`endif
endmodule
