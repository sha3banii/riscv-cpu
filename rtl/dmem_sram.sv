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
// Same external interface AND the same access semantics as dmem.sv
// (2026-10-25 fix): within-a-word misaligned accesses are fully
// supported (e.g. a halfword at byte offset 1 touches bytes 1-2), and
// an access that would cross a word boundary is not performed -- no
// bytes are written, and a load returns 0 -- exactly dmem.sv's
// documented rule. An earlier version assumed "nothing generates a
// misaligned access", which is false (any load/store with a computed
// address can, and riscv-arch-test's Misalign suite does): it steered
// a halfword by byte_sel[1] alone and wrote a full word regardless of
// offset, so an offset-1 halfword store clobbered byte 0, and a
// crossing word store overwrote the whole aligned word. arch-test
// never ran against this module (its memory layout needs far more than
// the macro's 1KB), so tb_core_pipelined_misalign.sv now runs the same
// directed program against both memories. Read latency is identical
// to dmem.sv's (one registered read, byte_sel/size latched alongside).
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
    output logic [31:0] rdata_o,
    output logic [31:0] rdata_word_o  // dout0 itself -- see dmem.sv
);

  logic [7:0] word_addr;  // 256 words, 8 bits -- matches ADDR_WIDTH
                          // exactly, no restriction needed this time
  logic [1:0] byte_sel;
  assign word_addr = addr_i[9:2];
  assign byte_sel   = addr_i[1:0];

  // Which byte(s) this access touches -- feeds the macro's own wmask0
  // directly. Same table as dmem.sv's byte_we: an all-zero mask is how
  // a word-crossing store is "not performed" (the macro writes only
  // masked bytes, so a zero mask writes nothing).
  logic [3:0] wmask0;
  always_comb begin
    case (size_i)
      2'b00: wmask0 = 4'b0001 << byte_sel;               // byte: never crosses
      2'b01: begin                                       // halfword
        case (byte_sel)
          2'd0: wmask0 = 4'b0011;
          2'd1: wmask0 = 4'b0110;
          2'd2: wmask0 = 4'b1100;
          2'd3: wmask0 = 4'b0000;                        // crosses -- not performed
        endcase
      end
      2'b10:   wmask0 = (byte_sel == 2'd0) ? 4'b1111 : 4'b0000;  // word: only offset 0
      default: wmask0 = 4'b0000;                         // invalid size: no write
    endcase
  end

  // Byte/halfword store data always sits in wdata_i's LOW bits (same
  // contract as dmem.sv). It's placed so its first byte lands on lane
  // byte_sel; lanes wmask0 doesn't select are ignored by the macro. A
  // halfword at an odd offset (only offset 1 can be valid) needs its
  // low byte in lane 1 and high byte in lane 2 -- hence the shifted
  // copy -- while offsets 0 and 2 both work from {hw, hw}.
  logic [31:0] din0;
  always_comb begin
    case (size_i)
      2'b00:   din0 = {4{wdata_i[7:0]}};
      2'b01:   din0 = byte_sel[0] ? {8'b0, wdata_i[15:0], 8'b0}
                                  : {wdata_i[15:0], wdata_i[15:0]};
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

  assign rdata_word_o = dout0;

  // Little-endian: byte 0 is the least-significant byte, same as
  // dmem.sv. Raw bits, zero-filled upper bits -- sign-extension is
  // still the core's job, not memory's. Same table as dmem.sv's read
  // mux, including 0 for a word-crossing halfword/word.
  always_comb begin
    case (size_reg)
      2'b00: rdata_o = {24'b0, dout0[8*byte_sel_reg +: 8]};
      2'b01: begin
        case (byte_sel_reg)
          2'd0: rdata_o = {16'b0, dout0[15:0]};
          2'd1: rdata_o = {16'b0, dout0[23:8]};
          2'd2: rdata_o = {16'b0, dout0[31:16]};
          2'd3: rdata_o = 32'b0;                         // crosses -- not supported
        endcase
      end
      2'b10:   rdata_o = (byte_sel_reg == 2'd0) ? dout0 : 32'b0;
      default: rdata_o = 32'b0;
    endcase
  end

endmodule
