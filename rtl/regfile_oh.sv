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
module regfile_oh #(
    parameter bit BYPASS_EN = 1'b1,
    parameter bit ONEHOT    = 1'b1
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        we_i,
    input  logic [4:0]  waddr_i,
    input  logic [31:0] wdata_i,
    /* verilator lint_off UNUSEDSIGNAL */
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

  for (genvar i = 0; i < 32; i++) begin : gen_regs
    assign wsel[i] = (i != 0) && we_i && (waddr_i == 5'(i));
    d_ff #(.WIDTH(32)) reg_inst (
        .clk_i (clk_i),
        .rst_ni(rst_ni),
        .we_i  (wsel[i]),
        .d_i   (wdata_i),
        .q_o   (reg_out[i])
    );
  end

  if (ONEHOT) begin : g_onehot
    logic [31:0] bypass_mask;
    assign bypass_mask = BYPASS_EN ? wsel : 32'b0;

    always_comb begin
      rdata1_o = ({32{BYPASS_EN && |(raddr1_oh_i & wsel)}} & wdata_i);
      rdata2_o = ({32{BYPASS_EN && |(raddr2_oh_i & wsel)}} & wdata_i);
      for (int i = 0; i < 32; i++) begin
        rdata1_o |= {32{raddr1_oh_i[i] & ~bypass_mask[i]}} & reg_out[i];
        rdata2_o |= {32{raddr2_oh_i[i] & ~bypass_mask[i]}} & reg_out[i];
      end
    end
  end else begin : g_binary
    assign rdata1_o = (BYPASS_EN && raddr1_i == waddr_i && we_i && waddr_i != 0) ? wdata_i : reg_out[raddr1_i];
    assign rdata2_o = (BYPASS_EN && raddr2_i == waddr_i && we_i && waddr_i != 0) ? wdata_i : reg_out[raddr2_i];
  end

endmodule
