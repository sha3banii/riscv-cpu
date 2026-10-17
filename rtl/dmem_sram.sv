`timescale 1ns / 1ps

// Data memory backed by a real OpenRAM-generated sky130 SRAM macro --
// sky130_sram_1kbyte_1rw1r_32x256_8: natively 32 bits wide, 256 words
// deep (1024 bytes, matching dmem.sv's capacity exactly -- confirmed
// clean, no vendor-file inconsistency this time: ADDR_WIDTH=8 really
// does mean 256 words, and DATA_WIDTH=32 with no spare bit). Dual-port
// (1rw1r), same macro family as the original 4-lane version -- but one
// instance instead of four, since this one is already 32 bits wide
// and has a 4-bit write mask (one per byte) built in. No lane-select/
// per-lane din routing logic needed at all.
//
// This replaces an earlier attempt at a single-port 32x256 macro
// (sky130_sram_1kbyte_1rw_32x256_8): smaller in principle (~0.107mm^2
// vs this macro's ~0.191mm^2), but that macro has no publicly
// available Liberty (timing) or GDS view anywhere found after an
// extensive search (see docs/design-notes.md's 2026-10-17 entries) --
// it appears to be a one-off from a single shuttle project, never
// fully characterized or published elsewhere. This macro has complete,
// verified-correct-units LEF/LIB/Verilog/GDS, all sourced from the
// same local PDK bundle that already powered a real, clean OpenLane
// run -- chosen for being actually usable today over a smaller macro
// that isn't. Still ~4.3x smaller than the original 4-lane approach
// (~0.191mm^2 vs ~0.813mm^2) for the same 1024-byte capacity.
//
// The second port (clk1/csb1/addr1/dout1) is unused -- tied off, same
// as the original 4-lane version did on each of its 4 instances.
//
// Same external interface as dmem.sv, and the same two real
// differences from it as the previous dmem_sram.sv versions had:
//   1. Halfword/word accesses must be naturally aligned (addr_i[0]=0
//      for halfword, addr_i[1:0]=00 for word) -- a multi-byte access
//      can't cross a word boundary, since the macro is addressed by
//      whole 32-bit words. dmem.sv (the flip-flop array) has no such
//      restriction, but nothing in decoder.sv/core.sv generates a
//      misaligned access anyway.
//   2. One extra cycle of latency versus dmem.sv, from the macro's own
//      registered read (byte_sel/size are latched here so the
//      read-assembly mux uses the same cycle's dout0 value they
//      correspond to) -- see the testbench for the exact timing.
module dmem_sram (
    input  logic        clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0] addr_i,   // byte address; only bits [9:0] used
                                   // (1024-byte range) -- see imem.sv
                                   // for why the full width is kept
                                   // anyway
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic        we_i,
    input  logic [31:0] wdata_i,
    input  logic [1:0]  size_i,   // 00=byte, 01=halfword, 10=word
    output logic [31:0] rdata_o
);

  logic [7:0] word_addr;  // 256 words, 8 bits -- matches ADDR_WIDTH
                          // exactly, no restriction needed this time
  logic [1:0] byte_sel;
  assign word_addr = addr_i[9:2];
  assign byte_sel   = addr_i[1:0];

  // Which byte(s) this access touches -- feeds the macro's own wmask0
  // directly (no per-lane instance selection needed, unlike the
  // 4-macro version this replaces).
  logic [3:0] wmask0;
  always_comb begin
    case (size_i)
      2'b00:   wmask0 = 4'b0001 << byte_sel;             // byte: one byte
      2'b01:   wmask0 = 4'b0011 << {byte_sel[1], 1'b0};  // halfword: a pair
      default: wmask0 = 4'b1111;                         // word: all four
    endcase
  end

  // Byte/halfword store data always sits in wdata_i's LOW bits (same
  // contract as dmem.sv). Replicating it across every byte position of
  // din0 is safe regardless of which position wmask0 actually selects
  // -- the macro only writes the masked byte(s), so the unmasked
  // copies are simply ignored, not a correctness risk.
  logic [31:0] din0;
  always_comb begin
    case (size_i)
      2'b00:   din0 = {4{wdata_i[7:0]}};
      2'b01:   din0 = {wdata_i[15:8], wdata_i[7:0], wdata_i[15:8], wdata_i[7:0]};
      default: din0 = wdata_i;
    endcase
  end

  // Latched the same cycle the address is presented, so when dout0
  // becomes valid (one cycle later), these still describe that access.
  logic [1:0] byte_sel_reg;
  logic [1:0] size_reg;
  always_ff @(posedge clk_i) begin
    byte_sel_reg <= byte_sel;
    size_reg     <= size_i;
  end

  logic [31:0] dout0;

  sky130_sram_1kbyte_1rw1r_32x256_8 u_dmem_macro (
      .clk0  (clk_i),
      .csb0  (1'b0),       // always selected
      .web0  (!we_i),      // active low
      .wmask0(wmask0),
      .addr0 (word_addr),
      .din0  (din0),
      .dout0 (dout0),
      .clk1  (clk_i),
      .csb1  (1'b1),       // second port unused
      .addr1 (8'b0),
      /* verilator lint_off PINCONNECTEMPTY */
      .dout1 ()
      /* verilator lint_on PINCONNECTEMPTY */
  );

  // Little-endian: byte 0 is the least-significant byte, same as
  // dmem.sv. Raw bits, zero-filled upper bits -- sign-extension is
  // still core.sv's job, not memory's.
  always_comb begin
    case (size_reg)
      2'b00:   rdata_o = {24'b0, dout0[8*byte_sel_reg +: 8]};
      2'b01:   rdata_o = byte_sel_reg[1] ? {16'b0, dout0[31:16]} : {16'b0, dout0[15:0]};
      default: rdata_o = dout0;
    endcase
  end

endmodule
