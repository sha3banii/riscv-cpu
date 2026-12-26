`timescale 1ns / 1ps

// Register file for core_pipelined.sv: regfile.sv's storage, write port
// and write-to-read bypass, plus an FPGA distributed-RAM mode. regfile.sv
// itself is unchanged (core.sv and its testbenches use it); the storage
// hierarchy here is identical (gen_regs[i].reg_inst), so testbenches that
// peek at registers work against either.
//
// The bypass returns wdata_i when a read hits the register being written
// this cycle: the core writes from the MEM/WB register (wdata_wb), so
// this is regfile.sv's safe "latched writeback" case.
module regfile_pipelined #(
    parameter bit BYPASS_EN = 1'b1,
    // LUTRAM=1 (FPGA, stage 3u): storage is an inferred distributed RAM
    // (Xilinx RAM32M), read asynchronously by address; see below.
    parameter bit LUTRAM    = 1'b0
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        we_i,
    input  logic [4:0]  waddr_i,
    input  logic [31:0] wdata_i,
    input  logic [4:0]  raddr1_i,
    input  logic [4:0]  raddr2_i,
    output logic [31:0] rdata1_o,
    output logic [31:0] rdata2_o
);

  /* verilator lint_off UNUSEDSIGNAL */   // unread in LUTRAM mode
  logic [31:0] reg_out [31:0];
  /* verilator lint_on UNUSEDSIGNAL */

  // Flip-flop storage. x0 is never written (and is reset), so reads 0.
`ifdef NN_CLKGATE   // one clock gate per register (nn_accel.sv)
  logic [31:0] wd;
  assign wd = rst_ni ? wdata_i : 32'b0;
  assign reg_out[0] = 32'b0;
  for (genvar i = 1; i < 32; i++) begin : gen_regs
    nn_reg #(.W(32)) reg_inst (
        .clk_i(clk_i),
        .en_i (!rst_ni || (we_i && waddr_i == 5'(i))),
        .d_i  (wd),
        .q_o  (reg_out[i])
    );
  end
`else
  for (genvar i = 0; i < 32; i++) begin : gen_regs
    d_ff #(.WIDTH(32)) reg_inst (
        .clk_i (clk_i),
        .rst_ni(rst_ni),
        .we_i  ((i != 0) && we_i && (waddr_i == 5'(i))),
        .d_i   (wdata_i),
        .q_o   (reg_out[i])
    );
  end
`endif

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
  // The flop array above is then unread and removed by synthesis; it
  // stays in simulation so register-peeking testbenches work in either
  // mode.
  logic [31:0] rd1, rd2;
  if (LUTRAM) begin : g_lutram
    logic [31:0] rf_mem [32];
    initial for (int i = 0; i < 32; i++) rf_mem[i] = 32'b0;
    always_ff @(posedge clk_i) begin
      if (we_i && waddr_i != 5'd0) rf_mem[waddr_i] <= wdata_i;
    end
    assign rd1 = rf_mem[raddr1_i];
    assign rd2 = rf_mem[raddr2_i];
  end else begin : g_ff_read
    assign rd1 = reg_out[raddr1_i];
    assign rd2 = reg_out[raddr2_i];
  end

  assign rdata1_o = (BYPASS_EN && raddr1_i == waddr_i && we_i && waddr_i != 0) ? wdata_i : rd1;
  assign rdata2_o = (BYPASS_EN && raddr2_i == waddr_i && we_i && waddr_i != 0) ? wdata_i : rd2;

endmodule
