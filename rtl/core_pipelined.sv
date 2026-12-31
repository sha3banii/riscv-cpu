`timescale 1ns / 1ps

// Five-stage pipelined RV32IM core: IF, ID, EX, MEM, WB.
//
// This top level wires the stages together and holds the three memories
// (instruction memory, register file, data memory), so testbenches can
// reach them as DUT.u_imem, DUT.u_regfile and DUT.gen_dmem_*.u_dmem:
//
//   cp_fetch    PC, next-PC selection, IF/ID PC        (IF)
//   u_imem      instruction memory; its registered read output is the
//               IF/ID instruction register, plus predecoded copies
//   cp_decode   decode, hazards, forwarding selects, ID/EX register (ID)
//   u_regfile   read in ID, written in WB
//   cp_ras      return-address stack: peeked in ID, updated from EX
//   cp_execute  forwarding, ALU, branch compare, AGU, redirect, EX/MEM (EX)
//   u_dmem      data memory: address/data registered at the EX/MEM edge
//   load_fmt +  MEM/WB register (MEM, below)
//
// Control flow:
//   * JALs, backward branches (static prediction) and `ret`s (return-
//     address stack) redirect fetch from ID, losing one cycle;
//   * a mispredicted branch or an unpredicted / mispredicted JALR
//     redirects from EX (flush), registered once before reaching the PC,
//     losing three cycles;
//   * a load's immediate consumer stalls one cycle (load_use_stall), or
//     two with LOAD_FMT_WB.
// Everything else forwards: EX/MEM and MEM/WB bypasses into EX, and a
// write-through bypass in the register file for WB.
//
// Misaligned accesses that cross a 4-byte word are not performed (see
// dmem.sv and CLAUDE.md's correctness gate); there are no traps or CSRs.
//
// Configuration (all functionally equivalent; verified against Sail):
//   FAST_ADDERS   Kogge-Stone adders (ASIC); 0 = plain `+` (FPGA carry
//                 chains)
//   DUP_CRITICAL  duplicated operand/select copies for the critical
//                 adders and the hazard compare (ASIC)
//   LUTRAM_RF     distributed-RAM register file (FPGA)
//   IMEM_REG_OUT  instruction BRAM output register, read a cycle early
//                 (FPGA)
//   LOAD_FMT_WB   (ASIC SRAM) register the data memory's raw word at the
//                 end of MEM and format loads in WB. The SRAM macro's data
//                 output is timed from the clock's falling edge, so with
//                 formatting in MEM, clock-to-out plus the format AND-OR
//                 had half a cycle and limited every corner (design-notes
//                 2026-11-19); here dout0 goes straight into a flop. Cost:
//                 a load's value exists only in WB, so its consumers stall
//                 one cycle longer (see cp_decode).
//   M_EXT         RV32M multiply (mul_unit, stages EX/MEM; its product
//                 replaces result_mem into MEM/WB, and an immediate
//                 consumer stalls one cycle). With LOAD_FMT_WB the final
//                 add moves to WB and the product is a late result like a
//                 load's (2 cycles). docs/m_extension_design.md.
//
// Design history (stages 1-3v, every measurement and rejected
// alternative): docs/design-notes.md and docs/core_pipelined_history.md.
module core_pipelined #(
    parameter INIT_FILE = "progs/basic_test.hex",
    parameter USE_SRAM_DMEM = 0,
    parameter int IMEM_DEPTH_WORDS = 256,
    parameter int DMEM_DEPTH_BYTES = 1024,
    parameter     DMEM_INIT_FILE = "",
    parameter bit FAST_ADDERS = 1'b1,
    parameter bit DUP_CRITICAL = 1'b1,
    parameter bit LUTRAM_RF = 1'b0,
    parameter bit IMEM_REG_OUT = 1'b0,
    parameter bit LOAD_FMT_WB = 1'b0,
    parameter bit M_EXT = 1'b1,
    // Loadable SRAM memories (ASIC chip): USE_SRAM_IMEM puts the
    // instruction memory in IMEM_BANKS 4KB SRAM macros (imem_pipelined's
    // USE_SRAM); USE_SRAM_DMEM the data memory in DMEM_BANKS of them
    // (dmem_banked; needs LOAD_FMT_WB). Both are written by the loader
    // ports below while the core is held in reset, and read back through
    // the m_* port on the management clock.
    parameter bit USE_SRAM_IMEM = 1'b0,
    parameter int IMEM_BANKS = 4,    // 16KB (Caravel: see docs/caravel_soc.md)
    parameter int DMEM_BANKS = 16,   // 64KB
    // The neural-network accelerator (nn_accel) on the data memory's port:
    // USE_SRAM_DMEM with 12 or 16 banks. WFI then sleeps while it works
    // (without it, WFI is a no-op). docs/nn_accel.md.
    parameter bit ACCEL = 1'b0,
    // Branch prediction at fetch (cp_bpred.sv). Off on the FPGA, where the PC
    // is the BRAM address path.
    parameter bit BPRED = USE_SRAM_IMEM
) (
    input logic clk_i,
    input logic rst_ni,
    output logic        retired_o,
    output logic [31:0] pc_o,
    // Loader (clk_i domain; only while rst_ni is low), into imem
    // (ld_imem_i) or dmem, at byte address ld_addr_i: ld_we_i writes
    // ld_data_i; ld_re_i reads, and the word is on ld_rdata_o two cycles
    // later (ld_imem_i held meanwhile). This is also how the management
    // core reads results: it stops the core first.
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic        ld_en_i,
    input  logic        ld_imem_i,
    input  logic        ld_we_i,
    input  logic        ld_re_i,
    input  logic [31:0] ld_addr_i,
    input  logic [31:0] ld_data_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0] ld_rdata_o,
    // Program finished: it stored the halt word to byte 0xFFF8 of the data
    // memory (0xC001C0DE: pass; 0xBAADC0DE: fail) -- the convention every
    // program here already uses for the testbenches, like riscv-tests'
    // tohost. Sticky until reset. For the chip wrapper (done flag, cycle
    // counter); timing-neutral: the compare runs on registered copies.
    output logic        halt_o,
    output logic        halt_fail_o,
    // Set, until reset, once a load or store has crossed a word boundary. The core does not
    // perform these (the load reads 0, the store does nothing) and has no exceptions.
    output logic        misalign_o
);

  localparam int IAW = 10 + ((IMEM_BANKS > 1) ? $clog2(IMEM_BANKS) : 0);
  // The program counter: the bits that address the 16KB memory of the chip.
  localparam int PC_W = USE_SRAM_IMEM ? IAW + 2 : 32;
  localparam int DAW = 10 + ((DMEM_BANKS > 1) ? $clog2(DMEM_BANKS) : 0);
  logic [63:0] dmem_port_rd;   // USE_SRAM_DMEM: the loader's and accelerator's reads
  /* verilator lint_off UNUSEDSIGNAL */
  /* verilator lint_off UNDRIVEN */
  logic        snp_v;          // ACCEL: the last word store, registered in the accelerator's port
  logic [15:0] snp_a;
  logic [31:0] snp_d;
  /* verilator lint_on UNDRIVEN */
  /* verilator lint_on UNUSEDSIGNAL */
  logic [31:0] dmem_word_wb;   // USE_SRAM_DMEM: the banks' WB-stage word

  // In the first cycle after reset, ID holds no valid instruction (the
  // instruction register has not loaded yet), so it must neither redirect
  // fetch nor enter EX.
  logic id_stale;
  always_ff @(posedge clk_i) id_stale <= !rst_ni;

  // ---- Fetch ----
  logic [31:0] pc, pc_d, pc_id, instr_id, ras_target_id;
  logic [9:0]  rs_hz_id;   // {rs2, rs1}: the load-use compare's own copy
  logic [3:0]  pd_id;      // predecode: {branch, any static prediction, ret, jal}
  logic        bp_hit, bp_hit_id, bp_dis_id;
  logic [31:0] bp_target;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] bp_pc_ahead;
  logic        bp_ahead, pc_we;
  /* verilator lint_on UNUSEDSIGNAL */
  logic        predict_redirect_id, predict_redirect_id_d;
  logic        flush, flush_d, flush_d2;
  logic [31:0] pc_redirect_target_d;
  /* verilator lint_off UNUSEDSIGNAL */   // read by the testbenches' statistics
  logic        load_use_stall;  // a load/multiply consumer waits
  /* verilator lint_on UNUSEDSIGNAL */
  logic        stall;           // freeze fetch/decode: load_use_stall, the divide hold or WFI
  logic        quiet;           // EX, MEM and WB hold bubbles (cp_decode)
  logic        acc_busy, asleep;  // ACCEL: WFI sleeps while the accelerator works

  logic [IMEM_BANKS-1:0] bank_base, bank_bp;
  logic                  bank_use;
  cp_fetch #(.PC_W(PC_W), .BPRED(BPRED), .NBANKS(IMEM_BANKS), .FAST_ADDERS(FAST_ADDERS)) u_fetch (
      .clk_i                  (clk_i),
      .rst_ni                 (rst_ni),
      .flush_d_i              (flush_d),
      .flush_d2_i             (flush_d2),
      .pc_redirect_target_d_i (pc_redirect_target_d),
      .predict_redirect_id_d_i(predict_redirect_id_d),
      .id_stale_i             (id_stale),
      .stall_i                (stall),
      .instr_id_i             (instr_id),
      .rs_hz_id_i             (rs_hz_id),
      .pd_id_i                (pd_id),
      .bp_hit_i               (bp_hit),
      .bp_pc_ahead_o          (bp_pc_ahead),
      .bp_ahead_o             (bp_ahead),
      .pc_we_o                (pc_we),
      .bp_target_i            (bp_target),
      .bp_hit_id_i            (bp_hit_id),
      .bp_dis_id_i            (bp_dis_id),
      .ras_target_id_i        (ras_target_id),
      .pc_o                   (pc),
      .pc_d_o                 (pc_d),
      .bank_base_o            (bank_base),
      .bank_bp_o              (bank_bp),
      .bank_use_o             (bank_use),
      .pc_id_o                (pc_id),
      .predict_redirect_id_o  (predict_redirect_id)
  );

  // hold_i: during a load-use stall the instruction register must keep
  // the stalled instruction (the PC is held too, but the register would
  // otherwise reload from it).
  imem_pipelined #(
      .INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS), .DUP_RS(DUP_CRITICAL),
      .REG_OUT(IMEM_REG_OUT), .USE_SRAM(USE_SRAM_IMEM), .NBANKS(IMEM_BANKS)
  ) u_imem (
      .clk_i      (clk_i),
      .hold_i     (stall),
      .sleep_i    (asleep),
      .addr_i     (pc),
      .addr_next_i(pc_d),
      .bank_base_i(bank_base),
      .bank_bp_i  (bank_bp),
      .bank_use_i (bank_use),
      .bank_hit_i (bp_hit),
      .instr_o    (instr_id),
      .rs_hz_o    (rs_hz_id),
      .pd_o       (pd_id),
      .ld_en_i    (ld_en_i),
      .ld_we_i    (ld_we_i && ld_imem_i),
      .ld_re_i    (ld_re_i && ld_imem_i),
      .ld_addr_i  (ld_addr_i[IAW+1:2]),
      .ld_data_i  (ld_data_i)
  );

  // ---- Decode ----
  logic [4:0]  rs1, rs2;
  logic [31:0] rdata1_id, rdata2_id;
  logic        fwd1_mem_id, fwd1_wbo_id, fwd2a_mem_id, fwd2a_wbo_id, fwd2_mem_id, fwd2_wbo_id;
  logic        reg_we_ex, mem_read_ex, mem_write_ex, jal_ex, jalr_ex, branch_ex, ras_predict_ex;
  logic        mul_ex, mul_a_signed_ex, mul_b_signed_ex, mul_hi_ex;
  logic        div_ex, div_signed_ex, div_rem_ex;
  logic        div_busy, div_done, div_mem;
  logic [31:0] div_result;
  logic [31:0] rdata1_ex, rdata2_ex, alu_b_base_ex, imm_ex, pc_ex, pc_plus_4_ex, ras_target_ex;
  logic [4:0]  rd_ex, rs1_ex;
  logic [11:0] alu_sel_ex;
  logic        alu_sub_ex;
  logic        fwd1_mem_ex, fwd1_wb_ex, fwd2_mem_ex, fwd2_wb_ex, fwd2a_mem_ex, fwd2a_wb_ex;
  logic        predict_taken_ex;
  logic [1:0]  mem_size_ex;
  logic        mem_load_unsigned_ex;
  logic        br_eq_ex, br_lt_ex, br_invert_ex;
  logic        reg_we_mem, reg_we_wb;
  logic [4:0]  rd_mem, rd_wb;
  logic [31:0] wdata_wb;   // register-file write value
  logic [31:0] fwd_wb;     // MEM/WB bypass value into EX (see the MEM/WB register)
  logic        mul_mem;        // a multiply is in MEM
  logic [31:0] mul_result_mem; // its product (a WB value with LOAD_FMT_WB)
  logic        ld_res_mem;

  cp_decode #(.PC_W(PC_W), .FAST_ADDERS(FAST_ADDERS), .LOAD_FMT_WB(LOAD_FMT_WB), .M_EXT(M_EXT), .WFI_EN(ACCEL)) u_decode (
      .clk_i                  (clk_i),
      .rst_ni                 (rst_ni),
      .instr_id_i             (instr_id),
      .pc_id_i                (pc_id),
      .rs_hz_id_i             (rs_hz_id),
      .ras_predict_id_i       (pd_id[1]),
      .ras_target_id_i        (ras_target_id),
      .rdata1_id_i            (rdata1_id),
      .rdata2_id_i            (rdata2_id),
      .reg_we_mem_i           (reg_we_mem),
      .rd_mem_i               (rd_mem),
      // A "late" result in MEM: a load, or with LOAD_FMT_WB a multiply too
      // (its final add is in WB), so the same two-cycle stall covers both.
      // An aligned word load (ld_hi_mem) is ready at the start of WB.
      .load_mem_i             ((!ld_res_mem && !ld_hi_mem) || (LOAD_FMT_WB && mul_mem)),
      .flush_i                (flush),
      .flush_d_i              (flush_d),
      .flush_d2_i             (flush_d2),
      .predict_redirect_id_d_i(predict_redirect_id_d),
      .id_stale_i             (id_stale),
      .bp_dis_id_i            (bp_dis_id),
      .div_busy_i             (div_busy),
      .div_done_i             (div_done),
      .acc_busy_i             (acc_busy),
      .sleep_o                (asleep),
      .quiet_o                (quiet),
      .rs1_o                  (rs1),
      .rs2_o                  (rs2),
      .load_use_stall_o       (load_use_stall),
      .stall_o                (stall),
      .fwd1_mem_id_o          (fwd1_mem_id),
      .fwd1_wbo_id_o          (fwd1_wbo_id),
      .fwd2a_mem_id_o         (fwd2a_mem_id),
      .fwd2a_wbo_id_o         (fwd2a_wbo_id),
      .fwd2_mem_id_o          (fwd2_mem_id),
      .fwd2_wbo_id_o          (fwd2_wbo_id),
      .reg_we_ex_o            (reg_we_ex),
      .mem_read_ex_o          (mem_read_ex),
      .mem_write_ex_o         (mem_write_ex),
      .jal_ex_o               (jal_ex),
      .jalr_ex_o              (jalr_ex),
      .branch_ex_o            (branch_ex),
      .ras_predict_ex_o       (ras_predict_ex),
      .mul_ex_o               (mul_ex),
      .rdata1_ex_o            (rdata1_ex),
      .rdata2_ex_o            (rdata2_ex),
      .alu_b_base_ex_o        (alu_b_base_ex),
      .imm_ex_o               (imm_ex),
      .pc_ex_o                (pc_ex),
      .pc_plus_4_ex_o         (pc_plus_4_ex),
      .rd_ex_o                (rd_ex),
      .rs1_ex_o               (rs1_ex),
      .alu_sel_ex_o           (alu_sel_ex),
      .alu_sub_ex_o           (alu_sub_ex),
      .fwd1_mem_ex_o          (fwd1_mem_ex),
      .fwd1_wb_ex_o           (fwd1_wb_ex),
      .fwd2_mem_ex_o          (fwd2_mem_ex),
      .fwd2_wb_ex_o           (fwd2_wb_ex),
      .fwd2a_mem_ex_o         (fwd2a_mem_ex),
      .fwd2a_wb_ex_o          (fwd2a_wb_ex),
      .predict_taken_ex_o     (predict_taken_ex),
      .ras_target_ex_o        (ras_target_ex),
      .mem_size_ex_o          (mem_size_ex),
      .mem_load_unsigned_ex_o (mem_load_unsigned_ex),
      .br_eq_ex_o             (br_eq_ex),
      .br_lt_ex_o             (br_lt_ex),
      .br_invert_ex_o         (br_invert_ex),
      .mul_a_signed_ex_o      (mul_a_signed_ex),
      .mul_b_signed_ex_o      (mul_b_signed_ex),
      .mul_hi_ex_o            (mul_hi_ex),
      .div_ex_o               (div_ex),
      .div_signed_ex_o        (div_signed_ex),
      .div_rem_ex_o           (div_rem_ex)
  );

  regfile_pipelined #(.BYPASS_EN(1'b1), .LUTRAM(LUTRAM_RF)) u_regfile (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .we_i    (reg_we_wb),
      .waddr_i (rd_wb),
      .wdata_i (wdata_wb),
      .raddr1_i(rs1),
      .raddr2_i(rs2),
      .rdata1_o(rdata1_id),
      .rdata2_o(rdata2_id)
  );

  /* verilator lint_off UNUSEDSIGNAL */   // observed by testbenches
  logic        mispredict_ex, ras_target_mismatch_ex;
  /* verilator lint_on UNUSEDSIGNAL */
  /* verilator lint_off UNUSEDSIGNAL */   // BPRED only
  logic [31:0] pc_plus_imm_ex;
  /* verilator lint_on UNUSEDSIGNAL */
  if (BPRED) begin : g_bpred
    logic [PC_W-1:0] target;
    cp_bpred #(.PC_W(PC_W)) u_bpred (
        .clk_i      (clk_i),
        .rst_ni     (rst_ni),
        .stall_i    (stall),
        .pc_ahead_i (bp_pc_ahead[PC_W-1:0]),
        .ahead_i    (bp_ahead),
        .pc_we_i    (pc_we),
        .hit_o      (bp_hit),
        .target_o   (target),
        .hit_id_o   (bp_hit_id),
        .dis_id_o   (bp_dis_id),
        .branch_ex_i(branch_ex),
        .jal_ex_i   (jal_ex),
        .mispredict_ex_i(mispredict_ex),
        .predict_ex_i(predict_taken_ex),
        .back_ex_i  (imm_ex[31]),
        .pc_ex_i    (pc_ex[PC_W-1:0]),
        .target_ex_i(pc_plus_imm_ex[PC_W-1:0])
    );
    assign bp_target = 32'(target);
  end else begin : g_no_bpred
    assign bp_hit    = 1'b0;
    assign bp_target = 32'b0;
    assign bp_hit_id = 1'b0;
    assign bp_dis_id = 1'b0;
  end

  cp_ras #(.DEPTH(4), .PC_W(PC_W)) u_ras (
      .clk_i         (clk_i),
      .jal_ex_i      (jal_ex),
      .jalr_ex_i     (jalr_ex),
      .rd_ex_i       (rd_ex),
      .rs1_ex_i      (rs1_ex),
      .pc_plus_4_ex_i(pc_plus_4_ex),
      .top_o         (ras_target_id)
  );

  // ---- Execute ----
  logic [31:0] agu_sum_ex, rdata2_ex_fwd, result_mem;
  logic        ld_hi_mem;
  logic [3:0]  ld_b0_mem, ld_sgn_b_mem;
  logic [2:0]  ld_b1_mem, ld_sgn_h_mem;

  cp_execute #(.FAST_ADDERS(FAST_ADDERS), .DUP_CRITICAL(DUP_CRITICAL), .M_EXT(M_EXT),
               .PC_W(PC_W), .MUL_LATE(LOAD_FMT_WB)) u_execute (
      .clk_i                   (clk_i),
      .quiet_i                 (quiet),
      .rst_ni                  (rst_ni),
      .reg_we_ex_i             (reg_we_ex),
      .mem_read_ex_i           (mem_read_ex),
      .jalr_ex_i               (jalr_ex),
      .branch_ex_i             (branch_ex),
      .ras_predict_ex_i        (ras_predict_ex),
      .rdata1_ex_i             (rdata1_ex),
      .rdata2_ex_i             (rdata2_ex),
      .alu_b_base_ex_i         (alu_b_base_ex),
      .imm_ex_i                (imm_ex),
      .pc_ex_i                 (pc_ex),
      .pc_plus_4_ex_i          (pc_plus_4_ex),
      .rd_ex_i                 (rd_ex),
      .alu_sel_ex_i            (alu_sel_ex),
      .alu_sub_ex_i            (alu_sub_ex),
      .fwd1_mem_ex_i           (fwd1_mem_ex),
      .fwd1_wb_ex_i            (fwd1_wb_ex),
      .fwd2_mem_ex_i           (fwd2_mem_ex),
      .fwd2_wb_ex_i            (fwd2_wb_ex),
      .fwd2a_mem_ex_i          (fwd2a_mem_ex),
      .fwd2a_wb_ex_i           (fwd2a_wb_ex),
      .predict_taken_ex_i      (predict_taken_ex),
      .ras_target_ex_i         (ras_target_ex),
      .mem_size_ex_i           (mem_size_ex),
      .mem_load_unsigned_ex_i  (mem_load_unsigned_ex),
      .br_eq_ex_i              (br_eq_ex),
      .br_lt_ex_i              (br_lt_ex),
      .br_invert_ex_i          (br_invert_ex),
      .mul_ex_i                (mul_ex),
      .mul_a_signed_ex_i       (mul_a_signed_ex),
      .mul_b_signed_ex_i       (mul_b_signed_ex),
      .mul_hi_ex_i             (mul_hi_ex),
      .div_ex_i                (div_ex),
      .div_signed_ex_i         (div_signed_ex),
      .div_rem_ex_i            (div_rem_ex),
      .fwd1_mem_id_i           (fwd1_mem_id),
      .fwd1_wbo_id_i           (fwd1_wbo_id),
      .fwd2a_mem_id_i          (fwd2a_mem_id),
      .fwd2a_wbo_id_i          (fwd2a_wbo_id),
      .fwd2_mem_id_i           (fwd2_mem_id),
      .fwd2_wbo_id_i           (fwd2_wbo_id),
      .wdata_wb_i              (fwd_wb),
      .predict_redirect_id_i   (predict_redirect_id),
      .agu_sum_ex_o            (agu_sum_ex),
      .rdata2_ex_fwd_o         (rdata2_ex_fwd),
      .mispredict_ex_o         (mispredict_ex),
      .ras_target_mismatch_ex_o(ras_target_mismatch_ex),
      .flush_o                 (flush),
      .flush_d_o               (flush_d),
      .flush_d2_o              (flush_d2),
      .pc_redirect_target_d_o  (pc_redirect_target_d),
      .predict_redirect_id_d_o (predict_redirect_id_d),
      .pc_plus_imm_ex_o        (pc_plus_imm_ex),
      .result_mem_o            (result_mem),
      .reg_we_mem_o            (reg_we_mem),
      .rd_mem_o                (rd_mem),
      .ld_res_mem_o            (ld_res_mem),
      .ld_b0_mem_o             (ld_b0_mem),
      .ld_b1_mem_o             (ld_b1_mem),
      .ld_hi_mem_o             (ld_hi_mem),
      .ld_sgn_b_mem_o          (ld_sgn_b_mem),
      .ld_sgn_h_mem_o          (ld_sgn_h_mem),
      .mul_mem_o               (mul_mem),
      .mul_result_mem_o        (mul_result_mem),
      .div_busy_o              (div_busy),
      .div_done_o              (div_done),
      .div_mem_o               (div_mem),
      .div_result_o            (div_result)
  );

  // ---- Memory ----
  // The data memory registers address, write data and size at the EX/MEM
  // edge itself, so it takes them straight from EX. Store data is the
  // forwarded rs2. Only the raw word is read; the core formats loads.
  /* verilator lint_off UNUSEDSIGNAL */   // unused with USE_SRAM_DMEM
  logic [31:0] dmem_word_mem;
  /* verilator lint_on UNUSEDSIGNAL */
`ifndef SYNTHESIS
  initial if (USE_SRAM_DMEM && !LOAD_FMT_WB)
    $fatal(1, "core_pipelined: USE_SRAM_DMEM needs LOAD_FMT_WB (the banks deliver the word in WB)");
