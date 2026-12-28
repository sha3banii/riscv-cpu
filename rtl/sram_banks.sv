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
// WIDE: consecutive words alternate between an even bank and the odd one after
// it, so one address reaches two words, 8 bytes, at once: bank = {upper address
// bits, bit 0}. half_i says which of the two (the caller decodes bit 0), and the
// odd bank has its own write data. rdata2_o is then {odd word, even word}, an
// unselected one reading 0; rdata_o is meant for accesses to one word.
//
// DUAL (with WIDE): two accesses per cycle, to different pairs of banks. The one above, and a second one,
// both words of a pair, enabled per bank by b_cs_i. The address and the write enable then come per pair, on
// pair_ad_i and pair_we_i (addr_i still selects the first access's bank); its data are on
// rdatab_d_o and, a cycle later, rdatab_o.
//
// NBANKS is a power of two or 12 (3 groups of 4). With 12, the upper quarter of
// the address range is a second view of the third one: a program finds the same
// memory at its end (0xC000-0xFFFF) as at 0x8000-0xBFFF.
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
    parameter bit WIDE      = 1'b0,
    parameter bit DUAL      = 1'b0,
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
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [1:0]    half_i,    // WIDE only, like din_hi_i
    input  logic [31:0]   din_hi_i,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic          hold_i,    // keep the registered read (stall)
    output logic [31:0]   rdata_d_o,
    output logic [31:0]   rdata_o,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic          en2_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [63:0]   rdata2_o,  // [31:0] only, if not WIDE
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [(NBANKS+1)/2-1:0][9:0] pair_ad_i,   // these: DUAL only
    input  logic [(NBANKS+1)/2-1:0]      pair_we_i,
    input  logic [NBANKS-1:0]            b_cs_i,
    input  logic                         b_we_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [63:0]   rdatab_d_o,
    output logic [63:0]   rdatab_o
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
    localparam int HN = (NBANKS + (1 << LW) - 1) >> LW;    // groups
    logic [HN-1:0] hi;
    logic [(1<<LW)-1:0] lo;
    for (genvar h = 0; h < HN; h++) begin : g_hi
      if (HW == 2 && HN == 3 && h == 2) begin : g_top
        keep_and #(.W(2)) u_hi (.a_i({en_i, addr_i[AW-1]}), .y_o(hi[h]));
      end else if (HW > 0) begin : g_and
        localparam logic [HW-1:0] INV = HW'(~h);   // not ~HW'(h): Yosys 0.46 drops that ~
        keep_and #(.W(HW + 1)) u_hi (.a_i({en_i, addr_i[AW-1 -: HW] ^ INV}), .y_o(hi[h]));
      end else begin : g_en
        assign hi[h] = en_i;
      end
    end
    for (genvar l = 0; l < (1 << LW); l++) begin : g_lo
      if (WIDE) begin : g_wide          // NBANKS >= 4
        keep_and #(.W(2)) u_lo (.a_i({addr_i[11] ^ (l < 2), half_i[l % 2]}), .y_o(lo[l]));
      end else begin : g_narrow
        localparam logic [LW-1:0] INV = LW'(~l);
        keep_and #(.W(LW)) u_lo (.a_i(addr_i[10 +: LW] ^ INV), .y_o(lo[l]));
      end
    end
    for (genvar b = 0; b < NBANKS; b++) begin : g_cs
      assign cs[b] = hi[b >> LW] && lo[b % (1 << LW)];
      logic en;
      if (DUAL) keep_sel u_cs (.hit_i(hi[b >> LW]), .use_i(lo[b % (1 << LW)]), .a_i(1'b1), .b_i(b_cs_i[b]), .y_o(en));
      else      keep_and #(.W(2)) u_cs (.a_i({hi[b >> LW], lo[b % (1 << LW)]}), .y_o(en));
      keep_buf #(.BIG(1'b1)) u_buf (.a_i(en), .y_o(cs_en[b]));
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
    logic [9:0] ad;
    logic       we;
    assign ad = DUAL ? pair_ad_i[b/2] : WIDE ? addr_i[10:1] : addr_i[9:0];
    assign we = DUAL ? pair_we_i[b/2] : we_i;
`ifdef NN_FPGA   // one block RAM, its contents from <INIT_FILE>.<bank> (fpga/split_hex.py)
    fpga_sram #(.INIT_FILE(INIT_FILE), .BANK(b)) u_macro (
        .clk_i(clk_i), .en_i(cs_en[b]), .we_i(we), .addr_i(ad),
        .ben_i({ben[32*b + 24], ben[32*b + 16], ben[32*b + 8], ben[32*b]}),
        .di_i((WIDE && b % 2 == 1) ? din_hi_i : din_i), .do_o(bank_do[32*b +: 32]));
`else
    CF_SRAM_1024x32 u_macro (
        .CLKin    (clk_i),
        .EN       (cs_en[b]),
        .R_WB     (!we),
        .BEN      (ben[32*b +: 32]),
        .AD       (ad),
        .DI       ((WIDE && b % 2 == 1) ? din_hi_i : din_i),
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
`endif
  end

  if (DUAL) begin : g_dual
    logic [NBANKS-1:0] selb_q;
    logic              b_rd_q;
    always_ff @(posedge clk_i) begin
      selb_q <= b_cs_i & {NBANKS{!b_we_i}};
      b_rd_q <= b_cs_i != '0 && !b_we_i;
    end
    always_comb begin
      rdatab_d_o = 64'b0;
      for (int b = 0; b < NBANKS; b++) rdatab_d_o[32*(b%2) +: 32] |= bank_do[32*b +: 32] & {32{selb_q[b]}};
    end
    nn_reg #(.W(64)) u_rb (.clk_i(clk_i), .en_i(b_rd_q), .d_i(rdatab_d_o), .q_o(rdatab_o));
  end else begin : g_no_dual
    assign rdatab_d_o = 64'b0;
    assign rdatab_o   = 64'b0;
  end

  // An unselected bank's output may be anything; the AND removes it.
  logic [1:0][31:0] half_d;            // even and odd banks
  always_comb begin
    half_d = '0;
    for (int b = 0; b < NBANKS; b++)
      half_d[b % 2] = half_d[b % 2] | ({32{sel_q[b]}} & bank_do[32*b +: 32]);
  end
  assign rdata_d_o = half_d[0] | half_d[1];

  keep_reg #(.W(32), .COPY(COPY)) u_rdata (
      .clk_i(clk_i), .en_i(!hold_i), .d_i(rdata_d_o), .q_o(rdata_o)
  );
  if (RD2) begin : g_rd2
    nn_reg #(.W(32)) u_rdata2 (.clk_i(clk_i), .en_i(en2_i), .d_i(WIDE ? half_d[0] : rdata_d_o), .q_o(rdata2_o[31:0]));
    if (WIDE) begin : g_hi
      nn_reg #(.W(32)) u_rdata2 (.clk_i(clk_i), .en_i(en2_i), .d_i(half_d[1]), .q_o(rdata2_o[63:32]));
    end else begin : g_lo
      assign rdata2_o[63:32] = 32'b0;
    end
  end else begin : g_no_rd2
    assign rdata2_o = 64'b0;
  end

`ifndef SYNTHESIS
`ifndef NN_FPGA
  // Simulation-only preload (see header).
  if (INIT_FILE != "") begin : g_init
    for (genvar b = 0; b < NBANKS; b++) begin : g_init_bank
      logic [31:0] image [NBANKS*1024];
      initial begin
        for (int w = 0; w < NBANKS*1024; w++) image[w] = 32'b0;
        $readmemh(INIT_FILE, image);
        for (int w = 0; w < 1024; w++) g_bank[b].u_macro.mem[w] = image[WIDE ? 2048*(b/2) + 2*w + b%2 : 1024*b + w];
      end
    end
  end
`endif
`endif

endmodule
