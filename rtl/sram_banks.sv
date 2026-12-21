`timescale 1ns / 1ps

// NBANKS x sky130_sram_2kbyte_1rw1r_32x512_8 (512 x 32-bit words each) as
// one word-addressed memory with two independent ports:
//
//   Port A (clk_a): the core's port (macro port 0, read/write). A read
//     is captured with the address at a clk_a edge; the macro drives the
//     data after the following falling edge (its liberty times dout0 from
//     clk0's falling edge: ~1.8-2.6ns at TT), which leaves no room for any
//     logic before the next rising edge. So every bank's dout0 is
//     registered raw (en: !hold_a), with a registered one-hot bank select
//     aligned to it, and the bank multiplexer is an AND-OR *after* those
//     registers: rdata_a_o is the word read two edges after its address,
//     valid early in the cycle after that, same as a registered memory
//     output. 512 flops per 16 banks; the multiplexer is one AND level
//     and an OR tree.
//   Port B (clk_b): read-only (macro port 1), for the management core's
//     read-back on its own clock. rdata_b_o is combinational from the
//     macros' dout1 (after clk_b's falling edge) through a select
//     registered at the address edge; the caller registers it on clk_b.
//
// Only the addressed bank is enabled on each port (csb low), so an access
// costs one macro's power, not NBANKS.
//
// INIT_FILE (simulation only): $readmemh image of the whole memory,
// distributed into the banks' model arrays at time 0, so a testbench can
// preload a program without the loader.
module sram_banks #(
    parameter int NBANKS    = 16,
    parameter     INIT_FILE = "",
    localparam int BW       = (NBANKS > 1) ? $clog2(NBANKS) : 1,
    localparam int AW       = 9 + ((NBANKS > 1) ? $clog2(NBANKS) : 0)
) (
    // Port A: core clock domain
    input  logic          clk_a,
    input  logic          en_a,      // any access this cycle
    input  logic          we_a,
    input  logic [3:0]    wmask_a,
    input  logic [AW-1:0] addr_a,    // word address
    input  logic [31:0]   din_a,
    input  logic          hold_a,    // keep the registered read (stall)
    output logic [31:0]   rdata_a_o,
    // Port B: read-only, its own clock
    input  logic          clk_b,
    input  logic          en_b,
    input  logic [AW-1:0] addr_b,
    output logic [31:0]   rdata_b_o
);

  logic [NBANKS-1:0] cs_a, cs_b;
  if (NBANKS > 1) begin : g_dec
    for (genvar b = 0; b < NBANKS; b++) begin : g_cs
      assign cs_a[b] = en_a && addr_a[AW-1:9] == BW'(b);
      assign cs_b[b] = en_b && addr_b[AW-1:9] == BW'(b);
    end
  end else begin : g_dec1
    assign cs_a = en_a;
    assign cs_b = en_b;
  end

  // Port A select pipeline: sel_cap is the bank whose read the macros
  // captured at the last edge (its data arrives this cycle); sel_q is
  // aligned with the raw registers.
  logic [NBANKS-1:0] sel_cap_a, sel_q_a, sel_b;
  always_ff @(posedge clk_a) begin
    sel_cap_a <= cs_a & {NBANKS{!we_a}};
    if (!hold_a) sel_q_a <= sel_cap_a;
  end
  always_ff @(posedge clk_b) sel_b <= cs_b;

  logic [NBANKS*32-1:0] raw_q, dout1_all;

  for (genvar b = 0; b < NBANKS; b++) begin : g_bank
    logic [31:0] dout0;
    sky130_sram_2kbyte_1rw1r_32x512_8 u_macro (
        .clk0  (clk_a),
        .csb0  (!cs_a[b]),
        .web0  (!we_a),
        .wmask0(wmask_a),
        .addr0 (addr_a[8:0]),
        .din0  (din_a),
        .dout0 (dout0),
        .clk1  (clk_b),
        .csb1  (!cs_b[b]),
        .addr1 (addr_b[8:0]),
        .dout1 (dout1_all[32*b +: 32])
    );
    always_ff @(posedge clk_a) begin
      if (!hold_a) raw_q[32*b +: 32] <= dout0;
    end
  end

  // Bank multiplexers: one-hot AND-OR. An unselected bank's register may
  // hold anything (the macro model even drives X after each edge); the
  // AND with a zero select bit removes it.
  always_comb begin
    rdata_a_o = 32'b0;
    rdata_b_o = 32'b0;
    for (int b = 0; b < NBANKS; b++) begin
      rdata_a_o = rdata_a_o | ({32{sel_q_a[b]}} & raw_q[32*b +: 32]);
      rdata_b_o = rdata_b_o | ({32{sel_b[b]}} & dout1_all[32*b +: 32]);
    end
  end

`ifndef SYNTHESIS
  // Simulation-only preload (see header).
  if (INIT_FILE != "") begin : g_init
    for (genvar b = 0; b < NBANKS; b++) begin : g_init_bank
      logic [31:0] image [NBANKS*512];
      initial begin
        for (int w = 0; w < NBANKS*512; w++) image[w] = 32'b0;
        $readmemh(INIT_FILE, image);
        for (int w = 0; w < 512; w++) g_bank[b].u_macro.mem[w] = image[512*b + w];
      end
    end
  end
`endif

endmodule
