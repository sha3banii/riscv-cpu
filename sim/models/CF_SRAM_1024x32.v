// Zero-delay behavioural model of ChipFoundry's CF_SRAM_1024x32, written from
// its datasheet for Verilator (the vendor's own model is not redistributable;
// sim/run_vendor_sram_check.sh compares the two). 1024 x 32, one port; inputs
// are sampled on CLKin's rising edge and DO follows it. R_WB: 1 read, 0 write.
// BEN is a per-bit write enable. A write drives the written bits onto DO; the
// bits it leaves alone are X there (the core never uses them). EN low: DO holds.
module CF_SRAM_1024x32 (
    output reg [31:0] DO,
    output            ScanOutCC,
    input  [9:0]      AD,
    input  [31:0]     BEN,
    input             CLKin,
    input  [31:0]     DI,
    input             EN,
    input             R_WB,
    input             ScanInCC, ScanInDL, ScanInDR, SM, TM, WLBI, WLOFF,
    input             vpwrac, vpwrpc
);
  reg [31:0] mem [0:1023];
  assign ScanOutCC = 1'b1;
  always @(posedge CLKin) begin
    if (SM || TM || WLBI || WLOFF || ScanInCC || ScanInDL || ScanInDR || !vpwrac || !vpwrpc)
      $error("CF_SRAM_1024x32: a test or power pin is not at its operating value");
    if (EN) begin
      if (R_WB) DO <= mem[AD];
      else begin
        mem[AD] <= (mem[AD] & ~BEN) | (DI & BEN);
        DO      <= (DI & BEN) | (32'bx & ~BEN);
      end
    end
  end
endmodule
