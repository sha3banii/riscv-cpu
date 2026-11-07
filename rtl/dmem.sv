`timescale 1ns / 1ps

// Data memory: byte-addressable, synchronous read AND synchronous write
// — both take effect on the clock edge, matching how real SRAM actually
// behaves (confirmed directly against a real OpenRAM-generated sky130
// macro's behavioral model when building rtl/dmem_sram.sv: its read is
// registered too, `dout0 <= mem[addr0]` on posedge clk0, not
// combinational).
//
// Because the read is registered, a LOAD's result isn't valid until one
// cycle after its address is presented — core.sv has to stall for
// exactly one cycle on every load. See core.sv's load_wait. This
// rewrite (2026-10-18) does not change that latency contract at all —
// still exactly one cycle, same as before — only the internal storage
// layout changed, specifically to let synthesis map it to real Block
// RAM instead of one flip-flop per byte (see docs/design-notes.md's
// 2026-10-18 entry for the full story: Vivado's own synthesis log
// named the old per-byte-array version's problem directly — both the
// read and write processes touched multiple independent byte addresses
// in a single always_ff block, e.g. mem[addr0]/mem[addr1]/mem[addr2]/
// mem[addr3] all written in the same cycle for a word store. A single
// BRAM port only has one address input; "multiple writes via different
// ports in same process" is literally what Vivado's warning said,
// confirmed by reading the log, not guessed).
//
// Storage is now a single word-wide array (logic [31:0] mem[0:WORDS-1])
// with a 4-bit per-byte write-enable, driven from one word-aligned
// address every cycle — this is Xilinx's own documented byte-enable
// BRAM inference template: `if (byte_we[i]) mem[addr][8*i+:8] <= ...`,
// replicated per lane, all against the same address. Sub-word
// extraction on reads happens combinationally, after a single-address
// registered read of the whole word — not via multiple independent
// memory reads.
//
// DELIBERATE SCOPE CUT, decided 2026-10-18: this module does not
// support a byte/halfword/word access whose bytes span two different
// words (e.g. a word store at a non-multiple-of-4 address). RISC-V's
// own unprivileged spec does not require hardware support for
// misaligned accesses at all — it defines Load/Store Address
// Misaligned exceptions specifically so implementations can trap and
// let software/the execution environment handle it instead (this is
// the same choice PicoRV32 and SERV make by default). This core has no
// CSR/trap infrastructure yet (a separate, already-flagged gap), so
// "trap" isn't actually available as an option right now — a
// within-a-word misaligned access (e.g. a halfword store at offset 1)
// is still fully supported, since it fits in one word; a
// boundary-crossing access is simply not performed in the part that
// would land in the next word, and a boundary-crossing load returns 0
// rather than silently-plausible-looking garbage. riscv-arch-test's
// Misalign-* sub-tests that specifically exercise the crossing case
// are expected to fail as a result — tracked explicitly in
// docs/metrics.md rather than silently dropped from the count.
//
// size_i matches funct3[1:0] from decoder.sv directly (00=byte,
// 01=halfword, 10=word) — no translation needed, LB/LH/LW's funct3
// already happens to encode size in exactly this way.
module dmem #(
    parameter int DEPTH_BYTES = 1024, // must be a multiple of 4
    // Optional $readmemh image (one 32-bit word per line), e.g. a
    // program's initialized data for an FPGA build that has no loader.
    parameter     INIT_FILE   = ""
) (
    input  logic        clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0] addr_i,   // byte address; see imem.sv for why
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic        we_i,
    input  logic [31:0] wdata_i,
    input  logic [1:0]  size_i,   // 00=byte, 01=halfword, 10=word
    output logic [31:0] rdata_o,  // raw bits, zero-filled upper bits;
                                   // sign-extension (if needed) is an
                                   // ISA-level decision made in core.sv,
                                   // not something memory should know
    output logic [31:0] rdata_word_o  // the whole addressed word, unformatted
                                       // -- for a core that does its own
                                       // lane selection (core_pipelined.sv,
                                       // via load_fmt.sv)
);

  localparam int DEPTH_WORDS = DEPTH_BYTES / 4;
  localparam int WORD_BITS   = $clog2(DEPTH_WORDS);

  logic [31:0] mem [0:DEPTH_WORDS-1];

  initial begin
    if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
  end

  logic [WORD_BITS-1:0] word_addr;
  logic [1:0]           byte_off;
  assign word_addr = addr_i[WORD_BITS+1:2];
  assign byte_off  = addr_i[1:0];

  // Per-lane write enable + data, computed combinationally. A lane not
  // enabled this cycle simply isn't written -- not touching it is what
  // makes "a byte store must not disturb its neighbors" true.
  //
  // Enables follow the access table below (crossing accesses write
  // nothing). Lane DATA does not need to be zeroed or gated, because a
  // lane without its enable is never written (2026-11-07): each lane
  // just carries whichever store-data byte it would need for any
  // enabled case, which is the minimal mux -- lane 0 is always
  // wdata[7:0]; a byte store replicates wdata[7:0] into every lane; a
  // halfword puts its low byte at lane `off` and its high byte at
  // lane `off+1`. This was a case statement over size x offset x we per
  // lane, on the FPGA's store-data -> BRAM-data-pin critical path.
  logic [3:0] byte_we;
  logic [7:0] wlane0, wlane1, wlane2, wlane3;
  logic       is_byte, is_half;
  assign is_byte = size_i == 2'b00;
  assign is_half = size_i == 2'b01;
  always_comb begin
    byte_we = 4'b0000;
    if (we_i) begin
      case (size_i)
        2'b00: byte_we = 4'b0001 << byte_off;                 // byte: never crosses
        2'b01: case (byte_off)                                // halfword: crosses only at offset 3
                 2'd0: byte_we = 4'b0011;
                 2'd1: byte_we = 4'b0110;
                 2'd2: byte_we = 4'b1100;
                 2'd3: byte_we = 4'b0000;                     // crosses -- not supported, see header
               endcase
        2'b10: byte_we = (byte_off == 2'd0) ? 4'b1111 : 4'b0000;  // word: only offset 0
        default: ;                                            // invalid size; no write
      endcase
    end
  end
  assign wlane0 = wdata_i[7:0];
  assign wlane1 = (is_byte || (is_half && byte_off == 2'd1)) ? wdata_i[7:0] : wdata_i[15:8];
  assign wlane2 = (is_byte || (is_half && byte_off == 2'd2)) ? wdata_i[7:0] :
                  (is_half && byte_off == 2'd1)               ? wdata_i[15:8] : wdata_i[23:16];
  assign wlane3 = is_byte                                     ? wdata_i[7:0] :
                  (is_half && byte_off == 2'd2)               ? wdata_i[15:8] : wdata_i[31:24];

  always_ff @(posedge clk_i) begin
    if (byte_we[0]) mem[word_addr][7:0]   <= wlane0;
    if (byte_we[1]) mem[word_addr][15:8]  <= wlane1;
    if (byte_we[2]) mem[word_addr][23:16] <= wlane2;
    if (byte_we[3]) mem[word_addr][31:24] <= wlane3;
  end

  // Single-address registered read -- the whole word, every cycle,
  // regardless of size_i. Sub-word extraction happens combinationally
  // below, one cycle later, against the registered address/size that
  // produced this word (byte_off_q/size_q), not against size_i/byte_off
  // directly -- those have already moved on to whatever the next cycle
  // is presenting.
  logic [31:0] rdata_word_q;
  logic [1:0]  byte_off_q, size_q;
  always_ff @(posedge clk_i) begin
    rdata_word_q <= mem[word_addr];
    byte_off_q   <= byte_off;
    size_q       <= size_i;
  end
  assign rdata_word_o = rdata_word_q;

  always_comb begin
    case (size_q)
      2'b00: begin
        case (byte_off_q)
          2'd0: rdata_o = {24'b0, rdata_word_q[7:0]};
          2'd1: rdata_o = {24'b0, rdata_word_q[15:8]};
          2'd2: rdata_o = {24'b0, rdata_word_q[23:16]};
          2'd3: rdata_o = {24'b0, rdata_word_q[31:24]};
        endcase
      end
      2'b01: begin
        case (byte_off_q)
          2'd0: rdata_o = {16'b0, rdata_word_q[15:0]};
          2'd1: rdata_o = {16'b0, rdata_word_q[23:8]};
          2'd2: rdata_o = {16'b0, rdata_word_q[31:16]};
          2'd3: rdata_o = 32'b0;  // crosses a word boundary -- not supported
        endcase
      end
      2'b10: rdata_o = (byte_off_q == 2'd0) ? rdata_word_q : 32'b0;  // offset!=0 crosses -- not supported
      default: rdata_o = 32'b0;
    endcase
  end

endmodule
