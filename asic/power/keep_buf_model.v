// The buffers keep_buf (rtl/keep_dup.sv) places with NN_CLKGATE, for RTL
// simulation. Not for netlists: the cell library defines them there.
module sky130_fd_sc_hd__buf_4 (input A, output X);
  assign X = A;
endmodule
module sky130_fd_sc_hd__buf_12 (input A, output X);
  assign X = A;
endmodule
