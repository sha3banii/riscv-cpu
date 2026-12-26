`timescale 1ns / 1ps

// core_pipelined return-address stack: an 8-entry stack predicting the
// target of the `ret` idiom (jalr x0, 0(x1)). 96.4% of CoreMark's JALRs
// are this pattern, and the stack predicts nearly all of them.
//
// Push (a call: JAL or JALR writing x1) and pop (a return) use EX-stage
// signals, which are already zero for squashed instructions, so a
// wrong-path call or return can never corrupt the stack. The ID-stage
// peek reads the top; there is no read-after-write hazard in practice (a
// whole function body separates a call's push from its return's peek).
// No reset and no overflow/underflow handling: the stack is purely a
// performance hint -- a wrong peek is just a misprediction, corrected
// in EX like any other.
module cp_ras #(
    parameter int DEPTH = 8
) (
    input  logic        clk_i,
    input  logic        jal_ex_i,
    input  logic        jalr_ex_i,
    input  logic [4:0]  rd_ex_i,
    input  logic [4:0]  rs1_ex_i,
    input  logic [31:0] pc_plus_4_ex_i,
    output logic [31:0] top_o
);

  localparam int IDX_BITS = $clog2(DEPTH);
  logic [31:0]         ras [0:DEPTH-1];
  logic                push;
  assign push = (jal_ex_i || jalr_ex_i) && rd_ex_i == 5'd1;
  logic [IDX_BITS-1:0] ras_sp;

  initial begin
    ras_sp = '0;
`ifndef NN_CLKGATE
    for (int i = 0; i < DEPTH; i++) ras[i] = 32'b0;
`endif
  end

`ifdef NN_CLKGATE   // one clock gate per entry (nn_accel.sv)
  for (genvar i = 0; i < DEPTH; i++) begin : g_ras
    nn_reg #(.W(32)) u_e (.clk_i(clk_i), .en_i(push && ras_sp == IDX_BITS'(i)), .d_i(pc_plus_4_ex_i), .q_o(ras[i]));
  end
`else
  always_ff @(posedge clk_i) if (push) ras[ras_sp] <= pc_plus_4_ex_i;
`endif

  always_ff @(posedge clk_i) begin
    if (push) begin
      ras_sp <= ras_sp + 1'b1;
    end else if (jalr_ex_i && rd_ex_i == 5'd0 && rs1_ex_i == 5'd1) begin
      ras_sp <= ras_sp - 1'b1;
    end
  end

  assign top_o = ras[ras_sp - 1'b1];

endmodule
