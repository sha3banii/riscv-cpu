// Interface of ChipFoundry's CF_SRAM_1024x32 for synthesis (the macro itself:
// fetch.sh).
(* blackbox *)
module CF_SRAM_1024x32 (
`ifdef USE_POWER_PINS
    inout         vgnd, vnb, vpb, vpwra, vpwrm, vpwrp,
`endif
    output [31:0] DO,
    output        ScanOutCC,
    input  [9:0]  AD,
    input  [31:0] BEN,
    input         CLKin,
    input  [31:0] DI,
    input         EN,
    input         R_WB,
    input         ScanInCC, ScanInDL, ScanInDR, SM, TM, WLBI, WLOFF,
    input         vpwrac, vpwrpc
);
endmodule
