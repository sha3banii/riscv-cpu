// CF_SRAM_1024x32 for the power runs: sim/models' behaviour, plus a report of
// every access to the harness (its energy comes from the vendor's liberty).
module CF_SRAM_1024x32 (
    output reg [31:0] DO, output ScanOutCC, input [9:0] AD, input [31:0] BEN, input CLKin,
    input [31:0] DI, input EN, input R_WB, input ScanInCC, ScanInDL, ScanInDR, SM, TM, WLBI, WLOFF,
    input vpwrac, vpwrpc
);
  import "DPI-C" function void sram_access(input int kind);
  reg [31:0] mem [0:1023];
  string path;
  int imem;
  initial begin
    path = $sformatf("%m"); imem = 0;
    for (int i = 0; i + 6 <= path.len(); i++) if (path.substr(i, i + 5) == "u_imem") imem = 2;
  end
  assign ScanOutCC = 1'b1;
  always @(posedge CLKin) if (EN) begin
    sram_access(imem + (R_WB ? 0 : 1));
    if (R_WB) DO <= mem[AD];
    else begin mem[AD] <= (mem[AD] & ~BEN) | (DI & BEN); DO <= DI & BEN; end
  end
endmodule
