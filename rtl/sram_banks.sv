`timescale 1ns / 1ps

// NBANKS x sky130_sram_2kbyte_1rw1r_32x512_8 (512 x 32-bit words each) as
// one word-addressed memory:
//
//   Port A (clk_a): macro port 0, read/write. A read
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
//   The macros' second port (port 1) is not used: the management core
//   reads memory through port A too, via the loader while the core is
//   held in reset (riscv_soc). An earlier version gave it its own port-1
//   read-back multiplexer on the bus clock: NBANKS*32 more long wires to a
//   central multiplexer, and the first full layout (48 macros) congested
//   in global routing (2026-12-21).
//
// Only the addressed bank is enabled (csb low), so an access costs one
// macro's power, not NBANKS.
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
    // For a user that selects the bank itself, in parallel with rdata_a_o
    // (imem_pipelined's predecode): every bank's raw register, and the
    // next state of the one-hot select that goes with them (register it
    // with the same !hold_a enable).
    output logic [NBANKS*32-1:0] raw_a_o,
    output logic [NBANKS-1:0]    sel_d_a_o
);

  logic [NBANKS-1:0] cs_a;
  if (NBANKS > 1) begin : g_dec
    for (genvar b = 0; b < NBANKS; b++) begin : g_cs
      assign cs_a[b] = en_a && addr_a[AW-1:9] == BW'(b);
    end
  end else begin : g_dec1
    assign cs_a = en_a;
  end

  // Port A select pipeline: sel_cap is the bank whose read the macros
  // captured at the last edge (its data arrives this cycle); sel_q is
  // aligned with the raw registers. sel_q is registered once per output
  // byte (keep_reg, so synthesis can't merge the copies): a single flop
  // per bank drove 32 AND gates and the instruction decode behind them
  // through a three-level buffer tree, ~0.8ns of the fetch loop at TT
  // (runs/fl1, 2026-12-21).
  logic [NBANKS-1:0] sel_cap_a;
  logic [NBANKS-1:0] sel_q_a [4];
  always_ff @(posedge clk_a) sel_cap_a <= cs_a & {NBANKS{!we_a}};
  for (genvar y = 0; y < 4; y++) begin : g_sel
    keep_reg #(.W(NBANKS), .COPY(24 + y)) u_sel (
        .clk_i(clk_a), .en_i(!hold_a), .d_i(sel_cap_a), .q_o(sel_q_a[y])
    );
  end

  logic [NBANKS*32-1:0] raw_q;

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
        .clk1  (1'b0),
        .csb1  (1'b1),        // port 1 unused (see header)
        .addr1 (9'b0),
        /* verilator lint_off PINCONNECTEMPTY */
        .dout1 ()
        /* verilator lint_on PINCONNECTEMPTY */
    );
    always_ff @(posedge clk_a) begin
      if (!hold_a) raw_q[32*b +: 32] <= dout0;
    end
  end

  // Bank multiplexer: one-hot AND-OR. An unselected bank's register may
  // hold anything (the macro model even drives X after each edge); the
  // AND with a zero select bit removes it.
  always_comb begin
    rdata_a_o = 32'b0;
    for (int b = 0; b < NBANKS; b++)
      for (int y = 0; y < 4; y++)
        rdata_a_o[8*y +: 8] = rdata_a_o[8*y +: 8] | ({8{sel_q_a[y][b]}} & raw_q[32*b + 8*y +: 8]);
  end

  assign raw_a_o   = raw_q;
  assign sel_d_a_o = sel_cap_a;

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
