// The buffers keep_buf (rtl/keep_dup.sv) places with NN_CLKGATE, for RTL
// simulation. Not for netlists: the cell library defines them there.
module sky130_fd_sc_hd__buf_4 (input A, output X);
  assign X = A;
endmodule
module sky130_fd_sc_hd__buf_12 (input A, output X);
  assign X = A;
endmodule
// The other library cells the RTL names itself (nn_accel.sv).
module sky130_fd_sc_hd__fa_1(input A, input B, input CIN, output COUT, output SUM); assign {COUT, SUM} = {1'b0, A} + {1'b0, B} + {1'b0, CIN}; endmodule
module sky130_fd_sc_hd__mux4_1(input A0, input A1, input A2, input A3, input S0, input S1, output X); assign X = S1 ? (S0 ? A3 : A2) : (S0 ? A1 : A0); endmodule
// Latch. Its data is steady while it is open, so for a register that reads it, changing when it closes is the same as
// changing right after it opens; and at the opening edge itself, where hardware still reads the old value, there is no race.
module sky130_fd_sc_hd__dlxtp_1(input D, input GATE, output reg Q); always @(negedge GATE) Q <= D; endmodule
