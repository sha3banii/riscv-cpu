`timescale 1ns / 1ps

module regfile #(
    // Write-first bypass is only safe when wdata_i is a stable, already-
    // registered value from an EARLIER instruction (a pipeline writeback
    // register) — not a live combinational signal still being computed by
    // the SAME instruction doing the read. A single-cycle core has no
    // pipeline overlap, so wdata_i there depends combinationally on this
    // module's own rdata outputs whenever rd==rs1/rs2, which is a real
    // combinational loop if BYPASS_EN is left on. Disable it for a
    // single-cycle core; enable it once writeback is a latched pipeline
    // register.
    parameter bit BYPASS_EN = 1'b1
) (
    input logic         clk_i,     // System clock
    input logic         rst_ni,    // Active-low synchronous reset
    input logic         we_i,      // write-en
    input logic  [4:0]  waddr_i,   // which register to write
    input logic  [31:0] wdata_i,   // value to write
    input logic  [4:0]  raddr1_i,  // source register 1 address
    output logic [31:0] rdata1_o,  // source register 1 value
    input logic  [4:0]  raddr2_i,  // source register 2 address
    output logic [31:0] rdata2_o   // source register 2 value
);

logic [31:0] reg_out [31:0];

// Instantiate 32 instances of 32-bit d_ff
genvar i;
generate
  for (i = 0; i < 32; i++) begin : gen_regs
    d_ff #(.WIDTH(32)) reg_inst (
        .clk_i (clk_i),
        .rst_ni(rst_ni),
        .we_i  (i==0 ? 1'b0 : we_i && (waddr_i == i)),
        .d_i   (wdata_i),
        .q_o   (reg_out[i])
    );
  end

endgenerate

assign rdata1_o = (BYPASS_EN && raddr1_i==waddr_i && we_i && waddr_i!=0) ? wdata_i : reg_out[raddr1_i];
assign rdata2_o = (BYPASS_EN && raddr2_i==waddr_i && we_i && waddr_i!=0) ? wdata_i : reg_out[raddr2_i];

endmodule