`endif

  generate
    if (USE_SRAM_DMEM) begin : gen_dmem_sram
      // The banks register the raw word at the MEM/WB edge themselves:
      // dmem_word_wb is the WB-stage word (g_fmt_wb uses it directly).
      // Its loader port, shared with the accelerator if there is one.
      logic           p_en, p_we, p_re;
      logic [DAW-1:0] p_addr;
      logic [63:0]    p_data;
      logic [1:0]     p_half;
      logic           pb_v, pb_we;         // the accelerator's second access
      logic [1:0]     pb_half;
      logic [15:3]    pb_addr;
      logic [63:0]    pb_rdata_d, pb_rdata;
      if (ACCEL) begin : g_accel
        // Its own copy: its flops are clocked late, and the hold fix for them
        // would delay the core's reset too.
        logic rst_n_q;
        always_ff @(posedge clk_i) rst_n_q <= rst_ni;
        nn_accel_port #(.NBANKS(DMEM_BANKS)) u_accel_port (
            .clk_i     (clk_i),
            .rst_ni    (rst_n_q),
            .addr_i    (agu_sum_ex),
            .re_i      (mem_read_ex),
            .we_i      (mem_write_ex),
            .wdata_i   (rdata2_ex_fwd),
            .size_i    (mem_size_ex),
            .rdata_wb_i(dmem_port_rd),
            .ld_en_i   (ld_en_i),
            .ld_we_i   (ld_we_i && !ld_imem_i),
            .ld_re_i   (ld_re_i && !ld_imem_i),
            .ld_addr_i (ld_addr_i[15:2]),
            .ld_data_i (ld_data_i),
            .p_en_o    (p_en),
            .p_we_o    (p_we),
            .p_re_o    (p_re),
            .p_addr_o  (p_addr),
            .p_half_o  (p_half),
            .p_data_o  (p_data),
            .pb_v_o    (pb_v),
            .pb_we_o   (pb_we),
            .pb_half_o (pb_half),
            .pb_addr_o (pb_addr),
            .pb_rdata_d_i(pb_rdata_d),
            .pb_rdata_i(pb_rdata),
            .snp_v_o   (snp_v),
            .snp_a_o   (snp_a),
            .snp_d_o   (snp_d),
            .busy_o    (acc_busy)
        );
      end else begin : g_no_accel
        assign acc_busy = 1'b0;
        assign p_en   = ld_en_i;
        assign p_we   = ld_we_i && !ld_imem_i;
        assign p_re   = ld_re_i && !ld_imem_i;
        assign p_addr = ld_addr_i[DAW+1:2];
        assign p_half = 2'b0;
        assign p_data = {32'b0, ld_data_i};
        assign pb_v    = 1'b0;
        assign pb_we   = 1'b0;
        assign pb_half = 2'b0;
        assign pb_addr = '0;
      end
      dmem_banked #(.NBANKS(DMEM_BANKS), .INIT_FILE(DMEM_INIT_FILE), .WIDE(ACCEL)) u_dmem (
          .clk_i      (clk_i),
          .addr_i     (agu_sum_ex),
          .re_i       (mem_read_ex),
          .we_i       (mem_write_ex),
          .wdata_i    (rdata2_ex_fwd),
          .size_i     (mem_size_ex),
          .rdata_wb_o (dmem_word_wb),
          .ld_en_i    (p_en),
          .ld_we_i    (p_we),
          .ld_re_i    (p_re),
          .ld_addr_i  (p_addr),
          .ld_half_i  (p_half),
          .ld_data_i  (p_data),
          .ld_rdata_o (dmem_port_rd),
          .pb_v_i     (pb_v),
          .pb_we_i    (pb_we),
          .pb_half_i  (pb_half),
          .pb_addr_i  (pb_addr),
          .pb_rdata_d_o(pb_rdata_d),
          .pb_rdata_o (pb_rdata)
      );
      assign dmem_word_mem = 32'b0;   // no MEM-stage word (LOAD_FMT_WB only)
    end else begin : gen_dmem_ff
      assign acc_busy = 1'b0;
      assign dmem_word_wb = 32'b0;
      assign dmem_port_rd = 64'b0;
      dmem #(.DEPTH_BYTES(DMEM_DEPTH_BYTES), .INIT_FILE(DMEM_INIT_FILE)) u_dmem (
          .clk_i       (clk_i),
          .addr_i      (agu_sum_ex),
          .we_i        (mem_write_ex),
          .wdata_i     (rdata2_ex_fwd),
          .size_i      (mem_size_ex),
          /* verilator lint_off PINCONNECTEMPTY */
          .rdata_o     (),
          /* verilator lint_on PINCONNECTEMPTY */
          .rdata_word_o(dmem_word_mem)
      );
    end
  endgenerate

  // The instruction's final non-load value: a divide's result (the
  // divider's output register, injected at done -- see cp_decode's divide
  // hold), the product for a multiply (mul_unit's stage 2, late in MEM),
  // otherwise the EX result. Neither is ever forwarded from MEM -- for a
  // multiply cp_decode stalls its immediate consumer, for a divide the
  // hold keeps it in ID -- so result_mem itself stays the EX/MEM bypass
  // value.
  logic [31:0] result_late_mem;
  if (LOAD_FMT_WB) begin : g_mul_res_wb
    assign result_late_mem = div_mem ? div_result : result_mem;   // the product joins in WB instead
  end else begin : g_mul_res_mem
    assign result_late_mem = div_mem ? div_result : mul_mem ? mul_result_mem : result_mem;
  end

  // A real instruction (any control bit set) is in EX: bubbles still carry
  // their unused forwarding selects, which the assertions must ignore.
  /* verilator lint_off UNUSEDSIGNAL */
  logic ex_valid;
  /* verilator lint_on UNUSEDSIGNAL */
  assign ex_valid = reg_we_ex || mem_read_ex || mem_write_ex || jal_ex || jalr_ex || branch_ex || mul_ex || div_ex;

`ifndef SYNTHESIS
  // The invariant behind result_late_mem: a multiply's product is never
  // taken from the EX/MEM bypass.
  always @(posedge clk_i) begin
    if (rst_ni && ex_valid && reg_we_mem && mul_mem && (fwd1_mem_ex || fwd2_mem_ex || fwd2a_mem_ex))
      $error("core_pipelined: multiply forwarded from MEM (M_EXT stall invariant broken)");
    if (rst_ni && ex_valid && reg_we_mem && div_mem && (fwd1_mem_ex || fwd2_mem_ex || fwd2a_mem_ex))
      $error("core_pipelined: divide forwarded from MEM (divide hold invariant broken)");
    // The divide hold: while the divider works or presents its result, EX
    // holds only bubbles, and no second divide can start.
    if (rst_ni && (div_busy || div_done) && ex_valid)
      $error("core_pipelined: instruction in EX during a divide (divide hold broken)");
  end
