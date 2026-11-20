`timescale 1ns / 1ps

// Architectural trace of core_pipelined for golden-model co-simulation
// against Sail (bench/cosim/run_cosim.sh compares the two).
//
// Logs, in program order:
//   REG_TRACE:   "x<rd> <value>"       for every register writeback
//                (at WB, which is in order; x0 never appears)
//   STORE_TRACE: "<addr> <size> <value>" for every store as it is issued
//                to data memory in EX (killed instructions never issue),
//                value masked to the access size (byte/half/word).
// Runs until a halt word (0xC001C0DE pass / 0xBAADC0DE fail, at 0xFFF8
// mod 64KB: CoreMark's 0xFFF8 and riscv-arch-test's 0x8FFF8) appears in
// data memory, or MAX_CYCLES. Plusargs +IMEM_HEX= +DMEM_HEX= +REG_TRACE=
// +STORE_TRACE= override the parameters at run time, so one build can
// sweep many programs.
module tb_cosim_core #(
    parameter int    FPGA_CFG    = 0,
    // 1: load formatting in WB (core LOAD_FMT_WB), the ASIC SRAM read fix.
    parameter int    LOAD_FMT_WB = 0,
    parameter        IMEM_HEX    = "../../sw/coremark/coremark.imem.hex",
    parameter        DMEM_HEX    = "../../sw/coremark/coremark.dmem.hex",
    parameter string REG_TRACE   = "core_reg_trace.txt",
    parameter string STORE_TRACE = "core_store_trace.txt",
    parameter int    MAX_CYCLES  = 20_000_000
);

  localparam int IMEM_WORDS = 'h10000;
  localparam int DMEM_BYTES = 'h10000;
  localparam logic [31:0] HALT_MAGIC = 32'hC001C0DE;
  localparam logic [31:0] FAIL_MAGIC = 32'hBAADC0DE;

  logic clk = 0, rst_n = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  core_pipelined #(
      .INIT_FILE       (IMEM_HEX),
      .IMEM_DEPTH_WORDS(IMEM_WORDS),
      .DMEM_DEPTH_BYTES(DMEM_BYTES),
      .DMEM_INIT_FILE  (DMEM_HEX),
      .FAST_ADDERS     (FPGA_CFG == 0),
      .DUP_CRITICAL    (FPGA_CFG == 0),
      .LUTRAM_RF       (FPGA_CFG != 0),
      .IMEM_REG_OUT    (FPGA_CFG != 0),
      .LOAD_FMT_WB     (LOAD_FMT_WB != 0)
  ) DUT (
      .clk_i (clk),
      .rst_ni(rst_n)
  );

  integer reg_fd, store_fd;
  string imem_hex, dmem_hex, reg_trace, store_trace;
  initial begin
    reg_trace = REG_TRACE;
    store_trace = STORE_TRACE;
    void'($value$plusargs("REG_TRACE=%s", reg_trace));
    void'($value$plusargs("STORE_TRACE=%s", store_trace));
    reg_fd   = $fopen(reg_trace, "w");
    store_fd = $fopen(store_trace, "w");
    // Run-time program override, after the memories' own time-zero
    // $readmemh of the parameter images (initial-block order is
    // undefined) and before the first clock edge (5ns).
    #1;
    if ($value$plusargs("IMEM_HEX=%s", imem_hex)) $readmemh(imem_hex, DUT.u_imem.mem);
    if ($value$plusargs("DMEM_HEX=%s", dmem_hex)) $readmemh(dmem_hex, DUT.gen_dmem_ff.u_dmem.mem);
  end

  always @(posedge clk) if (rst_n) begin
    if (DUT.reg_we_wb && DUT.rd_wb != 5'd0)
      $fwrite(reg_fd, "x%0d %08h\n", DUT.rd_wb, DUT.wdata_wb);
    if (DUT.mem_write_ex) begin
      case (DUT.mem_size_ex)
        2'b00:   $fwrite(store_fd, "%08h 1 %08h\n", DUT.agu_sum_ex, DUT.rdata2_ex_fwd & 32'hFF);
        2'b01:   $fwrite(store_fd, "%08h 2 %08h\n", DUT.agu_sum_ex, DUT.rdata2_ex_fwd & 32'hFFFF);
        default: $fwrite(store_fd, "%08h 4 %08h\n", DUT.agu_sum_ex, DUT.rdata2_ex_fwd);
      endcase
    end
  end

  longint cycles;
  initial begin
    cycles = 0;
    repeat (2) @(posedge clk);
    #1 rst_n = 1;
    while (DUT.gen_dmem_ff.u_dmem.mem[('hFFF8 % DMEM_BYTES) / 4] !== HALT_MAGIC &&
           DUT.gen_dmem_ff.u_dmem.mem[('hFFF8 % DMEM_BYTES) / 4] !== FAIL_MAGIC && cycles < MAX_CYCLES) begin
      @(posedge clk); #1;
      cycles++;
    end
    // Let the halt store's neighbours drain through WB before closing.
    repeat (8) @(posedge clk);
    $fclose(reg_fd);
    $fclose(store_fd);
    $display("core trace done: %0s at cycle %0d",
             (cycles < MAX_CYCLES) ? "halted" : "TIMEOUT", cycles);
    $finish;
  end

endmodule
