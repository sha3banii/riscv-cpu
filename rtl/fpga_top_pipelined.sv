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
module fpga_top_pipelined #(
    // Core clock from the Arty's 100MHz oscillator through an MMCM:
    // f_core = 100MHz * CLK_MULT / CLK_DIV, with the VCO (100MHz *
    // CLK_MULT) kept inside Artix-7 -1's 600-1200MHz range. Default
    // 8/5 = 160MHz. RV32I alone closed 9/5 = 180MHz (2026-11-07); with the
    // M extension the forwarded operands into the DSP multipliers limit it
    // to ~164MHz post-route (2026-12-20), and 160 is the nearest ratio.
    /* verilator lint_off UNUSEDPARAM */  // MMCM-only (synthesis branch)
    parameter     IMEM_HEX = "/home/faisal/projects/riscv-cpu/sw/coremark/coremark_rv32im.imem.hex",
    parameter     DMEM_HEX = "/home/faisal/projects/riscv-cpu/sw/coremark/coremark_rv32im.dmem.hex",
    parameter int CLK_MULT = 8,
    parameter int CLK_DIV  = 5,
    // 0: no MMCM, core clocked straight from clk_i. Used by Fmax-
    // exploration builds (vivado_synth.tcl with a target period), whose
    // override constrains clk_i itself.
    parameter bit USE_MMCM = 1'b1
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic clk_i,
    input  logic rst_ni,
    output logic [3:0] led_o
);

  // Core clock. The MMCM (and its BUFGs) only exist for synthesis;
  // lint and simulation see the input clock passed through.
  logic clk_core, mmcm_locked;
`ifdef SYNTHESIS
  if (USE_MMCM) begin : g_mmcm
  logic clk_mmcm, clk_fb, clk_fb_buf;
  MMCME2_BASE #(
      .CLKIN1_PERIOD   (10.0),
      .DIVCLK_DIVIDE   (1),
      .CLKFBOUT_MULT_F (CLK_MULT * 1.0),
      .CLKOUT0_DIVIDE_F(CLK_DIV * 1.0)
  ) u_mmcm (
      .CLKIN1  (clk_i),
      .CLKFBIN (clk_fb_buf),
      .CLKFBOUT(clk_fb),
      .CLKOUT0 (clk_mmcm),
      .LOCKED  (mmcm_locked),
      .RST     (1'b0),
      .PWRDWN  (1'b0),
      /* verilator lint_off PINCONNECTEMPTY */
      .CLKFBOUTB(), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(),
      .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
      /* verilator lint_on PINCONNECTEMPTY */
  );
  BUFG u_bufg_fb   (.I(clk_fb),   .O(clk_fb_buf));
  BUFG u_bufg_core (.I(clk_mmcm), .O(clk_core));
  end else begin : g_no_mmcm
    assign clk_core    = clk_i;
    assign mmcm_locked = 1'b1;
  end
`else
  assign clk_core    = clk_i;
  assign mmcm_locked = 1'b1;
`endif

  logic        retired;
  /* verilator lint_off UNUSEDSIGNAL */  // only pc[11:9] drives LEDs
  logic [31:0] pc;
  /* verilator lint_on UNUSEDSIGNAL */

  // The board's reset button is asynchronous (and bouncy); the core
  // needs a reset that deasserts synchronously to clk_i.
  logic rst_sync_n;
  // Reset is held until the MMCM has locked, then released
  // synchronously to the core clock.
  rst_sync u_rst_sync (
      .clk_i  (clk_core),
      .rst_ni (rst_ni && mmcm_locked),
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
      // The rv32im build (sw/coremark/build.sh rv32im), since 2026-12-20.
      .INIT_FILE(IMEM_HEX),
      .IMEM_DEPTH_WORDS(4096),
      .DMEM_DEPTH_BYTES(16384),
      .DMEM_INIT_FILE(DMEM_HEX),
      .FAST_ADDERS(1'b0),      // Vivado's CARRY4 chain beats a LUT prefix network
      .DUP_CRITICAL(1'b0),     // instr register lives in the BRAM; Vivado replicates itself
      .LUTRAM_RF(1'b1),        // distributed-RAM register file (RAM32M)
      .IMEM_REG_OUT(1'b1),     // instruction BRAM output register, read a cycle early
      // The ASIC's pipeline timing (2026-12-20): loads formatted and the
      // multiply finished in WB, with the same stall cycles. The board is
      // then a cycle-exact prototype of the chip; only leaf blocks differ
      // (BRAM vs SRAM macro, DSP vs gate multiplier, adder style).
      .LOAD_FMT_WB(1'b1)
  ) u_core (
      .clk_i     (clk_core),
      .rst_ni    (rst_sync_n),
      .retired_o (retired),
      .pc_o      (pc)
  );

  logic [23:0] heartbeat_div;
  always_ff @(posedge clk_core) begin
    if (!rst_sync_n) heartbeat_div <= 24'b0;
    else if (retired) heartbeat_div <= heartbeat_div + 24'd1;
  end

  assign led_o = {pc[11:9], heartbeat_div[23]};

endmodule
