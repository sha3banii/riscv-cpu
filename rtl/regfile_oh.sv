`timescale 1ns / 1ps

// Register file for core_pipelined.sv: regfile.sv's storage, write port
// and write-to-read bypass, with an optional pre-decoded (one-hot) read
// port for the ASIC build. regfile.sv itself is unchanged (core.sv and
// its testbenches use it); the storage hierarchy here is identical
// (gen_regs[i].reg_inst), so testbenches that peek at registers work
// against either.
//
// Why one-hot (ONEHOT=1, stage 3q): a binary 32:1 read mux puts each
// address bit on hundreds of mux selects, so the read starts behind a
// multi-level buffer tree hanging off the instruction register -- on
// sky130 the regfile read was an ID-stage critical path (2026-10-28).
// With the address already decoded into flops (imem_pipelined.sv,
// DUP_RS), each select line drives only its own register's 32 AND
// gates, and the read is a flat 32-way AND-OR.
//
// The bypass folds into that same AND-OR: wsel[i] (this cycle's write
// enable for register i, from WB-stage flops) suppresses the stored
// term of the register being written and substitutes wdata, which is
// exactly regfile.sv's `raddr == waddr && we && waddr != 0 ? wdata :
// reg[raddr]`.
//
// ONEHOT=0 is regfile.sv's binary read, bit for bit; raddr*_oh_i is
// then unused.
//
// LATCH=1 (stage 3r, ASIC): storage is one latch per bit instead of an
// enabled flip-flop, with one clock gate per register. On sky130 an
// enabled flop costs a dfxtp plus a mux2 per bit; a latch is a single
// dlxtp, so the 992-bit array shrinks by more than half and loses its
// per-bit feedback wiring -- the regfile was the core's biggest area
// and routing-congestion contributor (2026-10-28). Function is exactly
// the flop version's:
//   - register i's clock gate captures its enable (we_next_i &&
//     waddr_next_i == i, i.e. the write about to enter WB) at the edge
//     that starts the WB cycle, so the latch is transparent during that
//     cycle's high phase with D = wdata_i (wdata_wb, a flop output) and
//     closes on the falling edge holding it;
//   - a read during the WB cycle therefore sees the new value through
//     the open latch -- what the flop version's bypass returned -- and
//     from the next cycle on, the stored value; so no separate bypass;
//   - reset: while rst_ni is low every gate is enabled and D is forced
//     to 0 (rst_q is reset registered, aligned with the gates' captured
//     enable), so registers leave reset zeroed like the reset flops.
//     Precondition: no write (we_i) in the first cycle after rst_ni
//     rises -- that cycle still zeroes every register. The core meets
//     it by construction: reg_we_wb is itself reset, so the pipeline
//     cannot write back before its second cycle out of reset.
// LATCH=0 (FPGA, where latches map poorly) keeps the flip-flops.
module regfile_oh #(
    parameter bit BYPASS_EN = 1'b1,
    parameter bit ONEHOT    = 1'b1,
    parameter bit LATCH     = 1'b0,
    // LUTRAM=1 (FPGA, stage 3u): storage is an inferred distributed RAM
    // (Xilinx RAM32M), read asynchronously by address; see below.
    parameter bit LUTRAM    = 1'b0
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        we_i,
    input  logic [4:0]  waddr_i,
    input  logic [31:0] wdata_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic        we_next_i,     // the write one cycle ahead (LATCH only)
    input  logic [4:0]  waddr_next_i,
    input  logic [4:0]  raddr1_i,
    input  logic [31:0] raddr1_oh_i,   // one-hot of raddr1_i
    input  logic [4:0]  raddr2_i,
    input  logic [31:0] raddr2_oh_i,   // one-hot of raddr2_i
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0] rdata1_o,
    output logic [31:0] rdata2_o
);

  logic [31:0] reg_out [31:0];
  logic [31:0] wsel;   // wsel[i]: register i is being written this cycle

  // LATCH-mode write side (unused, and removed by synthesis, otherwise).
  logic        rst_q;
  logic [31:0] d_lat;
  always_ff @(posedge clk_i) rst_q <= !rst_ni;
  assign d_lat = rst_q ? 32'b0 : wdata_i;

  for (genvar i = 0; i < 32; i++) begin : gen_regs
    logic gclk;
    assign wsel[i] = (i != 0) && we_i && (waddr_i == 5'(i));
    if (LATCH && i != 0) begin : g_cg
      clk_gate u_cg (
          .clk_i (clk_i),
          .en_i  ((we_next_i && waddr_next_i == 5'(i)) || !rst_ni),
          .gclk_o(gclk)
      );
    end else begin : g_nocg
      assign gclk = 1'b0;
    end
    rf_word #(.LATCH(LATCH), .ZERO(i == 0 || LUTRAM)) reg_inst (
        .clk_i (clk_i),
        .rst_ni(rst_ni),
        .we_i  (wsel[i]),
        .gclk_i(gclk),
        .d_i   (LATCH ? d_lat : wdata_i),
        .q_o   (reg_out[i])
    );
  end

  // LUTRAM mode (FPGA, stage 3u). The flop array's read is a 32:1 LUT
  // mux tree in which every address bit drives ~264 LUTs; on the Arty
  // A7 that one net was 4.5ns of an 8.7ns critical path (instruction
  // BRAM -> register read, 2026-10-30). A distributed RAM has the read
  // decoder built in, so each address bit drives only the RAM32M
  // primitives' address pins. Same function: x0 is never written and
  // reads 0, and the write-through bypass is kept below. One
  // difference, allowed by the ISA: the array powers up zeroed (FPGA
  // configuration initializes it) but is not cleared again by a later
  // rst_ni, which nothing depends on -- only x0 has a defined value.
  // gen_regs above is then a set of empty words, kept so the hierarchy
  // testbenches peek at exists in every mode (they run the flop mode).
  /* verilator lint_off UNUSEDSIGNAL */  // unused by the one-hot read
  logic [31:0] lut_rd1, lut_rd2;
  /* verilator lint_on UNUSEDSIGNAL */
  if (LUTRAM) begin : g_lutram
    logic [31:0] rf_mem [32];
    initial for (int i = 0; i < 32; i++) rf_mem[i] = 32'b0;
    always_ff @(posedge clk_i) begin
      if (we_i && waddr_i != 5'd0) rf_mem[waddr_i] <= wdata_i;
    end
    assign lut_rd1 = rf_mem[raddr1_i];
    assign lut_rd2 = rf_mem[raddr2_i];
  end else begin : g_no_lutram
    assign lut_rd1 = 32'b0;
    assign lut_rd2 = 32'b0;
  end

  // The latch array needs no bypass (see header).
  localparam bit BYP = BYPASS_EN && !LATCH;

  if (ONEHOT) begin : g_onehot
    logic [31:0] bypass_mask;
    assign bypass_mask = BYP ? wsel : 32'b0;

    always_comb begin
      rdata1_o = ({32{BYP && |(raddr1_oh_i & wsel)}} & wdata_i);
      rdata2_o = ({32{BYP && |(raddr2_oh_i & wsel)}} & wdata_i);
      for (int i = 0; i < 32; i++) begin
        rdata1_o |= {32{raddr1_oh_i[i] & ~bypass_mask[i]}} & reg_out[i];
        rdata2_o |= {32{raddr2_oh_i[i] & ~bypass_mask[i]}} & reg_out[i];
      end
    end
  end else begin : g_binary
    logic [31:0] rd1, rd2;
    assign rd1 = LUTRAM ? lut_rd1 : reg_out[raddr1_i];
    assign rd2 = LUTRAM ? lut_rd2 : reg_out[raddr2_i];
    assign rdata1_o = (BYP && raddr1_i == waddr_i && we_i && waddr_i != 0) ? wdata_i : rd1;
    assign rdata2_o = (BYP && raddr2_i == waddr_i && we_i && waddr_i != 0) ? wdata_i : rd2;
  end

endmodule

// One 32-bit register-file word: regfile.sv's enabled, synchronously
// reset flip-flop (LATCH=0), a level-sensitive latch clocked by its own
// gated clock (LATCH=1), or constant zero for x0 in latch mode. One
// module, so the hierarchy (gen_regs[i].reg_inst.q_o) is the same in
// every mode for testbenches that peek at registers.
module rf_word #(
    parameter bit LATCH = 1'b0,
    parameter bit ZERO  = 1'b0
) (
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        we_i,
    input  logic        gclk_i,
    input  logic [31:0] d_i,         // unused for the x0 word
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0] q_o
);
  if (!LATCH) begin : g_ff
    d_ff #(.WIDTH(32)) u_ff (
        .clk_i (clk_i),
        .rst_ni(rst_ni),
        .we_i  (we_i),
        .d_i   (d_i),
        .q_o   (q_o)
    );
  end else if (ZERO) begin : g_zero
    assign q_o = 32'b0;
  end else begin : g_latch
    // The NOLATCH lint check misses this vector latch (it is one:
    // q_o holds whenever gclk_i is low); tb_regfile_oh.sv checks the
    // behaviour cycle by cycle against regfile.sv.
    /* verilator lint_off NOLATCH */
    always_latch begin
      if (gclk_i) q_o = d_i;
    end
    /* verilator lint_on NOLATCH */
  end
endmodule
