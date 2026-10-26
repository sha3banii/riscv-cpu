`timescale 1ns / 1ps

// Load-data formatting for the pipelined core's MEM stage, split in two
// so the slow part (decoding size/offset/signedness) happens a stage
// early and the part that sees the SRAM's output is a single AND-OR.
//
// Why: the SRAM macro launches dout0 from the FALLING clock edge (see
// dmem_sram.sv / its liberty), so everything between dout0 and the
// wdata_wb register has half a cycle -- ~2ns at 200MHz. The previous
// formatting (byte-lane mux4 -> halfword mux2 -> size/sign mux ->
// sign-bit fanout -> final load/non-load mux) was ~1.8ns of that.
//
// Semantics are exactly dmem.sv's read table followed by sign/zero
// extension: byte at any offset; halfword at offsets 0/1/2 (offset 3
// crosses a word and reads 0); word only at offset 0 (otherwise 0);
// size 2'b11 reads 0. tb_load_fmt.sv checks every case against that
// reference.

// EX-stage half: everything here depends only on flops and the AGU's
// two low address bits, never on memory data.
module load_fmt_decode (
    input  logic       is_load_i,
    input  logic [1:0] size_i,      // 00 byte, 01 half, 10 word
    input  logic       unsigned_i,
    input  logic [1:0] off_i,       // byte offset within the word
    output logic [3:0] b0_lane_o,   // result[7:0]   from dout lane k
    output logic [2:0] b1_lane_o,   // result[15:8]  from lane 1/2/3 (bit k-1)
    output logic       hi_word_o,   // result[31:16] from dout[31:16]
    output logic [3:0] sgn_b_o,     // signed byte: sign = dout[8k+7]
    output logic [2:0] sgn_h_o,     // signed half: sign = dout[8k+15], k=0..2
    output logic       sel_res_o    // not a load: pass the ALU result
);
  always_comb begin
    b0_lane_o = '0; b1_lane_o = '0; hi_word_o = 1'b0;
    sgn_b_o   = '0; sgn_h_o   = '0;
    sel_res_o = !is_load_i;
    if (is_load_i) begin
      case (size_i)
        2'b00: begin
          b0_lane_o[off_i] = 1'b1;
          if (!unsigned_i) sgn_b_o[off_i] = 1'b1;
        end
        2'b01: begin
          if (off_i != 2'd3) begin
            b0_lane_o[off_i]   = 1'b1;
            b1_lane_o[off_i]   = 1'b1;   // lane off+1, stored at index off
            if (!unsigned_i) sgn_h_o[off_i] = 1'b1;
          end
        end
        2'b10: begin
          if (off_i == 2'd0) begin
            b0_lane_o[0] = 1'b1;
            b1_lane_o[0] = 1'b1;
            hi_word_o    = 1'b1;
          end
        end
        default: ;
      endcase
    end
  end
endmodule

// MEM-stage half: a flat AND-OR of the raw word under the registered
// selects. The sign bit is one small AND-OR too, then fans out.
module load_fmt (
    input  logic [31:0] word_i,
    input  logic [31:0] res_i,      // the non-load result (result_mem)
    input  logic [3:0]  b0_lane_i,
    input  logic [2:0]  b1_lane_i,
    input  logic        hi_word_i,
    input  logic [3:0]  sgn_b_i,
    input  logic [2:0]  sgn_h_i,
    input  logic        sel_res_i,
    output logic [31:0] data_o
);
  logic sign_b, sign_h;
  assign sign_b = (sgn_b_i[0] & word_i[7])  | (sgn_b_i[1] & word_i[15]) |
                  (sgn_b_i[2] & word_i[23]) | (sgn_b_i[3] & word_i[31]);
  assign sign_h = (sgn_h_i[0] & word_i[15]) | (sgn_h_i[1] & word_i[23]) |
                  (sgn_h_i[2] & word_i[31]);

  assign data_o[7:0]   = ({8{b0_lane_i[0]}} & word_i[7:0])   |
                         ({8{b0_lane_i[1]}} & word_i[15:8])  |
                         ({8{b0_lane_i[2]}} & word_i[23:16]) |
                         ({8{b0_lane_i[3]}} & word_i[31:24]) |
                         ({8{sel_res_i}}    & res_i[7:0]);
  assign data_o[15:8]  = ({8{b1_lane_i[0]}} & word_i[15:8])  |
                         ({8{b1_lane_i[1]}} & word_i[23:16]) |
                         ({8{b1_lane_i[2]}} & word_i[31:24]) |
                         {8{sign_b}}                          |
                         ({8{sel_res_i}}    & res_i[15:8]);
  assign data_o[31:16] = ({16{hi_word_i}}   & word_i[31:16]) |
                         {16{sign_b | sign_h}}                |
                         ({16{sel_res_i}}   & res_i[31:16]);
endmodule
