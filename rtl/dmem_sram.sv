`timescale 1ns / 1ps

// Data memory backed by a real OpenRAM-generated sky130 SRAM macro --
// sky130_sram_1kbyte_1rw_32x256_8: natively 32 bits wide, single-ported
// (no second read port to tie off), with a 4-bit write mask (one bit
// per byte) built into the macro itself. Replaces an earlier version
// that used 4 instances of an 8-bit-wide macro to fake word width; one
// instance of a word-wide macro does the same job with no lane-select/
// per-lane din routing at all, and measures smaller (one ~0.107mm^2
// macro vs four ~0.203mm^2 ones) -- see docs/design-notes.md's
// 2026-10-17 entries for the real area/power numbers and the macro
// survey behind this choice.
//
// Real wrinkle found in this specific macro's own files, not assumed
// correct from its name: its behavioral model declares ADDR_WIDTH=9
// (512-word depth), but its header comment says "Words: 256" and its
// LEF is physically sized to match a 256-word (1KB), not 512-word
// (2KB), macro -- a real inconsistency in the vendor files. Treated as
// 256 words (matching the name and the physical LEF size, which is the
// actual silicon), not 512 (which the permissive simulation model
// would allow but real silicon likely doesn't support): addr0's top
// bit is always tied to 0, real addressing only ever uses addr0[7:0].
// Same 1024-byte total capacity as dmem.sv and the original dmem_sram
// (the previous version's 4096 bytes was a side effect of needing 4
// lanes for width, not a deliberate capacity target -- actual usage
// today is nowhere near either number).
//
// Also has a "spare" 33rd data bit (din0[32]/dout0[32], gated by its
// own spare_wen0 pin) for post-fab column redundancy/repair -- tied
// off (spare_wen0=0, din0[32]=0), dout0[32] ignored. Not used by us.
//
// Same external interface as dmem.sv, and the same two real
// differences from it as the previous dmem_sram.sv had:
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

  logic [7:0] word_addr;  // 256 words -- see the header comment on why
                          // this is 8 bits, not the macro's permissive 9
  logic [1:0] byte_sel;
  assign word_addr = addr_i[9:2];
  assign byte_sel   = addr_i[1:0];

  // Which byte(s) this access touches -- feeds the macro's own wmask0
  // directly (no per-lane instance selection needed, unlike the
  // previous 4-macro version).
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

  logic [32:0] dout0;  // bit 32 is the macro's spare bit; ignored below

  sky130_sram_1kbyte_1rw_32x256_8 u_dmem_macro (
      .clk0       (clk_i),
      .csb0       (1'b0),               // always selected
      .web0       (!we_i),              // active low
      .wmask0     (wmask0),
      .spare_wen0 (1'b0),                // never write the spare bit
      .addr0      ({1'b0, word_addr}),  // top bit tied low -- see header
      .din0       ({1'b0, din0}),
      .dout0      (dout0)
  );

  // Little-endian: byte 0 is the least-significant byte, same as
  // dmem.sv. Raw bits, zero-filled upper bits -- sign-extension is
  // still core.sv's job, not memory's.
  always_comb begin
    case (size_reg)
      2'b00:   rdata_o = {24'b0, dout0[8*byte_sel_reg +: 8]};
      2'b01:   rdata_o = byte_sel_reg[1] ? {16'b0, dout0[31:16]} : {16'b0, dout0[15:0]};
      default: rdata_o = dout0[31:0];
    endcase
  end

endmodule