`endif

  // MEM/WB register. reg_we_wb/rd_wb as always; the data half depends on
  // where loads are formatted (load_fmt: one flat AND-OR from the raw
  // word, or result for a non-load, under the selects decoded in EX).
  always_ff @(posedge clk_i) begin
    if (!rst_ni) reg_we_wb <= 1'b0;
    else         reg_we_wb <= reg_we_mem;
  end

  always_ff @(posedge clk_i) begin
    rd_wb <= rd_mem;
  end

  if (!LOAD_FMT_WB) begin : g_fmt_mem
    // Format in MEM and register the final value: the register-file write
    // and the MEM/WB bypass both read it off a flop. On the SRAM, dout0 is
    // timed from the falling edge, so this has half a cycle.
    logic [31:0] wdata_mem;
    load_fmt u_ld_fmt (
        .word_i    (dmem_word_mem),
        .res_i     (result_late_mem),
        .b0_lane_i (ld_b0_mem),
        .b1_lane_i (ld_b1_mem),
        .hi_word_i (ld_hi_mem),
        .sgn_b_i   (ld_sgn_b_mem),
        .sgn_h_i   (ld_sgn_h_mem),
        .sel_res_i (ld_res_mem),
        .data_o    (wdata_mem)
    );
    always_ff @(posedge clk_i) wdata_wb <= wdata_mem;
    assign fwd_wb = wdata_wb;
  end else begin : g_fmt_wb
    // Register the raw word (nothing between dout0 and this flop), the
    // non-load result and the selects; format in WB, which has a full
    // cycle before the register-file write. The MEM/WB bypass into EX uses
    // the registered non-load result, or for an aligned word load the raw
    // word: other loads are never forwarded from WB (cp_decode's stall holds
    // their consumers until the register file has the value).
    logic [31:0] word_wb, result_wb, res_fmt_wb;
    logic        ld_res_wb, ld_hi_wb, mul_wb;
    logic [3:0]  ld_b0_wb, ld_sgn_b_wb;
    logic [2:0]  ld_b1_wb, ld_sgn_h_wb;
    if (USE_SRAM_DMEM) begin : g_word_banks
      assign word_wb = dmem_word_wb;
    end else begin : g_word_reg
      always_ff @(posedge clk_i) word_wb <= dmem_word_mem;
    end
    nn_regw #(.W(49)) u_wb (.clk_i(clk_i), .en_i(!quiet),
        .d_i({result_late_mem, mul_mem, ld_res_mem, ld_b0_mem, ld_b1_mem, ld_hi_mem, ld_sgn_b_mem, ld_sgn_h_mem}),
        .q_o({result_wb, mul_wb, ld_res_wb, ld_b0_wb, ld_b1_wb, ld_hi_wb, ld_sgn_b_wb, ld_sgn_h_wb}));
    load_fmt u_ld_fmt (
        .word_i    (word_wb),
        .res_i     (res_fmt_wb),
        .b0_lane_i (ld_b0_wb),
        .b1_lane_i (ld_b1_wb),
        .hi_word_i (ld_hi_wb),
        .sgn_b_i   (ld_sgn_b_wb),
        .sgn_h_i   (ld_sgn_h_wb),
        .sel_res_i (ld_res_wb),
        .data_o    (wdata_wb)
    );
    // A multiply's product arrives here from mul_unit's WB stage (the
    // final add): it takes the non-load input of the formatter.
    assign res_fmt_wb = mul_wb ? mul_result_mem : result_wb;
    // One copy of the select per byte: it settles late and is on the way to the
    // data memory's address.
    for (genvar y = 0; y < 4; y++) begin : g_sel
      logic hi;
      keep_reg #(.W(1), .COPY(60 + y)) u_hi (.clk_i(clk_i), .en_i(1'b1), .d_i(ld_hi_mem), .q_o(hi));
      assign fwd_wb[8*y +: 8] = hi ? word_wb[8*y +: 8] : result_wb[8*y +: 8];
    end

`ifndef SYNTHESIS
    // The invariant that makes fwd_wb = result_wb correct (ex_valid: a
    // real instruction is in EX, see above).
    always @(posedge clk_i) begin
      if (rst_ni && ex_valid && reg_we_wb && ((!ld_res_wb && !ld_hi_wb) || mul_wb) && (fwd1_wb_ex || fwd2_wb_ex || fwd2a_wb_ex))
        $error("core_pipelined: load or multiply forwarded from WB (LOAD_FMT_WB invariant broken)");
    end
