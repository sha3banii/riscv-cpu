`timescale 1ns / 1ps

// PicoRV32 with the same memories as this project's FPGA CoreMark build
// (16KB instruction BRAM at 0x0, 16KB data BRAM at 0x80000, selected by
// address bit 19), for a same-flow comparison. Reads use PicoRV32's
// look-ahead interface -- mem_la_read/mem_la_addr arrive one cycle
// before mem_valid -- so a registered BRAM read is ready exactly when
// mem_valid rises: zero wait states, the way PicoRV32 is meant to be
// paired with BRAM. Writes complete in the mem_valid cycle. The
// CoreMark result/halt words (0xFFC0-0xFFF8, bit 19 = 0) land at the top
// of the instruction BRAM, above the 11.8KB of code.
//
// The CPU/memory loop has no other outputs, so led_o carries a checksum
// of all store data -- otherwise synthesis may remove the whole system.
module picorv32_bram_sys #(
    parameter bit BARREL_SHIFTER = 1'b0,
    parameter     IMEM_INIT = "",
    parameter     DMEM_INIT = ""
) (
    input  logic       clk,
    input  logic       resetn,
    output logic [3:0] led_o
);

  logic        mem_valid, mem_instr, mem_ready, trap, mem_la_read, mem_la_write;
  logic [31:0] mem_addr, mem_wdata, mem_rdata, mem_la_addr;
  logic [3:0]  mem_wstrb;

  /* verilator lint_off PINCONNECTEMPTY */
  picorv32 #(
      .BARREL_SHIFTER(BARREL_SHIFTER),
      .ENABLE_MUL(0), .ENABLE_DIV(0), .COMPRESSED_ISA(0)
  ) u_cpu (
      .clk(clk), .resetn(resetn), .trap(trap),
      .mem_valid(mem_valid), .mem_instr(mem_instr), .mem_ready(mem_ready),
      .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb), .mem_rdata(mem_rdata),
      .mem_la_read(mem_la_read), .mem_la_write(mem_la_write), .mem_la_addr(mem_la_addr),
      .mem_la_wdata(), .mem_la_wstrb(),
      .pcpi_valid(), .pcpi_insn(), .pcpi_rs1(), .pcpi_rs2(),
      .pcpi_wr(1'b0), .pcpi_rd(32'b0), .pcpi_wait(1'b0), .pcpi_ready(1'b0),
      .irq(32'b0), .eoi(), .trace_valid(), .trace_data()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  logic [31:0] imem [0:4095];
  logic [31:0] dmem [0:4095];
  initial begin
    if (IMEM_INIT != "") $readmemh(IMEM_INIT, imem);
    if (DMEM_INIT != "") $readmemh(DMEM_INIT, dmem);
  end

  // Reads: started by the look-ahead pulse, one per BRAM.
  logic [31:0] i_q, d_q;
  logic        rsel_q;
  always_ff @(posedge clk) begin
    if (mem_la_read) begin
      i_q    <= imem[mem_la_addr[13:2]];
      d_q    <= dmem[mem_la_addr[13:2]];
      rsel_q <= mem_la_addr[19];
    end
  end
  assign mem_rdata = rsel_q ? d_q : i_q;
  assign mem_ready = mem_valid;

  // Writes: in the mem_valid cycle, byte-enabled.
  always_ff @(posedge clk) begin
    if (mem_valid && !mem_addr[19]) begin
      if (mem_wstrb[0]) imem[mem_addr[13:2]][7:0]   <= mem_wdata[7:0];
      if (mem_wstrb[1]) imem[mem_addr[13:2]][15:8]  <= mem_wdata[15:8];
      if (mem_wstrb[2]) imem[mem_addr[13:2]][23:16] <= mem_wdata[23:16];
      if (mem_wstrb[3]) imem[mem_addr[13:2]][31:24] <= mem_wdata[31:24];
    end
  end
  always_ff @(posedge clk) begin
    if (mem_valid && mem_addr[19]) begin
      if (mem_wstrb[0]) dmem[mem_addr[13:2]][7:0]   <= mem_wdata[7:0];
      if (mem_wstrb[1]) dmem[mem_addr[13:2]][15:8]  <= mem_wdata[15:8];
      if (mem_wstrb[2]) dmem[mem_addr[13:2]][23:16] <= mem_wdata[23:16];
      if (mem_wstrb[3]) dmem[mem_addr[13:2]][31:24] <= mem_wdata[31:24];
    end
  end

  logic [31:0] store_sum;
  always_ff @(posedge clk) begin
    if (!resetn) store_sum <= 32'b0;
    else if (mem_valid && |mem_wstrb) store_sum <= store_sum ^ mem_wdata;
  end
  assign led_o = {trap, ^store_sum[31:16], ^store_sum[15:0], mem_la_write};
endmodule
