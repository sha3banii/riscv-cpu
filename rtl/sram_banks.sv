`timescale 1ns / 1ps

// NBANKS x CF_SRAM_1024x32 (ChipFoundry's 4KB single-port SRAM, 1024 x 32-bit
// words each) as one word-addressed memory.
//
// A read is captured with the address at a clk_i edge, and the macro drives the
// data after that same edge (2.5ns at TT, up to 5.2ns at SS, load included).
// The rest of the cycle is free for logic, so the bank multiplexer (one-hot
// AND-OR) comes before the output register:
//   rdata_d_o  the word read at the last edge, late in this cycle: the output
//              register's next state, for a user that also derives something
//              from it (imem_pipelined's predecode);
//   rdata_o    registered (en: !hold_i): the word read two edges after its
//              address, a registered-memory read.
// (The OpenRAM macros used until 2026-12-21 drove their data after the falling
// edge: every bank then needed its own 32-bit register, and the multiplexer sat
// behind them, on the fetch loop's critical path.)
//
// Only the addressed bank is enabled, so an access costs one macro's power.
//
// MASK_TREE: each byte-write signal drives 8 pins of every bank, 128 in all.
// Left to the layout tool that was one wire with 12 buffers in a row (4ns), so
// the tree is built here: a branch per corner of the floorplan (16 banks as in
// asic/caravel_wrapper/macro_placement.cfg: bits 2:1 of the bank number), then
// a buffer per 4 pins.
//
// INIT_FILE (simulation only): $readmemh image of the whole memory, distributed
// into the banks' model arrays at time 0.
module sram_banks #(
    parameter int NBANKS    = 16,
    parameter     INIT_FILE = "",
    // Distinguishes the output registers' keep_reg copies (see keep_dup.sv).
    parameter int COPY      = 2,
    parameter bit MASK_TREE = 1'b0,
    // 1: the enables come decoded on cs_i (en_i and addr_i's bank bits unused).
    parameter bit EXT_CS    = 1'b0,
    // 1: rdata2_o, a second output register with its own enable.
    parameter bit RD2       = 1'b0,
    localparam int BW       = (NBANKS > 1) ? $clog2(NBANKS) : 1,
    localparam int AW       = 10 + ((NBANKS > 1) ? $clog2(NBANKS) : 0)
) (
    input  logic          clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic          en_i,      // any access this cycle
    input  logic [NBANKS-1:0] cs_i,  // EXT_CS: the bank accessed, one-hot
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic          we_i,
    input  logic [3:0]    wmask_i,
    input  logic [AW-1:0] addr_i,    // word address
    input  logic [31:0]   din_i,
    input  logic          hold_i,    // keep the registered read (stall)
    output logic [31:0]   rdata_d_o,
    output logic [31:0]   rdata_o,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic          en2_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0]   rdata2_o
);

  logic [NBANKS-1:0] cs, cs_en;
  if (EXT_CS) begin : g_ext
    for (genvar b = 0; b < NBANKS; b++) begin : g_cs
      assign cs[b] = cs_i[b];
      keep_buf #(.BIG(1'b1)) u_buf (.a_i(cs[b]), .y_o(cs_en[b]));
    end
  end else if (NBANKS > 1) begin : g_dec
    // The bank number is the last address bit to settle, and its decoder drives
    // wires across the chip: left to synthesis it was the chip's slowest path
    // after routing. So: the upper bits with the enable and the lower two are
    // decoded apart, then one AND and one large buffer per bank.
    localparam int HW = (BW > 2) ? BW - 2 : 0;
    localparam int LW = BW - HW;
    logic [(1<<HW)-1:0] hi;
    logic [(1<<LW)-1:0] lo;
    for (genvar h = 0; h < (1 << HW); h++) begin : g_hi
      if (HW > 0) begin : g_and
        localparam logic [HW-1:0] INV = ~HW'(h);
        keep_and #(.W(HW + 1)) u_hi (.a_i({en_i, addr_i[AW-1 -: HW] ^ INV}), .y_o(hi[h]));
      end else begin : g_en
        assign hi[h] = en_i;
      end
    end
    for (genvar l = 0; l < (1 << LW); l++) begin : g_lo
      localparam logic [LW-1:0] INV = ~LW'(l);
      keep_and #(.W(LW)) u_lo (.a_i(addr_i[10 +: LW] ^ INV), .y_o(lo[l]));
    end
    for (genvar b = 0; b < NBANKS; b++) begin : g_cs
      keep_and #(.W(2)) u_cs (.a_i({hi[b >> LW], lo[b % (1 << LW)]}), .y_o(cs[b]));
      keep_buf #(.BIG(1'b1)) u_buf (.a_i(cs[b]), .y_o(cs_en[b]));
    end
  end else begin : g_dec1
    assign cs = en_i;
    assign cs_en = cs;
  end

  // The bank whose read the macros captured at the last edge.
  logic [NBANKS-1:0] sel_q;
  always_ff @(posedge clk_i) sel_q <= cs & {NBANKS{!we_i}};

  logic [NBANKS*32-1:0] bank_do;
  logic [NBANKS*32-1:0] ben;
  if (MASK_TREE) begin : g_mask_tree
    logic [3:0][3:0] corner;   // [corner][byte]
    for (genvar y = 0; y < 4; y++) begin : g_byte
      for (genvar c = 0; c < 4; c++) begin : g_corner
        keep_buf #(.BIG(1'b1)) u_c (.a_i(wmask_i[y]), .y_o(corner[c][y]));
      end
      for (genvar b = 0; b < NBANKS; b++) begin : g_leaf
        for (genvar h = 0; h < 2; h++) begin : g_half
          logic leaf;
          keep_buf u_l (.a_i(corner[(b / 2) % 4][y]), .y_o(leaf));
          assign ben[32*b + 8*y + 4*h +: 4] = {4{leaf}};
        end
      end
    end
  end else begin : g_mask_plain
    assign ben = {NBANKS{{8{wmask_i[3]}}, {8{wmask_i[2]}}, {8{wmask_i[1]}}, {8{wmask_i[0]}}}};
  end
  for (genvar b = 0; b < NBANKS; b++) begin : g_bank
    CF_SRAM_1024x32 u_macro (
        .CLKin    (clk_i),
        .EN       (cs_en[b]),
        .R_WB     (!we_i),
        .BEN      (ben[32*b +: 32]),
        .AD       (addr_i[9:0]),
        .DI       (din_i),
        .DO       (bank_do[32*b +: 32]),
        // Test modes off; internal power switches unused, so their gates are
        // held high (the macro's integration guide, 1.2.6.4).
        .SM       (1'b0),
        .TM       (1'b0),
        .WLBI     (1'b0),
        .WLOFF    (1'b0),
        .ScanInCC (1'b0),
        .ScanInDL (1'b0),
        .ScanInDR (1'b0),
        /* verilator lint_off PINCONNECTEMPTY */
        .ScanOutCC(),
        /* verilator lint_on PINCONNECTEMPTY */
        .vpwrac   (1'b1),
        .vpwrpc   (1'b1)
    );
  end

  // An unselected bank's output may be anything; the AND removes it.
  always_comb begin
    rdata_d_o = 32'b0;
    for (int b = 0; b < NBANKS; b++)
      rdata_d_o = rdata_d_o | ({32{sel_q[b]}} & bank_do[32*b +: 32]);
  end

  keep_reg #(.W(32), .COPY(COPY)) u_rdata (
      .clk_i(clk_i), .en_i(!hold_i), .d_i(rdata_d_o), .q_o(rdata_o)
  );
  if (RD2) begin : g_rd2
    nn_reg #(.W(32)) u_rdata2 (.clk_i(clk_i), .en_i(en2_i), .d_i(rdata_d_o), .q_o(rdata2_o));
  end else begin : g_no_rd2
    assign rdata2_o = 32'b0;
  end

`ifndef SYNTHESIS
  // Simulation-only preload (see header).
  if (INIT_FILE != "") begin : g_init
    for (genvar b = 0; b < NBANKS; b++) begin : g_init_bank
      logic [31:0] image [NBANKS*1024];
      initial begin
        for (int w = 0; w < NBANKS*1024; w++) image[w] = 32'b0;
        $readmemh(INIT_FILE, image);
        for (int w = 0; w < 1024; w++) g_bank[b].u_macro.mem[w] = image[1024*b + w];
      end
    end
  end
`endif

endmodule
