`timescale 1ns / 1ps

// Pipelined counterpart to tb_coremark.sv -- same program, same halt
// convention, run against core_pipelined.sv instead of core.sv. See
// tb_coremark.sv's own header for the CoreMark/MHz formula and why no
// real timer is needed.
module tb_coremark_pipelined #(
    // 1 = the FPGA build's core parameters (fpga_top_pipelined.sv):
    // behavioral adders, no keep_hierarchy duplication, distributed-RAM
    // register file. 0 = the defaults (ASIC). Run with -GFPGA_CFG=1.
    parameter int FPGA_CFG = 0,
    // 1: load formatting in WB (core LOAD_FMT_WB), the ASIC SRAM read fix.
    parameter int    LOAD_FMT_WB = 0,
    // The CoreMark build to run (sw/coremark/build.sh makes rv32im images).
    parameter        IMEM_HEX = "../sw/coremark/coremark.imem.hex",
    parameter        DMEM_HEX = "../sw/coremark/coremark.dmem.hex",
    // 1: the chip's memories -- 12KB instruction and 16KB data memory in
    // 2KB SRAM macros (USE_SRAM_IMEM/DMEM, preloaded through sram_banks'
    // simulation INIT_FILE). Needs LOAD_FMT_WB=1 and FPGA_CFG=0.
    parameter int    SRAM = 0,
    // Cycle limit (other programs, e.g. bench/kws, run much longer than CoreMark).
    parameter int    MAX_CYC = 8_000_000);

  // FPGA_CFG uses fpga_top_pipelined's right-sized memories (16KB each:
  // CoreMark is 11.8KB of code, and its data + 8KB stack end ~9.6KB into
  // dmem), which also proves the program fits them.
  localparam int IMEM_WORDS = (FPGA_CFG != 0) ? 'h1000 : 'h10000;
  localparam int DMEM_BYTES = (FPGA_CFG != 0) ? 'h4000 : 'h10000;
  localparam int REPORT_INDEX = 'hFFC0;
  localparam int HALT_INDEX   = 'hFFF8;
  localparam logic [31:0] HALT_MAGIC = 32'hC001C0DE;

  logic clk;
  logic rst_n;

  core_pipelined #(
      .INIT_FILE       (IMEM_HEX),
      .IMEM_DEPTH_WORDS(IMEM_WORDS),
      .DMEM_DEPTH_BYTES(DMEM_BYTES),
      .DMEM_INIT_FILE  (DMEM_HEX),
      .FAST_ADDERS     (FPGA_CFG == 0),
      .DUP_CRITICAL    (FPGA_CFG == 0),
      .LUTRAM_RF       (FPGA_CFG != 0),
      .IMEM_REG_OUT    (FPGA_CFG != 0),
      .LOAD_FMT_WB     (LOAD_FMT_WB != 0),
      .USE_SRAM_IMEM   (SRAM != 0),
      .USE_SRAM_DMEM   (SRAM != 0),
      .IMEM_BANKS      (6),
      .DMEM_BANKS      (8)
  ) DUT (
      .clk_i (clk),
      .rst_ni(rst_n)
  );

  initial clk = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  // dmem.sv's mem[] is word-indexed (2026-10-18, see its own header) --
  // HALT_INDEX/REPORT_INDEX are byte addresses matching
  // core_portme.c's own COREMARK_HALT_ADDR/COREMARK_REPORT_BASE, both
  // word-aligned, so /4 gives the word index directly.
  logic [31:0] halt_word;
  // The memories decode addresses modulo their size.
  // With SRAM, the 16KB data memory (8 banks of 512 words) repeats every
  // 16KB: the halt and report words (byte 0xFFF8 -> 0x3FF8, 0xFFC0 ->
  // 0x3FC0) are in bank 7.
  logic [31:0] report_w [6];
  if (SRAM != 0) begin : g_sram_words
    assign halt_word = DUT.gen_dmem_sram.u_dmem.u_banks.g_bank[7].u_macro.mem[(HALT_INDEX/4) % 512];
    for (genvar k = 0; k < 6; k++) begin : g_rw
      assign report_w[k] = DUT.gen_dmem_sram.u_dmem.u_banks.g_bank[7].u_macro.mem[(REPORT_INDEX/4) % 512 + k];
    end
  end else begin : g_ff_words
    assign halt_word = DUT.gen_dmem_ff.u_dmem.mem[(HALT_INDEX % DMEM_BYTES)/4];
    for (genvar k = 0; k < 6; k++) begin : g_rw
      assign report_w[k] = DUT.gen_dmem_ff.u_dmem.mem[(REPORT_INDEX % DMEM_BYTES)/4 + k];
    end
  end

  /* verilator lint_off UNUSEDSIGNAL */
  function automatic logic [31:0] report_word(int idx);
    report_word = report_w[idx[2:0]];
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  int cycles;
  localparam int MAX_CYCLES = MAX_CYC;

  // IPC tracking: retired_o here is an approximation (reg_we_wb, true
  // for most instruction types but not branches/stores/fence -- see
  // core_pipelined.sv's header), but the identical proxy tb_coremark.sv
  // uses for core.sv, so the cross-core comparison it supports is
  // apples to apples even if neither absolute count is architecturally
  // precise.
  longint retired_count;
  // Hazard-source breakdown: counting the RTL's own existing bubble
  // conditions directly (hierarchical refs, no RTL change), updated for
  // the branch-predictor + JAL-early-redirect architecture (no stall --
  // prediction and JAL's target both need no operand, see
  // core_pipelined.sv's header). bubble_cycles: the ID/EX register's
  // own bubble condition (flush||flush_d||predict_redirect_id_d).
  // jal_events: 1 bubble cycle each (JAL's target needs no operand and
  // is unconditionally taken, so it gets the same free early-ID
  // redirect a correctly-predicted branch does, at zero misprediction
  // risk). jalr_events: still 2 each (resolved in EX, same as a
  // mispredict). mispredict_events: 2 each (same flush/flush_d cost as
  // JALR, regardless of which direction was predicted).
  // predict_taken_correct_events: 1 each (the single wrong-path fetch
  // already in flight when a taken prediction redirects, even when
  // it's right -- see predict_redirect_id's own declaration in
  // core_pipelined.sv). predicted_bubble_cycles below is a sanity
  // check against these counts, not a derivation.
  longint bubble_cycles, mispredict_events, predict_taken_correct_events;
  longint jal_events, jalr_events;
  // load_use_stall_events: stage 3e's own hazard (counted separately
  // from bubble_cycles, which already includes it via DUT.load_use_stall
  // below -- this is just the breakdown).
  longint load_use_stall_events;
  // ras_predict_correct_events: a RAS-predicted `ret` that verified
  // correct in EX (1 bubble cycle, same as predict_taken_correct_events
  // for a branch) -- jalr_events minus this count is what still costs
  // 2 (unpredicted JALR, or a RAS misprediction).
  longint ras_predict_correct_events;
  longint jalr_ret_events, jal_call_events, jalr_call_events;
  /* verilator lint_off BLKSEQ */
  always @(posedge clk) if (rst_n && DUT.retired_o) retired_count++;
  always @(posedge clk) if (rst_n && (DUT.flush || DUT.flush_d || DUT.flush_d2 || DUT.predict_redirect_id_d || DUT.load_use_stall)) bubble_cycles++;
  always @(posedge clk) if (rst_n && DUT.load_use_stall) load_use_stall_events++;
  always @(posedge clk) if (rst_n && DUT.jal_ex) jal_events++;
  always @(posedge clk) if (rst_n && DUT.jalr_ex) jalr_events++;
  always @(posedge clk) if (rst_n && DUT.mispredict_ex) mispredict_events++;
  always @(posedge clk) if (rst_n && DUT.branch_ex && DUT.predict_taken_ex && !DUT.mispredict_ex) predict_taken_correct_events++;
  always @(posedge clk) if (rst_n && DUT.jalr_ex && DUT.ras_predict_ex && !DUT.ras_target_mismatch_ex) ras_predict_correct_events++;
  always @(posedge clk) if (rst_n && DUT.jalr_ex && DUT.rd_ex == 5'd0 && DUT.rs1_ex == 5'd1) jalr_ret_events++;
  always @(posedge clk) if (rst_n && DUT.jal_ex && DUT.rd_ex == 5'd1) jal_call_events++;
  always @(posedge clk) if (rst_n && DUT.jalr_ex && DUT.rd_ex == 5'd1) jalr_call_events++;
  /* verilator lint_on BLKSEQ */

  initial begin
    // CoreMark's initialized data is preloaded through DMEM_INIT_FILE --
    // the same path the FPGA image uses.

    rst_n = 0;
    @(posedge clk); #1;
    rst_n = 1;

    cycles = 0;
    while (halt_word !== HALT_MAGIC && cycles < MAX_CYCLES) begin
      @(posedge clk); #1;
      cycles++;
    end

    if (halt_word === HALT_MAGIC) begin
      automatic int iterations = report_word(4);
      automatic int err        = report_word(5);
      $display("CoreMark halted at cycle %0d", cycles);
      $display("  crc=0x%04h crclist=0x%04h crcmatrix=0x%04h crcstate=0x%04h",
                report_word(0), report_word(1), report_word(2), report_word(3));
      $display("  iterations=%0d err=%0d", iterations, err);
      // CoreMark's own err only covers the seed sets it recognizes: a wrong
      // load that corrupts the seeds gives an unknown configuration and
      // err = 0 with different CRCs (seen 2026-11-19). So the exact CRCs of
      // this build's one-iteration performance run are required too.
      if (err != 0) begin
        $display("%0d TEST(S) FAILED (CRC mismatch against known-good reference)", err);
      end else if (report_word(1) != 32'he714 || report_word(2) != 32'h1fd7 ||
                   report_word(3) != 32'h8e3a || iterations != 1) begin
        $display("1 TEST(S) FAILED (CRCs differ from the performance run's known values)");
      end else begin
        $display("ALL TESTS PASSED (CRCs match CoreMark's own known-good reference)");
      end
      $display("CoreMark/MHz = %0f", (iterations * 1_000_000.0) / cycles);
      $display("retired=%0d IPC=%0f", retired_count, real'(retired_count) / real'(cycles));
      $display("bubble_cycles=%0d (%0.1f%%)",
                bubble_cycles, 100.0*real'(bubble_cycles)/real'(cycles));
      $display("jal_events=%0d jalr_events=%0d (ras_correct=%0d) mispredict_events=%0d predict_taken_correct_events=%0d",
                jal_events, jalr_events, ras_predict_correct_events, mispredict_events, predict_taken_correct_events);
      // 3, not 2, for jalr-ras_correct/mispredict: these alone resolve
      // via the registered flush_d (not the ID-stage speculative
      // predict_redirect_id), which now costs 3 wrong-path
      // instructions instead of 2 -- see core_pipelined.sv's flush_d
      // declaration for why. jal/ras_correct/predict_taken_correct
      // all still cost 1: they resolve via predict_redirect_id, fully
      // unaffected by this change.
      $display("predicted_bubble_cycles=%0d (1*jal + 1*ras_correct + 3*(jalr-ras_correct) + 3*mispredict + 1*predict_taken_correct + 1*load_use_stall)",
                jal_events + ras_predict_correct_events + 3*(jalr_events - ras_predict_correct_events)
                + 3*mispredict_events + predict_taken_correct_events + load_use_stall_events);
      $display("load_use_stall_events=%0d (%0.2f%% of all cycles)",
                load_use_stall_events, 100.0*real'(load_use_stall_events)/real'(cycles));
      $display("RAS: jalr_ret_events=%0d/%0d (%0.1f%%) correctly predicted=%0d/%0d (%0.1f%%) jal_call_events=%0d jalr_call_events=%0d",
                jalr_ret_events, jalr_events, 100.0*real'(jalr_ret_events)/real'(jalr_events),
                ras_predict_correct_events, jalr_ret_events, 100.0*real'(ras_predict_correct_events)/real'(jalr_ret_events),
                jal_call_events, jalr_call_events);
    end else begin
      $display("TIMEOUT: CoreMark did not halt within %0d cycles", MAX_CYCLES);
      $display("1 TEST(S) FAILED");
    end

    $finish;
  end

endmodule
