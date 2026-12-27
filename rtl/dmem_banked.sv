`timescale 1ns / 1ps

// The pipelined core's ASIC data memory: NBANKS 4KB SRAM macros
// (sram_banks), NBANKS*4KB in all, addressed modulo its size (12 banks: see there).
//
// The core's side takes the EX-stage address, store data and
// size at the EX/MEM edge, like dmem.sv. Stores use the macro's byte
// write mask; lane placement is dmem_sram.sv's (within-word misaligned
// halfwords; a halfword or word crossing a word boundary is not
// performed, as in every memory of this core, see CLAUDE.md). The read
// returns the raw word for the core to format (LOAD_FMT_WB):
// sram_banks selects the bank and registers the word at the MEM/WB edge,
// so rdata_wb_o is the *WB-stage* raw word: the register LOAD_FMT_WB has
// in the core (word_wb) lives here.
//
// Loader (ld_en_i, core clock domain): while the core is held in reset,
// the wrapper writes whole words through the same port, and reads them
// back (ld_re_i: the word appears on ld_rdata_o two edges later).
//
// WIDE (the accelerator): that port is 8 bytes wide. ld_half_i selects the even
// word, the odd one or both, and ld_addr_i's bit 0 is not used; words alternate
// between two banks (sram_banks). The core's side is the same, one word.
module dmem_banked #(
    parameter int NBANKS    = 16,
    parameter     INIT_FILE = "",
    parameter bit WIDE      = 1'b0,
    localparam int AW       = 10 + ((NBANKS > 1) ? $clog2(NBANKS) : 0)
) (
    input  logic          clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0]   addr_i,     // byte address (EX)
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic          re_i,       // a load (EX): power only
    input  logic          we_i,
    input  logic [31:0]   wdata_i,
    input  logic [1:0]    size_i,     // 00 byte, 01 halfword, 10 word
    output logic [31:0]   rdata_wb_o, // raw word, WB stage (after a core load only)
    // Loader (core held in reset)
    input  logic          ld_en_i,
    input  logic          ld_we_i,
    input  logic          ld_re_i,
    input  logic [AW-1:0] ld_addr_i,  // word address
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [1:0]    ld_half_i,  // WIDE only
    input  logic [63:0]   ld_data_i,  // [31:0] only, if not WIDE
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [63:0]   ld_rdata_o  // the word this port read last, two edges later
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

  // The loader takes the port while loading (the core is in reset then).
  logic          en_m, we_m;
  logic [3:0]    wmask_m;
  logic [AW-1:0] addr_m;
  logic [31:0]   din_m;
  logic [1:0]    half_m;
  assign en_m    = ld_en_i ? (ld_we_i || ld_re_i) : (re_i || we_i);
  assign we_m    = ld_en_i ? ld_we_i : we_i;
  assign wmask_m = ld_en_i ? 4'b1111 : wmask;
  assign addr_m  = ld_en_i ? ld_addr_i : addr_i[AW+1:2];
  assign din_m   = ld_en_i ? ld_data_i[31:0] : din;
  assign half_m  = ld_en_i ? ld_half_i : {addr_i[2], !addr_i[2]};

  // The core and the loader port (the accelerator too) each have an output
  // register. As one, the accelerator's 60 buffer flops per bit sat on the
  // core's load bypass: their hold fix delayed it by over 1ns.
  logic core_rd_q, port_rd_q;
  always_ff @(posedge clk_i) begin
    core_rd_q <= !ld_en_i && re_i;
    port_rd_q <= ld_en_i && ld_re_i;
  end

  sram_banks #(.NBANKS(NBANKS), .INIT_FILE(INIT_FILE), .COPY(24), .MASK_TREE(1'b1), .RD2(1'b1), .WIDE(WIDE)) u_banks (
      .clk_i    (clk_i),
      .en_i     (en_m),
      .we_i     (we_m),
      .wmask_i  (wmask_m),
      .addr_i   (addr_m),
      .din_i    (din_m),
      .half_i   (half_m),
      .din_hi_i (ld_en_i ? ld_data_i[63:32] : din),
      .cs_i     ('0),
      .hold_i   (!core_rd_q),
      .en2_i    (port_rd_q),
      .rdata2_o (ld_rdata_o),
      /* verilator lint_off PINCONNECTEMPTY */
      .rdata_d_o(),
      /* verilator lint_on PINCONNECTEMPTY */
      .rdata_o  (rdata_wb_o)
  );

endmodule