`endif
  end

  // ---- Writeback ----
  // The register file writes wdata_wb to rd_wb when reg_we_wb is set.
  // Loader read data: the memories' registered read (two cycles after
  // ld_re_i), which is the fetched instruction / WB-stage word.
  // One of the two halves is 0 (sram_banks).
  assign ld_rdata_o = ld_imem_i ? instr_id : dmem_port_rd[63:32] | dmem_port_rd[31:0];

  assign retired_o = reg_we_wb;
  assign pc_o      = pc;

  // Misaligned accesses that cross a word (see the misalign_o port), as deep as the halt detector, so
  // the flag of an access before the halt word is never later than halt_o.
  logic mis_q;
  always_ff @(posedge clk_i) begin
    mis_q <= rst_ni && (mem_read_ex || mem_write_ex) &&
             ((mem_size_ex == 2'b10 && agu_sum_ex[1:0] != 2'd0) || (mem_size_ex == 2'b01 && agu_sum_ex[1:0] == 2'd3));
    if (!rst_ni)    misalign_o <= 1'b0;
    else if (mis_q) misalign_o <= 1'b1;
  end
`ifndef SYNTHESIS
  // A program that does it is wrong: stop. +ALLOW_CROSSING for the tests that do it on purpose.
  logic allow_crossing;
  initial allow_crossing = $test$plusargs("ALLOW_CROSSING") != 0;
  always @(posedge clk_i)
    if (rst_ni && mis_q && !allow_crossing)
      $error("core_pipelined: load or store across a word boundary, a few instructions before PC %h", pc);
`endif

  // Halt detector (see the halt_o port): the EX store is registered, then
  // compared, then the flags set -- two cycles after the store leaves EX.
  // The accelerator's port has that register already (its doorbell is a store too).
  logic        hst_q;
  logic [31:0] hdata_q;
  if (USE_SRAM_DMEM && ACCEL) begin : g_halt_snp
    assign hst_q   = snp_v && snp_a == 16'hFFF8;
    assign hdata_q = snp_d;
  end else begin : g_halt
    always_ff @(posedge clk_i) begin
      hst_q   <= mem_write_ex && mem_size_ex == 2'b10 && agu_sum_ex[15:0] == 16'hFFF8;
      hdata_q <= rdata2_ex_fwd;
    end
  end
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      halt_o      <= 1'b0;
      halt_fail_o <= 1'b0;
    end else if (hst_q) begin
      if (hdata_q == 32'hC001C0DE) halt_o <= 1'b1;
      if (hdata_q == 32'hBAADC0DE) begin halt_o <= 1'b1; halt_fail_o <= 1'b1; end
    end
  end

endmodule
