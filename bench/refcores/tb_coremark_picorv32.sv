`timescale 1ns / 1ps

// Same-flow comparison harness: runs this project's exact CoreMark image
// (sw/coremark/coremark.{imem,dmem}.hex, RV32I, -O2, ITERATIONS=1) on
// PicoRV32 (github.com/YosysHQ/picorv32, read from ~/tools/refcores),
// counting cycles from reset release to the halt word exactly as
// sim/tb_coremark_pipelined.sv does, and checking the same CRC report.
//
// Memory: one unified 1MB array (code at 0x0, data at 0x80000, the
// result/halt words at 0xFFC0-0xFFF8) answering with ZERO wait states
// -- mem_ready in the same cycle as mem_valid -- PicoRV32's most
// favorable memory, so the comparison can't handicap it.
module tb_coremark_picorv32 #(
    parameter bit BARREL_SHIFTER = 1'b0   // PicoRV32 default: two-stage shift
);

  localparam int REPORT_ADDR = 'hFFC0;
  localparam int HALT_ADDR   = 'hFFF8;
  localparam logic [31:0] HALT_MAGIC = 32'hC001C0DE;
  localparam int MAX_CYCLES  = 20_000_000;

  logic clk = 0, resetn = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  logic        mem_valid, mem_instr, mem_ready, trap;
  logic [31:0] mem_addr, mem_wdata, mem_rdata;
  logic [3:0]  mem_wstrb;

  /* verilator lint_off PINCONNECTEMPTY */
  picorv32 #(
      .BARREL_SHIFTER(BARREL_SHIFTER),
      .ENABLE_MUL(0), .ENABLE_DIV(0), .COMPRESSED_ISA(0)   // RV32I, like ours
  ) u_cpu (
      .clk(clk), .resetn(resetn), .trap(trap),
      .mem_valid(mem_valid), .mem_instr(mem_instr), .mem_ready(mem_ready),
      .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb), .mem_rdata(mem_rdata),
      .mem_la_read(), .mem_la_write(), .mem_la_addr(), .mem_la_wdata(), .mem_la_wstrb(),
      .pcpi_valid(), .pcpi_insn(), .pcpi_rs1(), .pcpi_rs2(),
      .pcpi_wr(1'b0), .pcpi_rd(32'b0), .pcpi_wait(1'b0), .pcpi_ready(1'b0),
      .irq(32'b0), .eoi(), .trace_valid(), .trace_data()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  logic [31:0] mem [0:(1<<18)-1];   // 1MB, word-addressed by addr[19:2]
  initial begin
    $readmemh("../../sw/coremark/coremark.imem.hex", mem, 0);
    $readmemh("../../sw/coremark/coremark.dmem.hex", mem, 'h80000 >> 2);
  end

  assign mem_ready = mem_valid;
  assign mem_rdata = mem[mem_addr[19:2]];
  always @(posedge clk) begin
    if (mem_valid) begin
      if (mem_wstrb[0]) mem[mem_addr[19:2]][7:0]   <= mem_wdata[7:0];
      if (mem_wstrb[1]) mem[mem_addr[19:2]][15:8]  <= mem_wdata[15:8];
      if (mem_wstrb[2]) mem[mem_addr[19:2]][23:16] <= mem_wdata[23:16];
      if (mem_wstrb[3]) mem[mem_addr[19:2]][31:24] <= mem_wdata[31:24];
    end
  end

  function automatic logic [31:0] report_word(int idx);
    report_word = mem[(REPORT_ADDR >> 2) + idx];
  endfunction

  longint cycles, instr_fetches;
  always @(posedge clk) if (resetn && mem_valid && mem_ready && mem_instr) instr_fetches++;

  initial begin
    cycles = 0; instr_fetches = 0;
    repeat (2) @(posedge clk);
    #1 resetn = 1;
    while (mem[HALT_ADDR >> 2] !== HALT_MAGIC && cycles < MAX_CYCLES && !trap) begin
      @(posedge clk); #1;
      cycles++;
    end
    if (mem[HALT_ADDR >> 2] === HALT_MAGIC) begin
      $display("PicoRV32 (BARREL_SHIFTER=%0d) CoreMark halted at cycle %0d", BARREL_SHIFTER, cycles);
      $display("  crc=0x%04h crclist=0x%04h crcmatrix=0x%04h crcstate=0x%04h",
               report_word(0), report_word(1), report_word(2), report_word(3));
      $display("  iterations=%0d err=%0d", report_word(4), report_word(5));
      $display("CoreMark/MHz = %0f", (report_word(4) * 1_000_000.0) / cycles);
      $display("instructions fetched=%0d CPI=%0f", instr_fetches, real'(cycles) / real'(instr_fetches));
    end else if (trap) begin
      $display("TRAP at cycle %0d", cycles);
    end else begin
      $display("TIMEOUT after %0d cycles", cycles);
    end
    $finish;
  end

endmodule
