`timescale 1ns / 1ps
// sim/models/CF_SRAM_1024x32.v against the vendor's behavioural model: random
// reads, bit-masked writes and idle cycles; every read must return the same
// word, and outputs must agree on every bit ours drives as known.
module tb_sram_vs_vendor;
  reg clk = 0, en = 0, rwb = 1;
  reg [9:0] ad = 0;
  reg [31:0] ben = 0, di = 0;
  wire [31:0] q_v, q_m;
  integer n, errors = 0, reads = 0, writes = 0;
  always #10 clk = ~clk;
`define P .AD(ad), .BEN(ben), .CLKin(clk), .DI(di), .EN(en), .R_WB(rwb), .ScanOutCC(), \
      .ScanInCC(1'b0), .ScanInDL(1'b0), .ScanInDR(1'b0), .SM(1'b0), .TM(1'b0), \
      .WLBI(1'b0), .WLOFF(1'b0), .vpwrac(1'b1), .vpwrpc(1'b1)
  CF_SRAM_1024x32_macro vendor (.DO(q_v), `P);
  CF_SRAM_1024x32       model  (.DO(q_m), `P);
  initial begin
    for (n = 0; n < 1024 + 60000; n = n + 1) begin
      @(negedge clk);
      if (n < 1024) begin ad = n[9:0]; en = 1; rwb = 0; ben = 32'hFFFFFFFF; end
      else begin
        ad = (n & 64) ? $random & 10'h00F : $random;   // short bursts on 16 words
        en = ($random & 7) != 0; rwb = $random;
        ben = (n & 1) ? $random : {{8{ad[0]}}, {8{ad[1]}}, {8{n[2]}}, {8{n[3]}}};
      end
      di = $random;
      @(posedge clk); #8;
      if (en && rwb) begin
        reads = reads + 1;
        if (q_v !== q_m) begin errors = errors + 1; if (errors < 9) $display("FAIL read %h: vendor %h model %h", ad, q_v, q_m); end
      end else begin
        if (en) writes = writes + 1;
        if (|((q_v ^ q_m) & ~(q_m ^ q_m)) === 1'b1) begin errors = errors + 1; if (errors < 9) $display("FAIL hold/write-through: vendor %h model %h", q_v, q_m); end
      end
    end
    $display("%0d reads, %0d writes: %0d differences", reads, writes, errors);
    $finish;
  end
endmodule
