`timescale 1ns / 1ps

// Checks load_fmt_decode.sv + load_fmt.sv against a straightforward
// reference: dmem.sv's read table followed by sign/zero extension (the
// pipelined core's previous load path), for every size x offset x
// signedness x load/non-load combination with random data.
module tb_load_fmt;

  logic        is_load, uns;
  logic [1:0]  size, off;
  logic [31:0] word, res, got;
  logic [3:0]  b0; logic [2:0] b1; logic hi; logic [3:0] sb; logic [2:0] sh; logic sr;

  load_fmt_decode u_dec (
      .is_load_i(is_load), .size_i(size), .unsigned_i(uns), .off_i(off),
      .b0_lane_o(b0), .b1_lane_o(b1), .hi_word_o(hi), .sgn_b_o(sb), .sgn_h_o(sh), .sel_res_o(sr)
  );
  load_fmt u_fmt (
      .word_i(word), .res_i(res), .b0_lane_i(b0), .b1_lane_i(b1), .hi_word_i(hi),
      .sgn_b_i(sb), .sgn_h_i(sh), .sel_res_i(sr), .data_o(got)
  );

  function automatic logic [31:0] reference(logic ld, logic [1:0] sz, logic u,
                                            logic [1:0] o, logic [31:0] w, logic [31:0] r);
    logic [31:0] raw;
    if (!ld) return r;
    case (sz)
      2'b00: raw = {24'b0, w[8*o +: 8]};
      2'b01: case (o)
               2'd0: raw = {16'b0, w[15:0]};
               2'd1: raw = {16'b0, w[23:8]};
               2'd2: raw = {16'b0, w[31:16]};
               2'd3: raw = 32'b0;
             endcase
      2'b10: raw = (o == 2'd0) ? w : 32'b0;
      default: raw = 32'b0;
    endcase
    case (sz)
      2'b00: return u ? {24'b0, raw[7:0]}  : {{24{raw[7]}},  raw[7:0]};
      2'b01: return u ? {16'b0, raw[15:0]} : {{16{raw[15]}}, raw[15:0]};
      default: return raw;
    endcase
  endfunction

  int errors = 0, checks = 0;
  initial begin
    for (int c = 0; c < 64; c++) begin
      {is_load, uns, size, off} = c[5:0];
      for (int r = 0; r < 4000; r++) begin
        word = $urandom; res = $urandom;
        if (r < 4) word = (r == 0) ? 32'h0 : (r == 1) ? 32'hFFFF_FFFF : (r == 2) ? 32'h8080_8080 : 32'h7F7F_7F7F;
        #1; checks++;
        if (got !== reference(is_load, size, uns, off, word, res)) begin
          if (errors < 20) $display("FAIL: ld=%b u=%b sz=%b off=%0d word=%h -> got %h expected %h",
                                    is_load, uns, size, off, word, got,
                                    reference(is_load, size, uns, off, word, res));
          errors++;
        end
      end
    end
    $display("%0d checks", checks);
    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

endmodule
