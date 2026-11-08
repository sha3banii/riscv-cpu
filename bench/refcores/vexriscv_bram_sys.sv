`timescale 1ns / 1ps

// VexRiscv (a generated configuration, read from ~/tools/refcores/
// VexRiscv) with the same memories as this project's FPGA CoreMark
// build: 16KB instruction BRAM at 0x0 and 16KB data BRAM at 0x80000.
// VexRiscv's "simple" buses map directly onto BRAM: commands are always
// accepted, and a response comes from the registered BRAM read one
// cycle later -- the timing these buses are designed for. The data bus
// is decoded by address bit 19; stores below 0x80000 (CoreMark's
// result/halt words at 0xFFC0-0xFFF8) land at the top of the
// instruction BRAM through its second port, as in picorv32_bram_sys.
//
// led_o carries a checksum of all store data so synthesis keeps the
// closed CPU/memory loop.
module vexriscv_bram_sys #(
    parameter IMEM_INIT = "",
    parameter DMEM_INIT = ""
) (
    input  logic       clk,
    input  logic       resetn,
    output logic [3:0] led_o
);

  logic        ibus_cmd_valid, ibus_rsp_valid;
  logic [31:0] ibus_pc, ibus_inst;
  logic        dbus_cmd_valid, dbus_wr, dbus_rsp_ready;
  logic [3:0]  dbus_mask;
  logic [31:0] dbus_addr, dbus_wdata, dbus_rdata;
  logic [1:0]  dbus_size;

  // Define VEX_HAS_DEBUG for configurations that include VexRiscv's
  // debug plugin (e.g. GenNoCacheNoMmuMaxPerf): their debug bus and
  // debugReset are tied off. A define rather than a generate branch,
  // because simulators check port names in untaken branches too.
  /* verilator lint_off PINCONNECTEMPTY */
  VexRiscv u_cpu (
      .iBus_cmd_valid(ibus_cmd_valid), .iBus_cmd_ready(1'b1), .iBus_cmd_payload_pc(ibus_pc),
      .iBus_rsp_valid(ibus_rsp_valid), .iBus_rsp_payload_error(1'b0), .iBus_rsp_payload_inst(ibus_inst),
      .timerInterrupt(1'b0), .externalInterrupt(1'b0), .softwareInterrupt(1'b0),
`ifdef VEX_HAS_DEBUG
      .debug_bus_cmd_valid(1'b0), .debug_bus_cmd_ready(), .debug_bus_cmd_payload_wr(1'b0),
      .debug_bus_cmd_payload_address(8'b0), .debug_bus_cmd_payload_data(32'b0),
      .debug_bus_rsp_data(), .debug_resetOut(), .debugReset(!resetn),
`endif
      .dBus_cmd_valid(dbus_cmd_valid), .dBus_cmd_ready(1'b1), .dBus_cmd_payload_wr(dbus_wr),
      .dBus_cmd_payload_mask(dbus_mask), .dBus_cmd_payload_address(dbus_addr),
      .dBus_cmd_payload_data(dbus_wdata), .dBus_cmd_payload_size(dbus_size),
      .dBus_rsp_ready(dbus_rsp_ready), .dBus_rsp_error(1'b0), .dBus_rsp_data(dbus_rdata),
      .clk(clk), .reset(!resetn)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  logic [31:0] imem [0:4095];
  logic [31:0] dmem [0:4095];
  initial begin
    if (IMEM_INIT != "") $readmemh(IMEM_INIT, imem);
    if (DMEM_INIT != "") $readmemh(DMEM_INIT, dmem);
  end

  // Instruction port: registered read, response one cycle after the command.
  always_ff @(posedge clk) begin
    ibus_inst      <= imem[ibus_pc[13:2]];
    ibus_rsp_valid <= resetn && ibus_cmd_valid;
  end

  // Data port: reads answered one cycle later; writes byte-masked.
  logic        d_sel_q;
  logic [31:0] di_q, dd_q;
  always_ff @(posedge clk) begin
    di_q           <= imem[dbus_addr[13:2]];
    dd_q           <= dmem[dbus_addr[13:2]];
    d_sel_q        <= dbus_addr[19];
    dbus_rsp_ready <= resetn && dbus_cmd_valid && !dbus_wr;
  end
  assign dbus_rdata = d_sel_q ? dd_q : di_q;

  always_ff @(posedge clk) begin
    if (dbus_cmd_valid && dbus_wr && !dbus_addr[19]) begin
      if (dbus_mask[0]) imem[dbus_addr[13:2]][7:0]   <= dbus_wdata[7:0];
      if (dbus_mask[1]) imem[dbus_addr[13:2]][15:8]  <= dbus_wdata[15:8];
      if (dbus_mask[2]) imem[dbus_addr[13:2]][23:16] <= dbus_wdata[23:16];
      if (dbus_mask[3]) imem[dbus_addr[13:2]][31:24] <= dbus_wdata[31:24];
    end
  end
  always_ff @(posedge clk) begin
    if (dbus_cmd_valid && dbus_wr && dbus_addr[19]) begin
      if (dbus_mask[0]) dmem[dbus_addr[13:2]][7:0]   <= dbus_wdata[7:0];
      if (dbus_mask[1]) dmem[dbus_addr[13:2]][15:8]  <= dbus_wdata[15:8];
      if (dbus_mask[2]) dmem[dbus_addr[13:2]][23:16] <= dbus_wdata[23:16];
      if (dbus_mask[3]) dmem[dbus_addr[13:2]][31:24] <= dbus_wdata[31:24];
    end
  end

  logic [31:0] store_sum;
  always_ff @(posedge clk) begin
    if (!resetn) store_sum <= 32'b0;
    else if (dbus_cmd_valid && dbus_wr) store_sum <= store_sum ^ dbus_wdata;
  end
  assign led_o = {^store_sum[31:16], ^store_sum[15:0], ^dbus_size, ibus_rsp_valid};
endmodule
