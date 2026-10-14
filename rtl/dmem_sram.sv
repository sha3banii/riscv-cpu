`timescale 1ns / 1ps

// Data memory backed by a real OpenRAM-generated sky130 SRAM macro
// (sky130_sram_1kbyte_1rw1r_8x1024_8: 8-bit wide, 1024-deep — confirmed
// against its actual behavioral model at
// asic/dmem_sram/macro/sky130_sram_1kbyte_1rw1r_8x1024_8.v, not assumed).
// Four parallel instances, one per byte lane of a 32-bit word, give
// 4 x 1024 = 4096 bytes total — more than dmem.sv's 1024-byte
// simulation/FPGA version "for free," since paying for 4 lanes' width
// to support halfword/word access already buys the full depth of each
// lane. The big win this solves: a single 1024-deep byte array with a
// combinational select mux (dmem.sv's original ASIC attempt) needed a
// ~1024-to-1 mux and badly violated timing; here, each lane's address
// decode happens INSIDE the already-characterized macro, and the only
// logic we actually synthesize is a 4-way lane-select mux.
//
// Same external interface as dmem.sv, but two real differences:
//   1. Halfword/word accesses must be naturally aligned (addr_i[0]=0
//      for halfword, addr_i[1:0]=00 for word) — a multi-byte access
//      can't cross a word boundary, since all 4 lanes share one word
//      address. dmem.sv (the flip-flop array) has no such restriction.
//      This is standard for real memory subsystems — plenty of real
//      embedded cores don't support misaligned access at all — and
//      nothing in decoder.sv/core.sv currently generates one anyway.
//   2. One extra cycle of latency versus dmem.sv on top of the macro's
//      own (byte_sel/size are latched here so the read-assembly mux
//      uses the same cycle's dout0 values they correspond to) — see
//      the testbench for the exact timing this produces.
module dmem_sram (
    input  logic        clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0] addr_i,   // byte address; only bits [11:0] used
                                   // (4096-byte range) — see imem.sv for
                                   // why the full width is kept anyway
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic        we_i,
    input  logic [31:0] wdata_i,
    input  logic [1:0]  size_i,   // 00=byte, 01=halfword, 10=word
    output logic [31:0] rdata_o
);

  logic [9:0] word_addr;
  logic [1:0] byte_sel;
  assign word_addr = addr_i[11:2];
  assign byte_sel   = addr_i[1:0];

  // Which lane(s) this access touches — used both to gate each lane's
  // web0 on a write, and (latched below) to pick which lane(s)' dout0
  // the read-assembly mux selects.
  logic [3:0] lane_sel;
  always_comb begin
    case (size_i)
      2'b00:   lane_sel = 4'b0001 << byte_sel;             // byte: one lane
      2'b01:   lane_sel = 4'b0011 << {byte_sel[1], 1'b0};  // halfword: a pair
      default: lane_sel = 4'b1111;                         // word: all four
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

  logic [7:0] dout0 [3:0];  // each lane's registered read data
  logic [7:0] lane_din [3:0];

  // Byte/halfword store data always sits in wdata_i's LOW bits (same
  // contract as dmem.sv: mem[addr]<=wdata_i[7:0] for a byte, regardless
  // of target address) — NOT a fixed per-lane slice of wdata_i, which
  // would only be right for a word store where every lane is active.
  // For a halfword, which half of wdata_i a given lane gets depends on
  // whether it's the even or odd lane of its pair, not on byte_sel
  // directly (byte_sel picks WHICH pair).
  always_comb begin
    case (size_i)
      2'b00: begin
        lane_din[0] = wdata_i[7:0];
        lane_din[1] = wdata_i[7:0];
        lane_din[2] = wdata_i[7:0];
        lane_din[3] = wdata_i[7:0];
      end
      2'b01: begin
        lane_din[0] = wdata_i[7:0];
        lane_din[1] = wdata_i[15:8];
        lane_din[2] = wdata_i[7:0];
        lane_din[3] = wdata_i[15:8];
      end
      default: begin
        lane_din[0] = wdata_i[7:0];
        lane_din[1] = wdata_i[15:8];
        lane_din[2] = wdata_i[23:16];
        lane_din[3] = wdata_i[31:24];
      end
    endcase
  end

  // Four explicit instances, not a generate-for loop: a generate block's
  // instance name (gen_lane[i].u_lane) becomes a Verilog *escaped
  // identifier* in the synthesized netlist, and OpenLane's macro
  // placement/PDN-hook config matches instance names by regex against
  // that escaped form — a real, confirmed source of "no match found"
  // errors running the actual ASIC flow (see docs/design-notes.md).
  // Plain names (u_lane0..u_lane3) sidestep that entirely.
  sky130_sram_1kbyte_1rw1r_8x1024_8 u_lane0 (
      .clk0   (clk_i),
      .csb0   (1'b0),
      .web0   (!(we_i && lane_sel[0])),
      .wmask0 (1'b1),  // gates writes; see the macro's model — web0
                       // alone isn't enough, wmask0 must also be 1
      .addr0  (word_addr),
      .din0   (lane_din[0]),
      .dout0  (dout0[0]),
      .clk1   (clk_i),
      .csb1   (1'b1),  // second port unused
      .addr1  (10'b0),
      /* verilator lint_off PINCONNECTEMPTY */
      .dout1  ()
      /* verilator lint_on PINCONNECTEMPTY */
  );

  sky130_sram_1kbyte_1rw1r_8x1024_8 u_lane1 (
      .clk0   (clk_i),
      .csb0   (1'b0),
      .web0   (!(we_i && lane_sel[1])),
      .wmask0 (1'b1),
      .addr0  (word_addr),
      .din0   (lane_din[1]),
      .dout0  (dout0[1]),
      .clk1   (clk_i),
      .csb1   (1'b1),
      .addr1  (10'b0),
      /* verilator lint_off PINCONNECTEMPTY */
      .dout1  ()
      /* verilator lint_on PINCONNECTEMPTY */
  );

  sky130_sram_1kbyte_1rw1r_8x1024_8 u_lane2 (
      .clk0   (clk_i),
      .csb0   (1'b0),
      .web0   (!(we_i && lane_sel[2])),
      .wmask0 (1'b1),
      .addr0  (word_addr),
      .din0   (lane_din[2]),
      .dout0  (dout0[2]),
      .clk1   (clk_i),
      .csb1   (1'b1),
      .addr1  (10'b0),
      /* verilator lint_off PINCONNECTEMPTY */
      .dout1  ()
      /* verilator lint_on PINCONNECTEMPTY */
  );

  sky130_sram_1kbyte_1rw1r_8x1024_8 u_lane3 (
      .clk0   (clk_i),
      .csb0   (1'b0),
      .web0   (!(we_i && lane_sel[3])),
      .wmask0 (1'b1),
      .addr0  (word_addr),
      .din0   (lane_din[3]),
      .dout0  (dout0[3]),
      .clk1   (clk_i),
      .csb1   (1'b1),
      .addr1  (10'b0),
      /* verilator lint_off PINCONNECTEMPTY */
      .dout1  ()
      /* verilator lint_on PINCONNECTEMPTY */
  );

  // Little-endian: lane 0 is the least-significant byte, same as
  // dmem.sv. Raw bits, zero-filled upper bits — sign-extension is still
  // core.sv's job, not memory's, same contract as dmem.sv.
  always_comb begin
    case (size_reg)
      2'b00: rdata_o = {24'b0, dout0[byte_sel_reg]};
      2'b01: begin
        if (byte_sel_reg[1]) rdata_o = {16'b0, dout0[3], dout0[2]};
        else                 rdata_o = {16'b0, dout0[1], dout0[0]};
      end
      default: rdata_o = {dout0[3], dout0[2], dout0[1], dout0[0]};
    endcase
  end

endmodule
