`timescale 1ns / 1ps

// The pipelined core's ASIC data memory: NBANKS 2KB SRAM macros
// (sram_banks), NBANKS*2KB in all, addressed modulo its size.
//
// The core's side (port A) takes the EX-stage address, store data and
// size at the EX/MEM edge, like dmem.sv. Stores use the macro's byte
// write mask; lane placement is dmem_sram.sv's (within-word misaligned
// halfwords; a halfword or word crossing a word boundary is not
// performed, as in every memory of this core, see CLAUDE.md). The read
// returns the raw word for the core to format (LOAD_FMT_WB):
// sram_banks registers every bank's output at the MEM/WB edge and
// selects the bank after that register, so rdata_wb_o is the *WB-stage*
// raw word -- the register LOAD_FMT_WB had in the core (word_wb) now lives
// here, one per bank.
//
// Loader (ld_en_i, core clock domain): while the core is held in reset,
// the wrapper writes whole words through the same port.
// Port B: the management read-back port (its own clock).
module dmem_banked #(
    parameter int NBANKS    = 32,
    parameter     INIT_FILE = "",
    localparam int AW       = 9 + ((NBANKS > 1) ? $clog2(NBANKS) : 0)
) (
    input  logic          clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0]   addr_i,     // byte address (EX)
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic          re_i,       // a load (EX): power only
    input  logic          we_i,
    input  logic [31:0]   wdata_i,
    input  logic [1:0]    size_i,     // 00 byte, 01 halfword, 10 word
    output logic [31:0]   rdata_wb_o, // raw word, WB stage
    // Loader (core held in reset)
    input  logic          ld_en_i,
    input  logic          ld_we_i,
    input  logic [AW-1:0] ld_addr_i,  // word address
    input  logic [31:0]   ld_data_i,
    // Management read-back
    input  logic          mclk_i,
    input  logic          m_en_i,
    input  logic [AW-1:0] m_addr_i,
    output logic [31:0]   m_rdata_o
);

  logic [1:0] byte_sel;
  assign byte_sel = addr_i[1:0];

  logic [3:0] wmask;
  always_comb begin
    case (size_i)
      2'b00: wmask = 4'b0001 << byte_sel;
      2'b01: begin
        case (byte_sel)
          2'd0:    wmask = 4'b0011;
          2'd1:    wmask = 4'b0110;
          2'd2:    wmask = 4'b1100;
          default: wmask = 4'b0000;          // crosses a word: not performed
        endcase
      end
      2'b10:   wmask = (byte_sel == 2'd0) ? 4'b1111 : 4'b0000;
      default: wmask = 4'b0000;
    endcase
  end

  logic [31:0] din;
  always_comb begin
    case (size_i)
      2'b00:   din = {4{wdata_i[7:0]}};
      2'b01:   din = byte_sel[0] ? {8'b0, wdata_i[15:0], 8'b0} : {wdata_i[15:0], wdata_i[15:0]};
      default: din = wdata_i;
    endcase
  end

  // Port A: the loader takes it while loading (the core is in reset then).
  logic          en_a, we_a;
  logic [3:0]    wmask_a;
  logic [AW-1:0] addr_a;
  logic [31:0]   din_a;
  assign en_a    = ld_en_i ? ld_we_i : (re_i || we_i);
  assign we_a    = ld_en_i ? ld_we_i : we_i;
  assign wmask_a = ld_en_i ? 4'b1111 : wmask;
  assign addr_a  = ld_en_i ? ld_addr_i : addr_i[AW+1:2];
  assign din_a   = ld_en_i ? ld_data_i : din;

  sram_banks #(.NBANKS(NBANKS), .INIT_FILE(INIT_FILE)) u_banks (
      .clk_a    (clk_i),
      .en_a     (en_a),
      .we_a     (we_a),
      .wmask_a  (wmask_a),
      .addr_a   (addr_a),
      .din_a    (din_a),
      .hold_a   (1'b0),
      .rdata_a_o(rdata_wb_o),
      .clk_b    (mclk_i),
      .en_b     (m_en_i),
      .addr_b   (m_addr_i),
      .rdata_b_o(m_rdata_o)
  );

endmodule
