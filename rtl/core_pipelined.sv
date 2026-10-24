`timescale 1ns / 1ps

// Stage 3c of this project's pipelining work: branch/call/return
// prediction, replacing stage 3b/round-2's early-ID-resolution
// entirely. Full history in docs/design-notes.md's 2026-10-22
// entries, condensed here: round 1/2 trimmed early-ID-resolution's own
// critical path twice (real Fmax wins, +34%/+3.0%); a third attempt
// moved branch resolution to EX wholesale and was tested, measured,
// and reverted (worse on both Fmax AND cycle count); a dynamic 2-bit
// branch predictor was tested in two variants and also reverted
// (worse than static, for a real, cost-structure reason -- see
// design-notes). None of those addressed the actual measured cost:
// with every branch resolving blind, every taken branch paid a bubble
// and any branch whose operand was still in EX paid a stall,
// regardless of how predictable it actually was -- 26.6% of CoreMark's
// cycles were pure pipeline overhead, for the same instruction mix
// core.sv itself executes in 93.1% of its own cycles.
//
// Three independent prediction mechanisms, each validated by real
// measurement BEFORE being built, not assumed correct in advance:
//
// 1. Branches: a static "backward (negative offset) predicts taken,
//    forward predicts not-taken" heuristic, using instr_id[31] (the
//    B-type immediate's own sign bit) straight off decode -- no
//    operand, no forwarding, no ALU. Measured 75.0% accuracy on real
//    CoreMark branches (loop back-edges dominate and are backward).
//
// 2. JAL: unconditionally taken with a target (pc+imm) that needs no
//    operand at all, so it gets the identical early-ID redirect at
//    zero misprediction risk -- there's nothing to get wrong.
//
// 3. JALR: a return-address stack (RAS, ID stage below) predicts the
//    standard `ret` idiom (jalr x0,0(x1)) specifically. Measured
//    96.4% of CoreMark's real JALR events are exactly this pattern,
//    with call/return counts nearly balanced (no runaway recursion);
//    the RAS itself got 11,455/11,456 (near 100%) of those right in
//    practice. Any other JALR (a computed jump, e.g. a switch table)
//    still resolves fully in EX, same 3-cycle cost as a genuine
//    misprediction (see stage 3d below for why 3, not 2).
//
// Common structure: a prediction decides what to fetch immediately on
// decode (predict_redirect_id, ID stage below) -- no operand needed
// for any of the three, so no stall anywhere. The redirecting
// instruction still flows through to EX like any other (branch_ex/
// predict_taken_ex or ras_predict_ex/ras_target_ex carried via the
// ID/EX register), where branches and RAS-predicted JALRs are VERIFIED
// using the already-proven EX-stage forwarding and the same main ALU
// every other EX-stage consumer uses (mispredict_ex / ras_target_mismatch_ex)
// -- feeding the existing flush/flush_d/flush_d2 redirect mechanism
// (stage 3d below), paid only on an actual misprediction instead of
// unconditionally. JAL alone needs no verification at all, since
// there's nothing to verify. Correctly predicted/JAL/RAS-correct
// redirects cost exactly one bubble cycle (the inherent wrong-path
// fetch already in flight when any early redirect fires -- see
// predict_redirect_id's own declaration); a genuine misprediction (or
// an unpredicted JALR) costs three -- see stage 3d.
//
// Stage 3d (2026-10-23, same session as 3a-3c): registered the
// EX-resolved redirect itself (flush_d/pc_redirect_target_d, not the
// raw combinational flush/pc_redirect_target_ex) before pc_next ever
// sees it -- a real Fmax fix, found via a 200MHz critical-path sweep
// (this project's biggest single Fmax win: WNS -5.289ns -> -3.655ns,
// Fmax ~65.4MHz -> ~73.2MHz on the Arty A7, NOW ABOVE round 2's own
// 71.5MHz baseline even after this whole branch-prediction project's
// net IPC cost). flush depends on alu_result_ex, which can carry a
// load's forwarded value through the main ALU; feeding the PC
// register's own D-pin combinationally, same cycle, was the dominant
// remaining bottleneck once the ID/EX register's own data-field CE
// gating (a separate fix, same sweep) was resolved. The ID/EX bubble
// deliberately still uses the IMMEDIATE, unregistered flush (not
// flush_d) -- delaying the redirect but not the bubble that catches
// its first wrong-path instruction extends the wrong-path window from
// two instructions to three, confirmed by tracing cycle-by-cycle, not
// assumed, after an earlier (two-term) version of this fix let a real
// wrong-path register write through unsquashed (caught by
// tb_core_pipelined_stage2's own "must be skipped" checks failing
// after a taken branch, JAL, and JALR alike).
//
// The ID-stage speculative-fetch redirect is gated by
// !(flush||flush_d||flush_d2||predict_redirect_id_d) -- the exact same
// wrong-path-hijack bug class 2026-10-18's flush_id_d/CoreMark
// mergesort bug taught this project to always check for: without this
// gate, a wrong-path instruction already being squashed by an older
// redirect would still independently evaluate its own (irrelevant)
// prediction and hijack pc_next on the very next cycle. A second real
// bug, also found via riscv-arch-test hanging (not assumed away): the
// predicted-not-taken case was once wrongly special-cased to pc_id+4,
// which equals the CURRENT pc under normal operation (pc_id lags pc by
// exactly one stage) -- silently freezing fetch. Fixed by not
// special-casing it at all; plain pc+4 already does the right thing.
//
// Same core.sv is untouched and still the default everywhere else --
// this is a new, separate module so nothing already passing is at risk.
module core_pipelined #(
    parameter INIT_FILE = "progs/basic_test.hex",
    // 0 (default): dmem.sv, the flip-flop array -- simulation and
    // FPGA. 1: dmem_sram.sv, the real sky130 SRAM macro -- the ASIC
    // target. Same external timing contract either way (confirmed by
    // core.sv's own tb_core_loadstore_sram.sv: both settle exactly one
    // cycle after the address is presented), so this pipeline's MEM
    // stage -- already built around dmem.sv's one-cycle latency --
    // needs no changes at all to use dmem_sram.sv instead; this
    // parameter is purely a choice of which memory to instantiate.
    parameter USE_SRAM_DMEM = 0,
    parameter int IMEM_DEPTH_WORDS = 256,
    // Only used with USE_SRAM_DMEM=0 -- dmem_sram.sv has no depth
    // parameter at all; its capacity is fixed by the real macro.
    parameter int DMEM_DEPTH_BYTES = 1024
) (
    input logic clk_i,
    input logic rst_ni,
    // Debug-only, mirroring core.sv's own retired_o/pc_o (added there
    // for the same reason -- see fpga_top.sv's header): not part of
    // this core's real architectural interface, just enough
    // observable effect to keep a synthesis top level from proving
    // this core's logic has no effect and deleting it. retired_o is
    // an approximation, not a precise architectural count -- there's
    // no per-stage valid bit in this design, so reg_we_wb (true for
    // most instruction types, but not branches/stores/fence) is the
    // simplest available proxy for "something happened," same spirit
    // as core.sv's own debug port, not a metric to report numbers from.
    output logic        retired_o,
    output logic [31:0] pc_o
);

  // Flush/redirect signals -- declared here so pc_next (right below)
  // can use them; actually computed further down once the signals
  // they depend on exist. SystemVerilog doesn't require declaration-
  // before-use within a module, but a human reader does, hence this
  // note. flush/pc_redirect_target_ex: JAL/JALR and mispredicted
  // branches, all resolved/verified in EX -- see header. flush itself
  // (combinational, depends on alu_result_ex -- a load's forwarded
  // value can reach it through the main ALU) is still what the ID/EX
  // bubble uses FIRST (it has to: it's the only signal available the
  // very cycle the wrong-path successor needs catching -- see
  // flush_d's own declaration below for the full 3-cycle bubble
  // window this now needs). pc_next, however, does NOT use flush or
  // pc_redirect_target_ex directly any more -- see flush_d's own
  // declaration for why: that combinational chain reaching the PC
  // register's own D-pin in the same cycle was a real Fmax bottleneck
  // (found via a 200MHz critical-path sweep).
  logic        flush;
  logic [31:0] pc_redirect_target_ex;
  // flush_d/flush_d2: registered copies of flush, one and two cycles
  // later respectively (pc_redirect_target_d, declared with flush_d's
  // own register, is pc_redirect_target_ex's matching one-cycle-later
  // copy). pc_next uses ONLY flush_d/pc_redirect_target_d -- never the
  // raw combinational flush -- breaking the chain from alu_result_ex
  // through to the PC register's own D-pin within a single cycle, at
  // the cost of one extra cycle of misprediction penalty.
  //
  // The ID/EX bubble, in contrast, uses all three (flush||flush_d||
  // flush_d2) -- found necessary by tracing cycle-by-cycle, not
  // assumed: delaying the REDIRECT by one cycle (pc_next now reacting
  // to flush_d, one cycle after flush itself fires) means a THIRD
  // wrong-path instruction gets fetched before the corrected PC value
  // ever reaches memory -- not two, the count stage 2/3a always used
  // for an EX-resolved redirect. The bubble must still catch the
  // FIRST wrong-path instruction using the immediate, undelayed flush
  // (it's already in ID the very cycle flush fires, one cycle before
  // flush_d would even exist) -- confirmed by a real, reproduced bug:
  // using only flush_d/flush_d2 for the bubble (an earlier version of
  // this fix) let that first wrong-path instruction's real register
  // write through unsquashed, caught by tb_core_pipelined_stage2's own
  // "must be skipped, stays 0" checks failing after a taken branch,
  // JAL, and JALR alike.
  logic        flush_d;
  logic        flush_d2;
  logic [31:0] pc_redirect_target_d;
  // predict_redirect_id (ID-stage speculative redirect for JAL/
  // predicted-taken-branch/RAS-predicted-JALR, declared below) is
  // UNCHANGED and still fully combinational -- none of those three
  // ever depend on alu_result_ex at all, so they never had this
  // problem; predict_redirect_id_d's own one-wrong-path-instruction
  // window is correspondingly unchanged too.
  logic        predict_redirect_id_d;
  // predict_taken_id: computed in the ID stage below (from branch_id/
  // imm_id, straight off decode -- no operand needed), used here in
  // pc_next. Declared early for a human reader; SystemVerilog itself
  // doesn't require it.
  logic        predict_taken_id;
  // predict_redirect_id: true exactly when pc_next below redirects
  // early, in ID, to a predicted target -- a predicted-taken branch or
  // a RAS-predicted `ret` (both may be wrong; verified in EX, see
  // mispredict_ex/ras_target_mismatch_ex) or a JAL (always taken, target
  // needs no operand, so always right -- added once the branch
  // predictor's own bubble mechanism was already proven safe for this
  // exact "early redirect, one cycle before verification" shape; JAL
  // just never needs the verification step a branch or RAS prediction
  // does). predict_redirect_id_d (declared with flush_d, registered
  // one cycle later) is needed for a real reason found by testing, not
  // assumed: even a CORRECTLY predicted taken branch (and, by the same
  // logic, JAL) has exactly one wrong-path instruction already in
  // flight -- whatever pc+4 fetched the same cycle the redirecting
  // instruction was still being decoded, before the redirect could
  // take effect the following cycle. Unlike a misprediction (caught by
  // flush/flush_d), nothing was squashing this one, and it would
  // silently flow through to execution -- confirmed by riscv-arch-test
  // hanging: a loop's own counter-decrement got overwritten by its
  // branch's wrong-path fall-through instruction, which happened to
  // also write the same register, so the loop never terminated.
  logic        predict_redirect_id;
  // ras_predict_id/ras_target_id: declared here, computed in the ID
  // stage below (need jalr_id/rd_id/rs1 from the decoder, and the RAS
  // array itself) -- see the RAS's own declaration there for the
  // real, measured opportunity this is based on (96.4% of CoreMark's
  // real JALR events are the standard `ret` idiom).
  logic        ras_predict_id;
  logic [31:0] ras_target_id;

  // ======================== IF stage ========================
  logic [31:0] pc, pc_next;
  logic [31:0] instr_id;  // imem_pipelined's own registered output IS
                           // the IF/ID boundary's instruction latch --
                           // no separate register needed for this one.

  d_ff #(.WIDTH(32)) u_pc (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .we_i   (1'b1),
      .d_i    (pc_next),
      .q_o    (pc)
  );

  // Priority: flush_d (JALR/mispredicted branch -- registered one
  // cycle after flush is computed in EX, see flush_d's own declaration
  // for why -- but still older in program order than anything ID
  // currently holds) over the ID-stage speculative-fetch redirect over
  // plain pc+4. The speculative redirect (predict_redirect_id,
  // declared above) is gated by !(flush_d||flush_d2||
  // predict_redirect_id_d) -- deliberately NOT the raw, combinational
  // flush (unlike an earlier version of this gate): flush_d already
  // has top priority in this very ternary, so gating against the
  // immediate flush here would only matter for the one cycle where
  // flush=1 but flush_d=0 (before the real redirect has registered) --
  // and that cycle is provably safe to leave ungated, because the
  // ID/EX bubble below squashes whatever ends up in ID purely by
  // TIMING (flush||flush_d||flush_d2, computed straight from the
  // ORIGINAL flush, never from what pc_next did in response), not by
  // checking where it was fetched from. If a wrong-path instruction's
  // own prediction hijacks pc_next during that one ungated cycle, the
  // instruction it fetches is still provably wrong-path (fetched while
  // an older redirect is still pending) and still gets squashed on
  // schedule -- removing this gate from the raw flush was the last
  // piece of the same Fmax fix flush_d's own declaration describes:
  // without it, predict_redirect_id (feeding pc_next directly) still
  // combinationally depended on alu_result_ex via flush, undoing the
  // whole point of registering the redirect in the first place. Only a
  // predicted-TAKEN branch needs a special-cased redirect here --
  // predicted-not-taken is already exactly what plain pc+4 produces
  // (pc_id+4 would equal pc itself under normal operation, since pc_id
  // lags pc by exactly one stage -- using it here would silently
  // freeze fetch instead of advancing it, a real bug found via
  // riscv-arch-test hanging on every branch test before this fix). JAL
  // is unconditional -- jal_id alone, no prediction to check. A
  // RAS-predicted `ret` (ras_predict_id) targets ras_target_id (the
  // stack's own peeked value) instead of pc_id+imm_id -- a JALR's
  // target isn't pc-relative, so it can't reuse that formula.
  assign predict_redirect_id = (jal_id || (branch_id && predict_taken_id) || ras_predict_id) && !(flush_d || flush_d2 || predict_redirect_id_d);
  assign pc_next = flush_d ? pc_redirect_target_d :
                    predict_redirect_id ? (ras_predict_id ? ras_target_id : pc_id + imm_id) :
                    pc + 32'd4;

  // No stall anymore -- prediction needs no operand, so fetch always
  // advances (see header: this is the change that eliminates
  // stall_branch_on_ex_producer's entire cycle cost, not just its own
  // critical path).
  imem_pipelined #(.INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS)) u_imem (
      .clk_i  (clk_i),
      .hold_i (1'b0),
      .addr_i (pc),
      .instr_o(instr_id)
  );

  // IF/ID register: just the PC value paired with instr_id above.
  logic [31:0] pc_id;
  always_ff @(posedge clk_i) begin
    if (!rst_ni) pc_id <= 32'b0;
    else pc_id <= pc;
  end

  // ======================== ID stage ========================
  logic [4:0]  rs1, rs2, rd_id;
  logic [31:0] imm_id;
  logic        reg_we_id;
  logic        alu_src_b_id;
  logic [3:0]  alu_op_id;
  logic        branch_id;
  logic        branch_taken_on_zero_id;
  logic        jal_id;
  logic        jalr_id;
  logic        lui_id;
  logic        auipc_id;
  logic        mem_read_id;
  logic        mem_write_id;
  logic [1:0]  mem_size_id;
  logic        mem_load_unsigned_id;

  decoder u_decoder (
      .instr_i                (instr_id),
      .rs1_o                  (rs1),
      .rs2_o                  (rs2),
      .rd_o                   (rd_id),
      .imm_o                  (imm_id),
      .reg_we_o               (reg_we_id),
      .alu_src_b_o            (alu_src_b_id),
      .alu_op_o               (alu_op_id),
      .branch_o               (branch_id),
      .branch_taken_on_zero_o (branch_taken_on_zero_id),
      .jal_o                  (jal_id),
      .jalr_o                 (jalr_id),
      .lui_o                  (lui_id),
      .auipc_o                (auipc_id),
      .mem_read_o             (mem_read_id),
      .mem_write_o            (mem_write_id),
      .mem_size_o             (mem_size_id),
      .mem_load_unsigned_o    (mem_load_unsigned_id)
  );

  // Return-address stack (RAS): an 8-entry x 32-bit array, predicting
  // JALR's target for the standard `ret` idiom (jalr x0,0(x1), i.e.
  // rd=x0 rs1=x1 per the RISC-V spec's own link-register convention).
  // Measured BEFORE committing to this (tb_coremark_pipelined.sv's own
  // instrumentation, same discipline as the branch predictor): 96.4%
  // of CoreMark's real JALR events are exactly this pattern, and
  // call/return counts nearly balance (11,458 calls vs 11,456
  // returns), meaning no runaway recursion that would overflow 8
  // entries in practice. JALR otherwise still resolves fully in EX
  // (unconditional flush, 3-cycle cost -- see stage 3d in this
  // module's header for why 3) -- only the `ret` pattern gets
  // speculative, verified prediction, the same structure as a branch's
  // own predict/verify split.
  //
  // Push (a call: JAL or JALR with rd=x1) and pop (the real pop,
  // confirming a predicted return actually happened) both gated by
  // EX-stage signals (jal_ex/jalr_ex/rd_ex/rs1_ex, declared below --
  // forward reference, see this module's own established convention)
  // rather than ID-stage ones: those are already proven bubble-safe
  // (forced to 0 on a wrong-path squash, same as branch_ex), so the
  // stack's own contents can never be corrupted by a wrong-path call
  // or return -- see the EX-stage always_ff (below) for the actual
  // push/pop logic. The ID-stage peek (ras_target_id) below is read
  // well after the matching call's own push has long since landed (an
  // entire function body separates them in practice), so there's no
  // real read-after-write hazard to handle, and no reset is needed --
  // like the earlier branch predictor, this is purely a performance
  // hint (misprediction recovery via flush/flush_d/predict_redirect_id_d
  // handles correctness regardless of prediction quality, including a
  // cold-start or underflowed peek).
  localparam int RAS_DEPTH = 8;
  localparam int RAS_IDX_BITS = $clog2(RAS_DEPTH);
  logic [31:0] ras [0:RAS_DEPTH-1];
  logic [RAS_IDX_BITS-1:0] ras_sp;
  initial begin
    ras_sp = '0;
    for (int i = 0; i < RAS_DEPTH; i++) ras[i] = 32'b0;
  end
  assign ras_predict_id = jalr_id && rd_id == 5'd0 && rs1 == 5'd1;
  assign ras_target_id = ras[ras_sp - 1'b1];

  logic [31:0] rdata1_id, rdata2_id;
  logic [31:0] wdata_wb;     // from WB stage, defined far below
  logic        reg_we_wb;
  logic [4:0]  rd_wb;

  // BYPASS_EN=1: safe now and genuinely needed, not just safe. Found
  // the hard way, running real riscv-arch-test ELFs: when a producer's
  // WB lands in the EXACT SAME cycle as a different, later
  // instruction's ID-stage read (the "3 instructions apart" case --
  // whether genuinely 3 static instructions apart, or effectively that
  // close because a redirect collapsed the distance, as happened here
  // with an AUIPC+JALR far-call idiom immediately followed by a `ret`),
  // neither the plain regfile read (misses without this bypass) nor
  // this module's own EX-stage forwarding path catches it -- by the
  // time the consumer reaches EX, the producer has already fully
  // drained past WB with nothing left to forward from.
  // wdata_i here is wdata_wb, a combinational function of MEM/WB-stage
  // REGISTERED values -- not a live same-cycle signal looping back
  // through this regfile's own outputs -- so this is exactly the safe
  // case regfile.sv's own header describes ("once writeback is a
  // latched pipeline register"), not the single-cycle core's unsafe one.
  regfile #(.BYPASS_EN(1'b1)) u_regfile (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .we_i     (reg_we_wb),
      .waddr_i  (rd_wb),
      .wdata_i  (wdata_wb),
      .raddr1_i (rs1),
      .rdata1_o (rdata1_id),
      .raddr2_i (rs2),
      .rdata2_o (rdata2_id)
  );

  logic [31:0] pc_plus_4_id;
  assign pc_plus_4_id = pc_id + 32'd4;

  // Static branch predictor: backward (negative B-type offset, imm_id's
  // own sign bit) predicts taken, forward predicts not-taken -- see
  // header for the real, measured 75.0% accuracy on CoreMark this is
  // based on. No operand, no forwarding, no ALU needed -- straight off
  // decode, which is the whole point (nothing here can stall).
  assign predict_taken_id = branch_id && imm_id[31];

  // ID/EX register: everything EX/MEM/WB will need, carried forward.
  // rs1_ex/rs2_ex (the raw register INDICES, not values) are new this
  // stage -- needed to check EX's own hazard sources (MEM/WB) against,
  // same role rs1/rs2 played for stall_data_hazard in stage 2, just one
  // stage later now that EX is where forwarding actually happens.
  logic [31:0] rdata1_ex, rdata2_ex, imm_ex, pc_ex, pc_plus_4_ex;
  logic [4:0]  rd_ex, rs1_ex, rs2_ex;
  logic        reg_we_ex;
  logic        alu_src_b_ex;
  logic [3:0]  alu_op_ex;
  logic        jal_ex, jalr_ex, lui_ex, auipc_ex;
  logic        branch_ex, branch_taken_on_zero_ex, predict_taken_ex;
  logic        ras_predict_ex;
  logic [31:0] ras_target_ex;
  logic        mem_read_ex, mem_write_ex;
  logic [1:0]  mem_size_ex;
  logic        mem_load_unsigned_ex;

  // Bubble (force a NOP's control signals) on reset, or on
  // flush||flush_d||flush_d2 -- all three, not two: see flush_d's own
  // declaration (near pc_next) for why delaying the actual PC redirect
  // by one cycle (a real Fmax fix) means a THIRD wrong-path
  // instruction now needs catching, and why the bubble uses the
  // IMMEDIATE flush (not a delayed copy) to catch the first one --
  // or on predict_redirect_id_d (one-cycle-delayed copy of the
  // ID-stage speculative redirect; squashes the single wrong-path
  // instruction already in flight when a branch redirects on a
  // prediction, correct or not -- see predict_redirect_id's own
  // declaration near pc_next for the real bug this fixes, a separate
  // one from flush_d2's). No data-hazard condition -- forwarding
  // replaces it entirely (stage 3a), now covering branch verification
  // too since it happens in EX like everything else. branch_ex/
  // ras_predict_ex are included in the bubble's forced-0
  // list so a bubbled branch or RAS-predicted JALR can never
  // spuriously mis-verify.
  //
  // ONLY control signals live in this bubble-gated block. Found via a
  // 200MHz critical-path sweep: EVERY data-only field below used to
  // share this exact same block (and so this exact same flush-derived
  // clock-enable) purely because it sat in the same if/else as these
  // control signals -- giving ~20 registers (rdata1_ex, rdata2_ex,
  // pc_ex, imm_ex, alu_op_ex, ras_target_ex, mem_size_ex, ...) a CE pin
  // that depended on flush's own long combinational chain (load value
  // -> forwarding -> ALU -> comparison), even though none of them
  // needed gating at all. Split into its own always_ff below (always
  // captured, no CE), verified safe by checking every real consumer:
  // every one of these data fields is read downstream only through
  // logic already gated by one of THIS block's own control signals
  // (reg_we_ex, mem_read_ex, mem_write_ex, jal_ex, jalr_ex, branch_ex)
  // -- a bubbled instruction's "wrong" rdata1_ex/imm_ex/etc (now
  // whatever a wrong-path instruction's own decode produced, not
  // frozen) never reaches any visible architectural state regardless
  // of its value, the same reasoning that already justifies dmem's
  // own address input or the EX-stage ALU being "live" every cycle
  // without separately gating their own inputs.
  always_ff @(posedge clk_i) begin
    if (!rst_ni || flush || flush_d || flush_d2 || predict_redirect_id_d) begin
      reg_we_ex   <= 1'b0;
      mem_write_ex <= 1'b0;
      jal_ex      <= 1'b0;
      jalr_ex     <= 1'b0;
      lui_ex      <= 1'b0;
      auipc_ex    <= 1'b0;
      branch_ex   <= 1'b0;
      ras_predict_ex <= 1'b0;
      mem_read_ex <= 1'b0;
    end else begin
      reg_we_ex               <= reg_we_id;
      jal_ex                  <= jal_id;
      jalr_ex                 <= jalr_id;
      lui_ex                  <= lui_id;
      auipc_ex                <= auipc_id;
      branch_ex               <= branch_id;
      ras_predict_ex           <= ras_predict_id;
      mem_read_ex             <= mem_read_id;
      mem_write_ex            <= mem_write_id;
    end
  end

  // Data-only ID/EX fields: always captured, no clock-enable at all --
  // see the control-signal block above for why this is safe. These
  // never need a bubble value of their own; their only architectural
  // effect is always mediated by one of that block's control signals.
  always_ff @(posedge clk_i) begin
    rdata1_ex               <= rdata1_id;
    rdata2_ex               <= rdata2_id;
    imm_ex                  <= imm_id;
    pc_ex                   <= pc_id;
    pc_plus_4_ex            <= pc_plus_4_id;
    rd_ex                   <= rd_id;
    rs1_ex                  <= rs1;
    rs2_ex                  <= rs2;
    alu_src_b_ex            <= alu_src_b_id;
    alu_op_ex               <= alu_op_id;
    branch_taken_on_zero_ex <= branch_taken_on_zero_id;
    predict_taken_ex        <= predict_taken_id;
    ras_target_ex           <= ras_target_id;
    mem_size_ex             <= mem_size_id;
    mem_load_unsigned_ex    <= mem_load_unsigned_id;
  end

  // ======================== EX stage ========================
  // fwd_value_mem: mirrors the WB-stage wdata_wb mux, one stage
  // earlier, using the EX/MEM register's own fields -- so forwarding
  // from MEM gives whichever value (alu_result/load_data/pc_plus_4/
  // imm/pc_plus_imm) is actually this instruction's real result, same
  // as WB will eventually write, not just alu_result_mem (which would
  // be wrong for a load, JAL/JALR, LUI, or AUIPC).
  logic [31:0] fwd_value_mem;
  assign fwd_value_mem = (jal_mem || jalr_mem) ? pc_plus_4_mem   :
                          lui_mem               ? imm_mem         :
                          auipc_mem             ? pc_plus_imm_mem :
                          mem_read_mem          ? load_data_mem   :
                                                  alu_result_mem;

  // Forwarding muxes for the ALU's own operands. Priority: EX/MEM
  // (the closer, more recent producer) over MEM/WB -- see header.
  // x0 excluded, same reasoning as stage 2's hazard check (writing it
  // is architecturally a no-op, regfile.sv ties it off entirely).
  logic [31:0] rdata1_ex_fwd, rdata2_ex_fwd;
  assign rdata1_ex_fwd =
      (reg_we_mem && rd_mem != 5'd0 && rd_mem == rs1_ex) ? fwd_value_mem :
      (reg_we_wb  && rd_wb  != 5'd0 && rd_wb  == rs1_ex) ? wdata_wb      :
                                                            rdata1_ex;
  assign rdata2_ex_fwd =
      (reg_we_mem && rd_mem != 5'd0 && rd_mem == rs2_ex) ? fwd_value_mem :
      (reg_we_wb  && rd_wb  != 5'd0 && rd_wb  == rs2_ex) ? wdata_wb      :
                                                            rdata2_ex;

  logic [31:0] alu_b_ex, alu_result_ex;
  logic [31:0] pc_plus_imm_ex;

  assign alu_b_ex = alu_src_b_ex ? imm_ex : rdata2_ex_fwd;

  alu u_alu (
      .a_i      (rdata1_ex_fwd),
      .b_i      (alu_b_ex),
      .op_i     (alu_op_ex),
      .result_o (alu_result_ex)
  );

  assign pc_plus_imm_ex   = pc_ex + imm_ex;

  // branch_taken_actual_ex: verifies the ID-stage prediction, reusing
  // alu_result_ex -- decoder.sv already sets a branch's alu_op_o/
  // alu_src_b_o (SUB/SLT/SLTU, register-register) so u_alu above
  // computes the right comparison with no extra hardware, the
  // identical signal path every other EX-stage ALU consumer uses,
  // already covered by rdata1_ex_fwd/rdata2_ex_fwd's forwarding.
  logic branch_taken_actual_ex;
  assign branch_taken_actual_ex = branch_ex && (branch_taken_on_zero_ex ? (alu_result_ex == 32'b0) : (alu_result_ex != 32'b0));

  // mispredict_ex: the only new combinational check this stage adds.
  // predict_taken_ex was already fetched from (see pc_next's ID-stage
  // speculative redirect); if the real outcome disagrees, the
  // speculatively-fetched path was wrong and needs the same flush/
  // flush_d recovery JAL/JALR already use. branch_ex forced to 0 on a
  // bubble (see ID/EX register above) keeps this safely 0 then too.
  logic mispredict_ex;
  assign mispredict_ex = branch_ex && (branch_taken_actual_ex != predict_taken_ex);

  // ras_target_mismatch_ex: the raw comparison only -- whether JALR's
  // real target (alu_result_ex, already computed for any JALR
  // regardless of prediction) differs from what the RAS predicted.
  // Deliberately NOT gated by jalr_ex/ras_predict_ex here (unlike an
  // earlier version, named ras_mispredict_ex, that re-checked both
  // inside this signal AND again in flush's own expression below --
  // a provably redundant double-gate: jalr_ex && (!ras_predict_ex ||
  // (jalr_ex && ras_predict_ex && M)) == jalr_ex && (!ras_predict_ex
  // || M) for every combination of inputs, a standard boolean
  // absorption identity. Found real via the FPGA Fmax regression this
  // change recovers: alu_result_ex now had to clear TWO AND-gates
  // (jalr_ex, ras_predict_ex) on top of the comparison itself before
  // reaching flush, where only flush's own outer jalr_ex term was
  // ever structurally necessary.
  logic [31:0] jalr_target_ex;
  logic        ras_target_mismatch_ex;
  assign jalr_target_ex = {alu_result_ex[31:1], 1'b0};
  assign ras_target_mismatch_ex = jalr_target_ex != ras_target_ex;

  // Redirect whenever EX holds a mispredicted branch, OR a JALR that
  // either wasn't predicted at all (ordinary case: always resolves
  // here, same 3-cycle cost as a misprediction) or WAS RAS-predicted but got it
  // wrong (ras_target_mismatch_ex) -- a JALR that was correctly
  // RAS-predicted needs no redirect at all, same as a correctly
  // predicted branch. JAL no longer reaches here at all -- see
  // predict_redirect_id's own declaration (ID stage, above) for why:
  // JAL's target (pc+imm) needs no operand and is unconditionally
  // taken, so it gets the exact same free early-ID redirect a
  // correctly-predicted branch does, at zero misprediction risk. A
  // mispredicted branch's correct target is whichever path the
  // speculative fetch did NOT take: pc+imm if the real outcome was
  // taken (predicted not-taken), pc+4 if not (predicted taken).
  assign flush = (jalr_ex && (!ras_predict_ex || ras_target_mismatch_ex)) || mispredict_ex;
  assign pc_redirect_target_ex =
      jalr_ex ? jalr_target_ex :
                (branch_taken_actual_ex ? pc_plus_imm_ex : pc_plus_4_ex);

  // RAS push/pop: a call (JAL or JALR writing the link register, x1)
  // pushes its own return address (pc_plus_4_ex); a real return (JALR
  // rd=x0 rs1=x1) pops. Both gated by EX-stage signals, already
  // bubble-safe (forced to 0 on a wrong-path squash) -- see the RAS's
  // own declaration (ID stage, above) for why no read-after-write
  // hazard exists between this and the ID-stage peek, and why no reset
  // or overflow/underflow handling is needed (pure performance hint,
  // wraparound on either is just a rarer misprediction, not a
  // correctness issue).
  always_ff @(posedge clk_i) begin
    if ((jal_ex || jalr_ex) && rd_ex == 5'd1) begin
      ras[ras_sp] <= pc_plus_4_ex;
      ras_sp      <= ras_sp + 1'b1;
    end else if (jalr_ex && rd_ex == 5'd0 && rs1_ex == 5'd1) begin
      ras_sp <= ras_sp - 1'b1;
    end
  end

  // flush_d/pc_redirect_target_d: register flush and
  // pc_redirect_target_ex themselves, one cycle before pc_next (NOT
  // the ID/EX bubble, which still uses the immediate flush -- see
  // that bubble's own declaration above) ever sees them. This is the
  // real Fmax fix (found via a 200MHz critical-path sweep): flush
  // depends on alu_result_ex, which can carry a load's forwarded
  // value through the main ALU; feeding the PC register's own D-pin
  // combinationally from there, same cycle, was a real critical path.
  // This register is a plain, unconditional pipeline delay -- no
  // bubble/reset-driven value needed, since flush/pc_redirect_target_ex
  // are only ever "live" (non-zero, meaningful) on a cycle where EX
  // genuinely holds a real JALR or branch, and flush_d's own 0 value
  // otherwise just means "no redirect this cycle," identical in
  // meaning to flush being 0.
  //
  // flush_d2: one-cycle-delayed copy of flush_d (so, two cycles behind
  // flush itself) -- the bubble's third term, needed because delaying
  // the redirect by one cycle delays when the CORRECTED pc value
  // reaches memory by one cycle too, extending the wrong-path window
  // from two instructions to three. Confirmed by tracing cycle by
  // cycle, not assumed, after an earlier (two-term) version of this
  // fix let a real wrong-path register write through unsquashed --
  // see the ID/EX bubble's own declaration for the full story.
  // predict_redirect_id_d: one-cycle-delayed copy of the ID-stage
  // speculative redirect (predict_redirect_id, declared near
  // pc_next) -- squashes the single wrong-path instruction that's
  // always already in flight when a predicted-taken branch redirects,
  // even when the prediction turns out correct. See that signal's own
  // declaration for the real bug this fixes -- a separate one from
  // flush_d2's, and unaffected by this change: predict_redirect_id was
  // never part of the alu_result_ex-dependent chain.
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      flush_d                     <= 1'b0;
      flush_d2                    <= 1'b0;
      predict_redirect_id_d       <= 1'b0;
    end else begin
      flush_d                     <= flush;
      pc_redirect_target_d        <= pc_redirect_target_ex;
      flush_d2                    <= flush_d;
      predict_redirect_id_d       <= predict_redirect_id;
    end
  end

  // EX/MEM register. dmem's OWN addr_i/we_i/wdata_i/size_i ports are
  // driven directly from this stage's combinational outputs below
  // (NOT from this register) -- dmem.sv's internal always_ff already
  // is the EX/MEM boundary's latch for anything memory-related; this
  // register only needs to carry what dmem itself doesn't.
  logic [31:0] alu_result_mem, pc_plus_4_mem, pc_plus_imm_mem, imm_mem;
  logic [4:0]  rd_mem;
  logic        reg_we_mem;
  logic        jal_mem, jalr_mem, lui_mem, auipc_mem;
  logic        mem_read_mem;
  logic [1:0]  mem_size_mem;
  logic        mem_load_unsigned_mem;

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      reg_we_mem   <= 1'b0;
      jal_mem      <= 1'b0;
      jalr_mem     <= 1'b0;
      lui_mem      <= 1'b0;
      auipc_mem    <= 1'b0;
      mem_read_mem <= 1'b0;
    end else begin
      alu_result_mem        <= alu_result_ex;
      pc_plus_4_mem          <= pc_plus_4_ex;
      pc_plus_imm_mem        <= pc_plus_imm_ex;
      imm_mem                <= imm_ex;
      rd_mem                  <= rd_ex;
      reg_we_mem              <= reg_we_ex;
      jal_mem                 <= jal_ex;
      jalr_mem                <= jalr_ex;
      lui_mem                 <= lui_ex;
      auipc_mem               <= auipc_ex;
      mem_read_mem             <= mem_read_ex;
      mem_size_mem             <= mem_size_ex;
      mem_load_unsigned_mem    <= mem_load_unsigned_ex;
    end
  end

  // ======================== MEM stage ========================
  // addr_i/we_i/wdata_i/size_i driven straight from EX's combinational
  // outputs -- dmem's own internal register captures these on this
  // exact clock edge, becoming valid for the whole MEM cycle, aligned
  // with everything else above. wdata_i uses rdata2_ex_fwd, not plain
  // rdata2_ex (S-type keeps rs2 in the standard position, same as
  // core.sv) -- a store's value-to-write needs forwarding exactly like
  // any other use of a register value; addr_i (via alu_result_ex) is
  // already forwarding-aware since the ALU's own a_i/b_i inputs are.
  logic [31:0] dmem_rdata_mem;

  generate
    if (USE_SRAM_DMEM) begin : gen_dmem_sram
      dmem_sram u_dmem (
          .clk_i   (clk_i),
          .addr_i  (alu_result_ex),
          .we_i    (mem_write_ex),
          .wdata_i (rdata2_ex_fwd),
          .size_i  (mem_size_ex),
          .rdata_o (dmem_rdata_mem)
      );
    end else begin : gen_dmem_ff
      dmem #(.DEPTH_BYTES(DMEM_DEPTH_BYTES)) u_dmem (
          .clk_i   (clk_i),
          .addr_i  (alu_result_ex),
          .we_i    (mem_write_ex),
          .wdata_i (rdata2_ex_fwd),
          .size_i  (mem_size_ex),
          .rdata_o (dmem_rdata_mem)
      );
    end
  endgenerate

  logic [31:0] load_data_mem;
  always_comb begin
    case (mem_size_mem)
      2'b00: load_data_mem = mem_load_unsigned_mem ? {24'b0, dmem_rdata_mem[7:0]}
                                                     : {{24{dmem_rdata_mem[7]}}, dmem_rdata_mem[7:0]};
      2'b01: load_data_mem = mem_load_unsigned_mem ? {16'b0, dmem_rdata_mem[15:0]}
                                                     : {{16{dmem_rdata_mem[15]}}, dmem_rdata_mem[15:0]};
      default: load_data_mem = dmem_rdata_mem;
    endcase
  end

  // MEM/WB register.
  logic [31:0] alu_result_wb, pc_plus_4_wb, pc_plus_imm_wb, imm_wb, load_data_wb;
  logic        jal_wb, jalr_wb, lui_wb, auipc_wb, mem_read_wb;

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      reg_we_wb   <= 1'b0;
      jal_wb      <= 1'b0;
      jalr_wb     <= 1'b0;
      lui_wb      <= 1'b0;
      auipc_wb    <= 1'b0;
      mem_read_wb <= 1'b0;
    end else begin
      alu_result_wb <= alu_result_mem;
      pc_plus_4_wb   <= pc_plus_4_mem;
      pc_plus_imm_wb <= pc_plus_imm_mem;
      imm_wb          <= imm_mem;
      load_data_wb     <= load_data_mem;
      rd_wb             <= rd_mem;
      reg_we_wb          <= reg_we_mem;
      jal_wb              <= jal_mem;
      jalr_wb              <= jalr_mem;
      lui_wb                <= lui_mem;
      auipc_wb               <= auipc_mem;
      mem_read_wb              <= mem_read_mem;
    end
  end

  // ======================== WB stage ========================
  // Exactly core.sv's own wdata_i mux, just operating on WB-stage-
  // registered values instead of same-cycle combinational ones.
  assign wdata_wb = (jal_wb || jalr_wb) ? pc_plus_4_wb   :
                     lui_wb              ? imm_wb         :
                     auipc_wb            ? pc_plus_imm_wb :
                     mem_read_wb         ? load_data_wb   :
                                           alu_result_wb;

  assign retired_o = reg_we_wb;
  assign pc_o       = pc;

endmodule
