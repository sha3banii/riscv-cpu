`timescale 1ns / 1ps

// Pipelined counterpart to fpga_top.sv -- same purpose (give a core
// with no real board I/O something synthesis-visible to do, via
// retired_o/pc_o debug ports, so Yosys can't prove the logic has no
// effect and delete it), wrapping core_pipelined.sv instead of
// core.sv. See fpga_top.sv's own header for why this is deliberately
// NOT the eventual Caravel wrapper.
//
// This is also the actual test of the hypothesis that started the
// whole pipelining effort: fpga_top.sv's own history (see its header
// and docs/design-notes.md's 2026-10-17 entries) found that core.sv's
// imem.sv never maps to real BRAM because its read is purely
// combinational, forcing a choice between a trivial program (Yosys
// proves most decode logic unreachable and deletes it, LUT count
// collapses to near-nothing) and a diverse one (Yosys has no BRAM
// primitive available, so it builds the 256-entry lookup as a literal
// LUT-based mux instead, LUT count explodes). imem_pipelined.sv's read
// is registered specifically to let BRAM inference succeed -- using
// the SAME trivial basic_test.hex that broke core.sv's version is the
// direct way to check whether that actually worked: if it did, this
// shouldn't collapse the same way, since a real BRAM's stored content
// is opaque to logic optimization regardless of how sparse it is.
module fpga_top_pipelined (
    input  logic clk_i,
    input  logic rst_ni,
    output logic [3:0] led_o
);

  logic        retired;
  logic [31:0] pc;

  // The board's reset button is asynchronous (and bouncy); the core
  // needs a reset that deasserts synchronously to clk_i.
  logic rst_sync_n;
  rst_sync u_rst_sync (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .rst_no (rst_sync_n)
  );

  // Absolute path for the same reason as fpga_top.sv's own core
  // instantiation -- symbiflow_synth's working directory isn't this
  // repo.
  core_pipelined #(
      // CoreMark, with memories sized to what it needs (2026-11-07): 16KB
      // instruction memory (11.8KB of code) and 16KB data memory (its
      // data + 8KB stack end ~9.6KB in; the result/halt words land at the
      // top). Previously basic_test.hex in a 1KB imem with a 64KB dmem,
      // which was neither CoreMark-capable nor a realistic Fmax
      // measurement (16 RAMB36s of dmem spread across the device).
      .INIT_FILE("/home/faisal/projects/riscv-cpu/sw/coremark/coremark.imem.hex"),
      .IMEM_DEPTH_WORDS(4096),
      .DMEM_DEPTH_BYTES(16384),
      .DMEM_INIT_FILE("/home/faisal/projects/riscv-cpu/sw/coremark/coremark.dmem.hex"),
      .FAST_ADDERS(1'b0),      // Vivado's CARRY4 chain beats a LUT prefix network
      .DUP_CRITICAL(1'b0),     // instr register lives in the BRAM; Vivado replicates itself
      .LATCH_RF(1'b0),         // latches map poorly on FPGA
      .LUTRAM_RF(1'b1),        // distributed-RAM register file (RAM32M)
      .IMEM_REG_OUT(1'b1)      // instruction BRAM output register, read a cycle early
  ) u_core (
      .clk_i     (clk_i),
      .rst_ni    (rst_sync_n),
      .retired_o (retired),
      .pc_o      (pc)
  );

  logic [23:0] heartbeat_div;
  always_ff @(posedge clk_i) begin
    if (!rst_sync_n) heartbeat_div <= 24'b0;
    else if (retired) heartbeat_div <= heartbeat_div + 24'd1;
  end

  assign led_o = {pc[11:9], heartbeat_div[23]};

endmodule
