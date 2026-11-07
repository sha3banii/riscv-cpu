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
// for any of the three, so no stall for prediction itself (stage 3e
// below adds the one stall this pipeline does need, for an unrelated
// reason: load-use timing, not prediction). The redirecting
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
// Stage 3e (2026-10-24, same session as 3a-3d): a targeted load-use
// stall -- see load_use_stall's own declaration (ID stage below) for
// the full reasoning and the exact cycle-by-cycle timing trace this is
// based on. Short version: a 200MHz sweep after stage 3d showed EVERY
// remaining dominant violating path -- the PC register (again, via a
// SECOND, previously-unfixed route: predict_redirect_id's own gating
// still checked the raw flush, tested and reverted once before this
// stage for a real, measured net Fmax regression elsewhere -- see
// docs/design-notes.md's 2026-10-23 "predict_redirect_id" entries for
// that full story), dmem's own byte-write-enable decode for a store's
// address, and several ID/EX control registers' own reset term --
// tracing back to the SAME root: a load's value, forwarded from MEM
// into the very next instruction's EX-stage ALU operand (the classic
// 0-cycle load-use bypass), carries dmem's own registered-read
// clock-to-out delay (2.454ns of a 10ns budget, confirmed from
// Vivado's own report) combinationally into the ALU and onward into
// every one of those destinations, all in the same cycle. Removing
// this one bypass path (stalling the dependent instruction by exactly
// one cycle instead, so it forwards from the already-stable WB stage)
// is a standard, well-precedented fix for exactly this hazard, not a
// novel one -- many simple pipelines (the original MIPS's own delay
// slot among them) stall on load-use for this same reason.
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
    parameter int DMEM_DEPTH_BYTES = 1024,
    // Only used with USE_SRAM_DMEM=0: optional data-memory init image
    // (dmem.sv INIT_FILE), e.g. CoreMark's .rodata/.data on the FPGA.
    parameter     DMEM_INIT_FILE = "",
    // EX-stage adder implementation (ks_adder.sv): 1 = Kogge-Stone
    // prefix network, preserved through ABC with keep -- the ASIC choice;
    // 0 = plain `+`, which Vivado maps to the dedicated carry chain, the
    // faster choice on FPGA. Purely structural: identical function.
    parameter bit FAST_ADDERS = 1'b1,
    // Fanout isolation (stage 3o, keep_dup.sv): dedicated copies of the
    // rs fields for the load-use hazard compare and of the forwarded
    // operands for the ALU adder, so those timing-critical consumers
    // aren't behind the buffer trees their shared signals need for big
    // non-critical loads. 1 = ASIC. 0 = FPGA, where the instruction
    // register is inside the BRAM and Vivado replicates by itself.
    // Purely structural: identical function.
    parameter bit DUP_CRITICAL = 1'b1,
    // regfile_oh.sv's one-hot pre-decoded read (stage 3q). Off: with the
    // full 31-register file present it congested global routing on the
    // 680/720um floorplans (2026-10-28). Kept for later evaluation.
    parameter bit ONEHOT_RF = 1'b0,
    // Latch-based register file (stage 3r, regfile_oh.sv). Same
    // function either way. Off for now: it cuts the complete core's cell
    // area 23% (138.8k -> 107.0k um^2) and routes at the default GRT
    // derate, but OpenLane's CTS doesn't balance the 31 gated register
    // clocks (latch gate pins arrive ~2.5ns vs ~0.9ns at flops), which
    // cost 0.1-0.5ns of setup (2026-10-29). Needs CTS -balance_levels.
    // Latches also map poorly on FPGA.
    parameter bit LATCH_RF = 1'b0,
    // Distributed-RAM register file (stage 3u, regfile_oh.sv): FPGA only.
    parameter bit LUTRAM_RF = 1'b0,
    // Instruction BRAM output register, read a cycle early (stage 3v,
    // imem_pipelined.sv REG_OUT): FPGA only. On the ASIC the instruction
    // memory is ROM logic, and reading it from pc_d would put the ROM
    // decode in series with the next-PC logic.
    parameter bit IMEM_REG_OUT = 1'b0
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
  logic [2:0]  pd_id;   // {any, ret, jal}: imem_pipelined's predecode (stage 3s)
  // id_stale (2026-11-07): set for the first cycle after reset. During
  // reset the instruction register keeps loading mem[pc] with pc held at
  // 0, so instruction 0 already sits in ID when reset releases -- and
  // fetch loads it again from pc = 0 on the same edge. Without this, the
  // first instruction executed twice (found as one extra writeback in a
  // per-cycle writeback trace diff between the ASIC and FPGA parameter
  // sets; harmless for CoreMark's idempotent `auipc sp`, wrong for any
  // first instruction that isn't idempotent). The stale copy is bubbled
  // at ID/EX and may not redirect fetch.
  logic        id_stale;
  always_ff @(posedge clk_i) id_stale <= !rst_ni;
  logic [31:0] ras_target_id;
  // load_use_stall: declared here (forward reference, same convention
  // as predict_redirect_id/ras_predict_id above), computed below once
  // rs1/rs2 (decoder) and mem_read_ex/rd_ex (ID/EX register) all
  // exist. See its own assign for the real, measured Fmax motivation
  // (stage 3e in this module's header).
  logic        load_use_stall;

  // ======================== IF stage ========================
  logic [31:0] pc, pc_next;
  logic [31:0] instr_id;  // imem_pipelined's own registered output IS
                           // the IF/ID boundary's instruction latch --
                           // no separate register needed for this one.

  // Write-enabled (stage 3n): a load-use stall holds the PC by not
  // writing it, rather than by feeding pc back through pc_next. See
  // pc_we below.
  logic pc_we;
  // The value pc takes at the next edge -- exactly u_pc's own next state
  // (synchronous reset, then write enable). Only imem's REG_OUT read
  // uses it (stage 3v).
  logic [31:0] pc_d;
  assign pc_d = !rst_ni ? 32'b0 : pc_we ? pc_next : pc;
  d_ff #(.WIDTH(32)) u_pc (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .we_i   (pc_we),
      .d_i    (pc_next),
      .q_o    (pc)
  );

  // Priority: flush_d (JALR/mispredicted branch -- registered one
  // cycle after flush is computed in EX, see flush_d's own declaration
  // for why -- but still older in program order than anything ID
  // currently holds) over the ID-stage speculative-fetch redirect over
  // plain pc+4. The speculative redirect (predict_redirect_id,
  // declared above) is gated by !(flush||flush_d||flush_d2||
  // predict_redirect_id_d) -- all three EX-resolved-redirect terms,
  // matching the ID/EX bubble's own window exactly (see flush_d's
  // declaration for why it's three, not two) -- without this, a
  // wrong-path branch or JAL already being squashed by an older
  // redirect (EX-resolved OR this module's own ID-stage speculative
  // one) would still independently evaluate its own (irrelevant)
  // prediction and hijack pc_next. Only a predicted-TAKEN branch needs
  // a special-cased redirect here -- predicted-not-taken is already
  // exactly what plain pc+4 produces (pc_id+4 would equal pc itself
  // under normal operation, since pc_id lags pc by exactly one stage
  // -- using it here would silently freeze fetch instead of advancing
  // it, a real bug found via riscv-arch-test hanging on every branch
  // test before this fix). JAL is unconditional -- jal_id alone, no
  // prediction to check. A RAS-predicted `ret` (ras_predict_id) targets
  // ras_target_id (the stack's own peeked value) instead of
  // pc_id+imm_id -- a JALR's target isn't pc-relative, so it can't
  // reuse that formula.
  // predict_redirect_id additionally suppressed by !load_use_stall:
  // without this, a load-dependent instruction that's ALSO a
  // predictable branch/JAL/RAS-ret would still fire its own
  // (perfectly valid, but premature) prediction while it's being held
  // in ID for the stall -- pc_next itself ignores it that cycle
  // (load_use_stall has priority below), but predict_redirect_id_d
  // would still latch a stale "redirect happened" a cycle later with
  // nothing having actually redirected, wrongly bubbling the very
  // instruction the stall just finished waiting for. See load_use_stall's
  // own declaration (stage 3e) for the full timing trace this is
  // based on.
  //
  // Deliberately NOT gated by the raw, combinational flush (stage 3g,
  // 2026-10-25) -- only by its registered copies. pc_next already gives
  // flush_d top priority, so the only cycle this changes is the one
  // where flush=1 but flush_d=0: a wrong-path instruction in ID may then
  // steer pc_next to its own predicted target for that one cycle. That
  // is harmless -- whatever it fetches is still wrong-path and is
  // squashed on schedule, because the ID/EX bubble's window
  // (flush/flush_d/flush_d2) is timed purely from the original flush,
  // never from where pc_next went; the redirecting instruction itself
  // never reaches EX, so it can't touch the RAS either. Traced cycle by
  // cycle against this exact code, and first verified bit-identical in
  // simulation on 2026-10-23. It was reverted then only because the
  // FPGA build regressed through placement noise; on the ASIC flow,
  // where the critical path is logic-depth dominated, removing flush ->
  // predict_redirect_id -> pc_next -> pc from the compare chain is a
  // real shortening, and flush's fanout drops to just the ID/EX
  // control bubble and flush_d.
  // load_use_stall outranks predict_redirect_id (a stalled
  // instruction's own prediction must not fire yet, see above) but not
  // flush_d (an older, already-resolved redirect always wins over a
  // data hazard for an instruction that's going to be bubbled anyway).
  //
  // Stage 3n: load_use_stall is the PC's write enable instead of a
  // pc_next mux level. It is the latest-arriving control signal in
  // fetch (rs1/rs2 straight off instr_id, which also fans out across the
  // whole regfile read mux, then two 5-bit compares), and as a middle
  // priority level -- plus a second time inside predict_redirect_id --
  // it had the whole rest of the pc_next selection in series behind it.
  // As an enable it is the last thing before the flop. Exactly the same
  // PC sequence:
  //   - flush_d: written with the redirect target, as before;
  //   - stall, no flush_d: not written, i.e. holds pc, as before;
  //   - otherwise: the old mux's remaining arms, where stall is 0, so
  //     predict_redirect_raw == predict_redirect_id.
  // predict_redirect_id (stall-gated) is still what feeds
  // predict_redirect_id_d.
  logic predict_redirect_raw;
  // Stage 3s: the three prediction conditions come predecoded with the
  // instruction (pd_id, imem_pipelined.sv) -- identical to jal_id,
  // branch_id && predict_taken_id and ras_predict_id -- so this select
  // path starts from flops.
  // id_stale: ID holds no valid instruction in the first cycle after
  // reset (see its declaration), so it must not redirect fetch either.
  assign predict_redirect_raw = pd_id[2] && !(flush_d || flush_d2 || predict_redirect_id_d || id_stale);
  assign predict_redirect_id  = predict_redirect_raw && !load_use_stall;
  assign pc_we   = flush_d || !load_use_stall;
  assign pc_next = flush_d ? pc_redirect_target_d :
                    predict_redirect_raw ? (pd_id[1] ? ras_target_id :
                                            pd_id[0] ? jal_target_id : br_target_id) :
                    pc + 32'd4;

  // hold_i driven by load_use_stall -- see imem_pipelined.sv's own
  // header for why a frozen PC alone isn't sufficient: the fetch for
  // the instruction AFTER the stalled one was already in flight
  // (address presented a cycle before the hazard was even knowable,
  // since this instruction isn't decoded yet at that point) and would
  // otherwise land in instr_o the very next edge, overwriting the
  // stalled instruction before it gets a second decode attempt.
  logic [9:0] rs_hz_id;   // {rs2, rs1}, the load-use compare's own copy
  logic [31:0] rs1_oh_id, rs2_oh_id;   // one-hot rs1/rs2 for regfile_oh's read
  imem_pipelined #(
      .INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS), .DUP_RS(DUP_CRITICAL),
      .OH_RS(ONEHOT_RF), .REG_OUT(IMEM_REG_OUT)
  ) u_imem (
      .clk_i  (clk_i),
      .hold_i (load_use_stall),
      .addr_i (pc),
      .addr_next_i(pc_d),
      .instr_o(instr_id),
      .rs_hz_o(rs_hz_id),
      .rs1_oh_o(rs1_oh_id),
      .rs2_oh_o(rs2_oh_id),
      .pd_o   (pd_id)
  );

  // Fetch-redirect targets (stage 3p): the only two pc-relative
  // predictions are a JAL (J-type immediate) and a predicted-taken
  // branch (B-type), so each gets its own adder straight from the raw
  // instruction bits, chosen by jal_id after the add -- instead of one
  // pc_id + imm_id behind the decoder's five-way immediate-format mux.
  // Identical whenever selected: imm_id is exactly these formats for
  // those two instruction types (decoder.sv imm_jtype / imm_btype).
  // Instruction bits [24:15] come from rs_hz_id, the low-fanout copy
  // (equal to instr_id[24:15] every cycle, see imem_pipelined.sv).
  logic [31:0] imm_b_raw_id, imm_j_raw_id, br_target_id, jal_target_id;
  logic        br_target_unused_cout, jal_target_unused_cout;
  assign imm_b_raw_id = {{20{instr_id[31]}}, instr_id[7], instr_id[30:25], instr_id[11:8], 1'b0};
  assign imm_j_raw_id = {{12{instr_id[31]}}, rs_hz_id[4:0], instr_id[14:12], rs_hz_id[5],
                         instr_id[30:25], rs_hz_id[9:6], 1'b0};
  ks_adder #(.W(32), .FAST(FAST_ADDERS)) u_br_target (
      .a_i(pc_id), .b_i(imm_b_raw_id), .cin_i(1'b0), .sum_o(br_target_id), .cout_o(br_target_unused_cout));
  ks_adder #(.W(32), .FAST(FAST_ADDERS)) u_jal_target (
      .a_i(pc_id), .b_i(imm_j_raw_id), .cin_i(1'b0), .sum_o(jal_target_id), .cout_o(jal_target_unused_cout));

  // IF/ID register: just the PC value paired with instr_id above.
  // Frozen by load_use_stall in lockstep with instr_id above (via
  // hold_i) -- otherwise pc_id would advance to the NEXT instruction's
  // address (already latched into pc, since pc_next only freezes
  // FURTHER advancement, not this cycle's already-committed value)
  // while instr_id correctly stays on the stalled one, corrupting the
  // stalled instruction's own pc-relative computations (branch/JAL
  // targets, return address) the cycle it's finally released.
  logic [31:0] pc_id;
  always_ff @(posedge clk_i) begin
    if (!rst_ni) pc_id <= 32'b0;
    else if (!load_use_stall) pc_id <= pc;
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
  // imm == 0 (instr_id[31:20], the raw I-type immediate) is part of the
  // `ret` idiom too (jalr x0, 0(x1)), and requiring it means a predicted
  // return's real target is just {rs1[31:1], 1'b0} -- so EX can verify
  // the prediction with a plain equality compare on the forwarded rs1,
  // with no 32-bit adder in front of it (see ras_target_mismatch_ex).
  // A jalr x0, imm(x1) with imm != 0 simply isn't predicted and resolves
  // in EX like any other unpredicted JALR.
  assign ras_predict_id = pd_id[1];   // == jalr_id && rd_id == 0 && rs1 == 1 && imm == 0 (predecoded, stage 3s)
  assign ras_target_id = ras[ras_sp - 1'b1];

  logic [31:0] rdata1_id, rdata2_id;
  logic [31:0] wdata_wb;     // from WB stage, defined far below
  logic        reg_we_wb;
  logic [4:0]  rd_wb;
  logic        reg_we_mem;   // from the EX/MEM register, defined far below
  logic [4:0]  rd_mem;       // (read here for the precomputed forwarding selects)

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
  // wdata_i here is wdata_wb, the MEM/WB register's own output
  // -- not a live same-cycle signal looping back
  // through this regfile's own outputs -- so this is exactly the safe
  // case regfile.sv's own header describes ("once writeback is a
  // latched pipeline register"), not the single-cycle core's unsafe one.
  // regfile_oh.sv (stage 3q): one-hot pre-decoded read when ONEHOT_RF,
  // otherwise regfile.sv's binary read.
  regfile_oh #(.BYPASS_EN(1'b1), .ONEHOT(ONEHOT_RF), .LATCH(LATCH_RF), .LUTRAM(LUTRAM_RF)) u_regfile (
      .clk_i      (clk_i),
      .rst_ni     (rst_ni),
      .we_i       (reg_we_wb),
      .waddr_i    (rd_wb),
      .wdata_i    (wdata_wb),
      .we_next_i  (reg_we_mem),   // MEM->WB always advances, so these are
      .waddr_next_i(rd_mem),      // exactly next cycle's reg_we_wb/rd_wb
      .raddr1_i   (rs1),
      .raddr1_oh_i(rs1_oh_id),
      .raddr2_i   (rs2),
      .raddr2_oh_i(rs2_oh_id),
      .rdata1_o   (rdata1_id),
      .rdata2_o   (rdata2_id)
  );

  logic [31:0] pc_plus_4_id;
  assign pc_plus_4_id = pc_id + 32'd4;

  // Static branch predictor: backward (negative B-type offset, imm_id's
  // own sign bit) predicts taken, forward predicts not-taken -- see
  // header for the real, measured 75.0% accuracy on CoreMark this is
  // based on. No operand, no forwarding, no ALU needed -- straight off
  // decode, which is the whole point (nothing here can stall).
  assign predict_taken_id = branch_id && imm_id[31];

  // Forwarding selects, computed here one stage early and registered
  // into ID/EX (fwd*_ex), so EX's forwarding muxes are driven by a flop
  // instead of a 5-bit compare + AND chain sitting in series with the
  // ALU and branch compare. This is an exact retiming, not an
  // approximation: EX->MEM and MEM->WB always advance unconditionally
  // (nothing stalls or bubbles those two registers), so
  // rd_mem(t+1) == rd_ex(t), reg_we_mem(t+1) == reg_we_ex(t), and
  // likewise MEM->WB, while rs1_ex(t+1) == rs1(t) -- the registered
  // result is identical, cycle for cycle, to comparing in EX. Under a
  // load_use_stall the instruction stays in ID and simply recomputes
  // against the new EX/MEM contents next cycle.
  logic fwd1_mem_id, fwd1_wb_id, fwd2_mem_id, fwd2_wb_id;
  assign fwd1_mem_id = reg_we_ex  && rd_ex  != 5'd0 && rd_ex  == rs1;
  assign fwd1_wb_id  = reg_we_mem && rd_mem != 5'd0 && rd_mem == rs1;
  assign fwd2_mem_id = reg_we_ex  && rd_ex  != 5'd0 && rd_ex  == rs2;
  assign fwd2_wb_id  = reg_we_mem && rd_mem != 5'd0 && rd_mem == rs2;

  // Branch comparison type, decoded once here so EX's dedicated
  // comparator (see cmp_nz_ex) selects between eq/lt/ltu from a flop.
  // decoder.sv maps BEQ/BNE to ALU_SUB (4'b0010), BLT/BGE to ALU_SLT
  // (4'b1001) and BLTU/BGEU to ALU_SLTU -- the same literals alu.sv
  // hardcodes. br_invert folds the taken-on-zero polarity and the
  // static prediction into one bit: mispredict = cmp_nz ^ br_invert.
  logic br_eq_id, br_lt_id, br_invert_id;
  assign br_eq_id     = alu_op_id == 4'b0010;
  assign br_lt_id     = alu_op_id == 4'b1001;
  assign br_invert_id = branch_taken_on_zero_id ^ predict_taken_id;

  // EX result select, decoded here so EX never decodes an opcode (stage
  // 3j, see ex_alu.sv): one-hot over the ten ALU operations plus the
  // pc+4/imm/pc+imm results, and a subtract flag for SUB/SLT/SLTU.
  logic [11:0] alu_sel_id;
  logic        alu_sub_id;
  ex_alu_decode u_alu_dec (
      .alu_op_i (alu_op_id),
      .jal_i    (jal_id),
      .jalr_i   (jalr_id),
      .lui_i    (lui_id),
      .auipc_i  (auipc_id),
      .sel_o    (alu_sel_id),
      .sub_o    (alu_sub_id)
  );

  // ALU operand B, pre-muxed here: when it's the immediate, that's
  // already known in ID, so the choice between imm and rs2 is made now
  // and registered. EX then only has to forward -- operand B becomes the
  // same flop-selected 3:1 mux as operand A, with no extra imm/rs2 mux
  // level (and no 32-wide select fanout tree) in front of the ALU. The
  // forwarding selects for B are suppressed when B is the immediate.
  // rdata2_ex (the raw rs2) is still carried separately for store data
  // and the branch comparator, which always want rs2.
  logic [31:0] alu_b_base_id;
  logic        fwd2a_mem_id, fwd2a_wb_id;
  assign alu_b_base_id = alu_src_b_id ? imm_id : rdata2_id;
  assign fwd2a_mem_id  = fwd2_mem_id && !alu_src_b_id;
  assign fwd2a_wb_id   = fwd2_wb_id  && !alu_src_b_id;

  // One-hot forwarding (stage 3m): the EX/MEM-over-MEM/WB priority is
  // resolved here, and the register-file operand is zeroed here whenever
  // either bypass will be taken, so each EX forwarding "mux" is a plain
  // OR of three AND-gated terms with at most one term nonzero -- one
  // AND-OR cell per bit instead of two cascaded 2:1 muxes in front of
  // the ALU, the branch comparator and the AGU. Same values, same
  // priority, cycle for cycle.
  logic        fwd1_wbo_id, fwd2_wbo_id, fwd2a_wbo_id;   // WB bypass, MEM not hitting
  logic [31:0] rdata1_g_id, rdata2_g_id, alu_b_base_g_id;
  assign fwd1_wbo_id     = fwd1_wb_id  && !fwd1_mem_id;
  assign fwd2_wbo_id     = fwd2_wb_id  && !fwd2_mem_id;
  assign fwd2a_wbo_id    = fwd2a_wb_id && !fwd2a_mem_id;
  assign rdata1_g_id     = (fwd1_mem_id  || fwd1_wb_id)  ? 32'b0 : rdata1_id;
  assign rdata2_g_id     = (fwd2_mem_id  || fwd2_wb_id)  ? 32'b0 : rdata2_id;
  assign alu_b_base_g_id = (fwd2a_mem_id || fwd2a_wb_id) ? 32'b0 : alu_b_base_id;

  // ID/EX register: everything EX/MEM/WB will need, carried forward.
  // rs1_ex/rs2_ex (the raw register INDICES, not values) are new this
  // stage -- needed to check EX's own hazard sources (MEM/WB) against,
  // same role rs1/rs2 played for stall_data_hazard in stage 2, just one
  // stage later now that EX is where forwarding actually happens.
  logic [31:0] rdata1_ex, rdata2_ex, imm_ex, pc_ex, pc_plus_4_ex;
  logic [4:0]  rd_ex, rs1_ex;
  logic        reg_we_ex;
  logic [11:0] alu_sel_ex;
  logic        alu_sub_ex;
  logic [31:0] alu_b_base_ex;
  logic        fwd2a_mem_ex, fwd2a_wb_ex;
  logic        jal_ex, jalr_ex;
  logic        branch_ex, predict_taken_ex;
  logic        ras_predict_ex;
  logic [31:0] ras_target_ex;
  logic        mem_read_ex, mem_write_ex;
  logic [1:0]  mem_size_ex;
  logic        mem_load_unsigned_ex;
  logic        fwd1_mem_ex, fwd1_wb_ex, fwd2_mem_ex, fwd2_wb_ex;
  logic        br_eq_ex, br_lt_ex, br_invert_ex;

  // load_use_stall (stage 3e, 2026-10-24): the one data-hazard
  // condition this pipeline does need, despite stage 3a's "forwarding
  // replaces stalling entirely" -- found via a 200MHz critical-path
  // sweep, same discipline as stage 3d. Every remaining dominant
  // violating path (the PC register via flush/predict_redirect_id,
  // dmem's own WEA/byte-select decode for a store's address, several
  // ID/EX control registers' own reset term) traced back to the SAME
  // root: fwd_value_mem's MEM-stage load bypass (immediately below,
  // now removed) forwarded a load's value through dmem's own
  // registered-read clock-to-out delay (2.454ns of a 10ns budget on
  // the Arty A7, confirmed from Vivado's own critical-path report, not
  // guessed) into the main ALU and onward into EVERY one of those
  // destinations, all combinationally, same cycle. This is the
  // classic 0-cycle load-use forwarding hazard -- genuinely one of the
  // hardest timing paths in any pipelined CPU, which is exactly why
  // many simple pipelines (including the original MIPS's own delay
  // slot) don't attempt it and stall instead.
  //
  // Condition: the instruction now in ID (rs1/rs2, raw decode, same
  // signals the regfile read already uses) depends on the instruction
  // immediately ahead of it, now in EX, AND that EX instruction is a
  // load. rd_ex != 0 matches every other forwarding check's own x0
  // exclusion (regfile.sv ties x0 off entirely; forwarding/stalling
  // for it is architecturally pointless). Deliberately NOT narrowed to
  // "and this instruction actually reads rs1/rs2" (e.g. JAL/LUI/AUIPC
  // don't) -- a false-positive stall there costs an occasional,
  // unmeasured cycle but is never a correctness risk, same tradeoff
  // this codebase already accepts in the EX/MEM and MEM/WB forwarding
  // muxes below (unconditional on operand actually being used);
  // revisit only if real measurement shows it's worth narrowing.
  //
  // What the stall actually buys: delaying the dependent instruction's
  // entry into EX by exactly one cycle means it forwards from WB
  // (wdata_wb, a value that's been sitting in a stable register for a
  // full cycle already) instead of MEM (wdata_mem, still settling
  // via dmem's own clock-to-out delay this same cycle) -- the EXISTING
  // WB-stage bypass two lines below (rdata1_ex_fwd/rdata2_ex_fwd's
  // second term) already handles this correctly and needed no change;
  // this stall's only job is to make sure a load's dependent consumer
  // never reaches EX in the one specific timing relationship
  // (immediately following, zero gap) that used to require the
  // removed MEM-stage load bypass instead.
  //
  // Self-resolving after exactly one cycle, verified by tracing
  // cycle-by-cycle state (not assumed): the cycle after the stall, EX
  // holds a bubble (mem_read_ex forced to 0 below, same as every other
  // control signal on a bubble) rather than the load, so load_use_stall
  // naturally goes back to 0 and the held instruction proceeds.
  // rs_hz_id is rs1/rs2 from a dedicated register (DUP_CRITICAL, stage
  // 3o): the decoder's rs1/rs2 also select the whole regfile read mux,
  // which put this compare -- and so the PC enable -- behind four buffer
  // levels (1.2ns post-route).
  assign load_use_stall = mem_read_ex && rd_ex != 5'd0 &&
                          (rd_ex == rs_hz_id[4:0] || rd_ex == rs_hz_id[9:5]);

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
  // one from flush_d2's) -- or on load_use_stall (stage 3e, just
  // above): the dependent instruction must not actually enter EX this
  // cycle, same as any other bubble, so it gets a free second decode
  // attempt next cycle once the hazard clears. branch_ex/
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
  //
  // Stage 3h (2026-10-25): the immediate-flush term of the bubble is
  // applied one step later, as a single ex_killed flop, rather than as
  // a synchronous clear on all nine control flops. flush is the latest-
  // arriving signal in the whole core (forwarding mux -> comparator ->
  // flush) and it used to fan out to nine reset muxes plus flush_d;
  // now it feeds exactly two flop D pins (ex_killed, flush_d). The
  // *_ex names below are the gated, effective signals every consumer
  // already used, so this is an exact equivalence, cycle for cycle:
  // when flush fires, the raw flops capture the wrong-path
  // instruction's real control bits, but ex_killed masks all of them
  // to 0 for the one cycle it spends in EX -- the same values the old
  // synchronous clear produced -- and since that killed instruction
  // can't itself flush, ex_killed always drops back to 0 the next
  // cycle. The other bubble terms (flush_d, flush_d2,
  // predict_redirect_id_d, load_use_stall) are all early signals and
  // keep using the synchronous clear.
  logic reg_we_ex_q, mem_write_ex_q, jal_ex_q, jalr_ex_q;
  logic branch_ex_q, ras_predict_ex_q, mem_read_ex_q;
  logic ex_killed;

  always_ff @(posedge clk_i) begin
    if (!rst_ni || id_stale || flush_d || flush_d2 || predict_redirect_id_d || load_use_stall) begin
      reg_we_ex_q      <= 1'b0;
      mem_write_ex_q   <= 1'b0;
      jal_ex_q         <= 1'b0;
      jalr_ex_q        <= 1'b0;
      branch_ex_q      <= 1'b0;
      ras_predict_ex_q <= 1'b0;
      mem_read_ex_q    <= 1'b0;
    end else begin
      reg_we_ex_q      <= reg_we_id;
      jal_ex_q         <= jal_id;
      jalr_ex_q        <= jalr_id;
      branch_ex_q      <= branch_id;
      ras_predict_ex_q <= ras_predict_id;
      mem_read_ex_q    <= mem_read_id;
      mem_write_ex_q   <= mem_write_id;
    end
  end

  always_ff @(posedge clk_i) begin
    if (!rst_ni) ex_killed <= 1'b0;
    else         ex_killed <= flush;
  end

  assign reg_we_ex      = reg_we_ex_q      && !ex_killed;
  assign mem_write_ex   = mem_write_ex_q   && !ex_killed;
  assign jal_ex         = jal_ex_q         && !ex_killed;
  assign jalr_ex        = jalr_ex_q        && !ex_killed;
  assign branch_ex      = branch_ex_q      && !ex_killed;
  assign ras_predict_ex = ras_predict_ex_q && !ex_killed;
  assign mem_read_ex    = mem_read_ex_q    && !ex_killed;

  // Data-only ID/EX fields: always captured, no clock-enable at all --
  // see the control-signal block above for why this is safe. These
  // never need a bubble value of their own; their only architectural
  // effect is always mediated by one of that block's control signals.
  always_ff @(posedge clk_i) begin
    rdata1_ex               <= rdata1_g_id;
    rdata2_ex               <= rdata2_g_id;
    imm_ex                  <= imm_id;
    pc_ex                   <= pc_id;
    pc_plus_4_ex            <= pc_plus_4_id;
    rd_ex                   <= rd_id;
    rs1_ex                  <= rs1;
    alu_sel_ex              <= alu_sel_id;
    alu_sub_ex              <= alu_sub_id;
    alu_b_base_ex           <= alu_b_base_g_id;
    fwd2a_mem_ex            <= fwd2a_mem_id;
    fwd2a_wb_ex             <= fwd2a_wbo_id;
    predict_taken_ex        <= predict_taken_id;
    ras_target_ex           <= ras_target_id;
    mem_size_ex             <= mem_size_id;
    mem_load_unsigned_ex    <= mem_load_unsigned_id;
    fwd1_mem_ex             <= fwd1_mem_id;
    fwd1_wb_ex              <= fwd1_wbo_id;
    fwd2_mem_ex             <= fwd2_mem_id;
    fwd2_wb_ex              <= fwd2_wbo_id;
    br_eq_ex                <= br_eq_id;
    br_lt_ex                <= br_lt_id;
    br_invert_ex            <= br_invert_id;
  end

  // ======================== EX stage ========================
  // Forwarding muxes for the ALU's own operands. Every input AND every
  // select is now a flop output (stage 3f, 2026-10-25): result_mem is
  // the producer's final value computed a stage early in EX (see
  // result_ex below), wdata_wb is the final writeback value computed in
  // MEM and registered, and the selects were compared in ID one cycle
  // early (fwd*_id). Previously this mux sat behind a 4-way result mux
  // driven by MEM-stage control bits (jal_mem/lui_mem/auipc_mem) and a
  // 5-bit compare on each select, all in series with the ALU and the
  // branch compare -- the dominant ASIC critical path (~8.9ns at
  // pre-placement STA). Priority is unchanged: EX/MEM (the closer, more
  // recent producer) over MEM/WB. x0 is excluded in the select compare.
  //
  // No load ever forwards from MEM: load_use_stall (stage 3e) holds a
  // load's immediate consumer in ID for one cycle so it picks the value
  // up from WB instead -- for a load in MEM, result_mem holds the
  // address, never selected.
  //
  // One-hot since stage 3m: rdata1_ex/rdata2_ex/alu_b_base_ex arrive
  // already zeroed when a bypass applies, and fwd*_wb_ex is only set when
  // the EX/MEM bypass isn't (see fwd1_wbo_id), so OR-ing the gated terms
  // is exactly the old priority mux.
  logic [31:0] result_mem;   // EX/MEM register, defined below
  logic [31:0] rdata1_ex_fwd, rdata2_ex_fwd;
  assign rdata1_ex_fwd = ({32{fwd1_mem_ex}} & result_mem) |
                         ({32{fwd1_wb_ex}}  & wdata_wb)   | rdata1_ex;
  assign rdata2_ex_fwd = ({32{fwd2_mem_ex}} & result_mem) |
                         ({32{fwd2_wb_ex}}  & wdata_wb)   | rdata2_ex;

  // ALU operand B: imm-or-rs2 was chosen in ID (alu_b_base_ex), so EX
  // only forwards -- the same one-hot form as operand A.
  logic [31:0] alu_b_ex;
  assign alu_b_ex = ({32{fwd2a_mem_ex}} & result_mem) |
                    ({32{fwd2a_wb_ex}}  & wdata_wb)   | alu_b_base_ex;

  // Dedicated forwarded-operand copies (DUP_CRITICAL, stage 3o) for the
  // two adders, each with its own select flops: the shared operands also
  // drive the barrel shifter (operand A bit k reaches up to 32 shifter
  // muxes; operand B's low bits are the shift amount), the logic ops, the
  // comparator and the RAS check, which left the adder's carry chain
  // starting behind a slow, heavily loaded AND-OR (0.73ns post-route).
  // Same values as rdata1_ex_fwd / alu_b_ex, computed again.
  logic [31:0] rdata1_add_ex, alu_b_add_ex, rdata1_agu_ex;
  if (DUP_CRITICAL) begin : g_fwd_dup
    logic [1:0] fsel_a_add, fsel_b_add, fsel_a_agu;
    keep_reg #(.W(2), .COPY(1)) u_fsel_a_add (
        .clk_i(clk_i), .en_i(1'b1), .d_i({fwd1_mem_id, fwd1_wbo_id}), .q_o(fsel_a_add));
    keep_reg #(.W(2), .COPY(2)) u_fsel_b_add (
        .clk_i(clk_i), .en_i(1'b1), .d_i({fwd2a_mem_id, fwd2a_wbo_id}), .q_o(fsel_b_add));
    keep_reg #(.W(2), .COPY(3)) u_fsel_a_agu (
        .clk_i(clk_i), .en_i(1'b1), .d_i({fwd1_mem_id, fwd1_wbo_id}), .q_o(fsel_a_agu));
    keep_fwd #(.COPY(1)) u_fwd_a_add (
        .sel_a_i(fsel_a_add[1]), .a_i(result_mem), .sel_b_i(fsel_a_add[0]), .b_i(wdata_wb),
        .c_i(rdata1_ex), .y_o(rdata1_add_ex));
    keep_fwd #(.COPY(2)) u_fwd_b_add (
        .sel_a_i(fsel_b_add[1]), .a_i(result_mem), .sel_b_i(fsel_b_add[0]), .b_i(wdata_wb),
        .c_i(alu_b_base_ex), .y_o(alu_b_add_ex));
    keep_fwd #(.COPY(3)) u_fwd_a_agu (
        .sel_a_i(fsel_a_agu[1]), .a_i(result_mem), .sel_b_i(fsel_a_agu[0]), .b_i(wdata_wb),
        .c_i(rdata1_ex), .y_o(rdata1_agu_ex));
  end else begin : g_fwd_shared
    assign rdata1_add_ex = rdata1_ex_fwd;
    assign alu_b_add_ex  = alu_b_ex;
    assign rdata1_agu_ex = rdata1_ex_fwd;
  end

  logic [31:0] pc_plus_imm_ex;
  assign pc_plus_imm_ex   = pc_ex + imm_ex;

  // The instruction's final (non-load) result, as one value so the
  // EX/MEM register holds a single forwardable result_mem. ex_alu.sv
  // folds the old ALU op mux and the pc+4/imm/pc+imm result mux into a
  // single one-hot AND-OR, with a Kogge-Stone adder for ADD/SUB/SLT/
  // SLTU (stage 3j); the select was decoded in ID.
  logic [31:0] result_ex;
  ex_alu #(.FAST(FAST_ADDERS)) u_ex_alu (
      .a_i           (rdata1_ex_fwd),
      .b_i           (alu_b_ex),
      .a_add_i       (rdata1_add_ex),
      .b_add_i       (alu_b_add_ex),
      .sub_i         (alu_sub_ex),
      .sel_i         (alu_sel_ex),
      .pc_plus_4_i   (pc_plus_4_ex),
      .imm_i         (imm_ex),
      .pc_plus_imm_i (pc_plus_imm_ex),
      .result_o      (result_ex)
  );

  // Dedicated branch comparator, computed directly from the forwarded
  // operands in parallel with (not behind) the shared ALU. Branches are
  // always register-register, so operand B is rdata2_ex_fwd, never imm.
  // cmp_nz_ex reproduces exactly what the old ALU-reuse path tested --
  // "is the SUB/SLT/SLTU result nonzero" -- i.e. a != b, a < b (signed),
  // or a < b (unsigned). An equivalent rewrite tried on the FPGA build
  // (2026-10-24) regressed there through placement effects; on ASIC the
  // path is logic-depth dominated, and an equality XOR/OR tree is
  // strictly shallower than a 32-bit subtract followed by a zero detect.
  //
  // The magnitude compare is plain `<`: measured in isolation through
  // OpenLane's DELAY 4 ABC script (2026-10-25), ABC's own comparator
  // mapping (1.39ns) beat both a Kogge-Stone carry-out (1.56ns) and a
  // dedicated (G,P) carry tree (1.47ns) -- a compare needs no sum bits,
  // so ABC has freedom an adder doesn't give it. Signed: if the signs
  // differ, a is less iff a is negative; otherwise the unsigned order is
  // the signed order.
  logic cmp_ltu, cmp_lt, cmp_nz_ex;
  assign cmp_ltu   = rdata1_ex_fwd < rdata2_ex_fwd;
  assign cmp_lt    = (rdata1_ex_fwd[31] ^ rdata2_ex_fwd[31]) ? rdata1_ex_fwd[31] : cmp_ltu;
  assign cmp_nz_ex = br_eq_ex ? (rdata1_ex_fwd != rdata2_ex_fwd) :
                     br_lt_ex ? cmp_lt : cmp_ltu;

  // mispredict_ex: taken = cmp_nz ^ taken_on_zero; mispredict = taken
  // != predict_taken = cmp_nz ^ (taken_on_zero ^ predict_taken), and the
  // parenthesized term was folded into br_invert_ex back in ID.
  // branch_ex forced to 0 on a bubble keeps this safely 0 then too.
  logic mispredict_ex;
  assign mispredict_ex = branch_ex && (cmp_nz_ex ^ br_invert_ex);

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
  // Dedicated address-generation adder (stage 3i): rs1 + imm, the only
  // thing loads, stores and JALR ever ask the ALU for (decoder.sv sets
  // alu_src_b=1 / ALU_ADD for exactly those three), so this is an exact
  // substitute for alu_result_ex in each of those uses. Taking it from
  // the main ALU meant the dmem address/wmask/byte-select pins and the
  // JALR target all inherited the ALU's worst path -- its 10-way op mux
  // also carries SLT (bit 0 depends on a full 32-bit compare) and the
  // shifts, and STA can't know a load never selects those. With its own
  // adder (and no operand-B mux in front), dmem only sees the low bits
  // it actually uses through a short carry chain.
  logic [31:0] agu_sum_ex;
  logic        agu_unused_cout;
  ks_adder #(.W(32), .FAST(FAST_ADDERS)) u_agu (
      .a_i   (rdata1_agu_ex),
      .b_i   (imm_ex),
      .cin_i (1'b0),
      .sum_o (agu_sum_ex),
      .cout_o(agu_unused_cout)
  );

  // Since ras_predict_id now requires imm == 0, a predicted return's
  // real target is {rs1[31:1], 1'b0}: the check is an equality compare
  // on the forwarded rs1, with no adder in front of it. Only meaningful
  // when ras_predict_ex is set (flush gates it that way).
  logic [31:0] jalr_target_ex;
  logic        ras_target_mismatch_ex;
  assign jalr_target_ex = {agu_sum_ex[31:1], 1'b0};
  assign ras_target_mismatch_ex = {rdata1_ex_fwd[31:1], 1'b0} != ras_target_ex;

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
  // taken (predicted not-taken), pc+4 if not (predicted taken). That
  // depends only on predict_taken_ex (a flop), not on the compare, so
  // the comparator stays out of the target mux entirely -- the target
  // is only consumed when flush fires, i.e. when outcome != prediction.
  assign flush = (jalr_ex && (!ras_predict_ex || ras_target_mismatch_ex)) || mispredict_ex;
  assign pc_redirect_target_ex =
      jalr_ex          ? jalr_target_ex :
      predict_taken_ex ? pc_plus_4_ex   :
                         pc_plus_imm_ex;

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
  // register only needs to carry what dmem itself doesn't. result_mem
  // (declared above, with the forwarding muxes) is the instruction's
  // final non-load value -- one register instead of five fields plus
  // the four MEM-stage control bits that used to select between them.
  logic        ld_res_mem;           // not a load: wdata_wb = result_mem
  logic [3:0]  ld_b0_mem, ld_sgn_b_mem;
  logic [2:0]  ld_b1_mem, ld_sgn_h_mem;
  logic        ld_hi_mem;

  // Load formatting, decode half (stage 3k): every byte-lane / sign /
  // load-vs-result select for the MEM-stage AND-OR (load_fmt.sv), from
  // EX values only -- size, signedness, and the AGU's two low address
  // bits (a 2-bit carry, so early) -- registered into MEM alongside the
  // access itself. This takes the decode off the SRAM read path, which
  // has only half a cycle (dout0 launches on the falling edge).
  logic        ld_res_ex;
  logic [3:0]  ld_b0_ex, ld_sgn_b_ex;
  logic [2:0]  ld_b1_ex, ld_sgn_h_ex;
  logic        ld_hi_ex;
  load_fmt_decode u_ld_dec (
      .is_load_i (mem_read_ex),
      .size_i    (mem_size_ex),
      .unsigned_i(mem_load_unsigned_ex),
      .off_i     (agu_sum_ex[1:0]),
      .b0_lane_o (ld_b0_ex),
      .b1_lane_o (ld_b1_ex),
      .hi_word_o (ld_hi_ex),
      .sgn_b_o   (ld_sgn_b_ex),
      .sgn_h_o   (ld_sgn_h_ex),
      .sel_res_o (ld_res_ex)
  );

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      reg_we_mem <= 1'b0;
    end else begin
      reg_we_mem <= reg_we_ex;
    end
  end

  // The load selects need no reset: they only matter when reg_we_wb is
  // set, exactly like result_mem.
  always_ff @(posedge clk_i) begin
    result_mem   <= result_ex;
    rd_mem       <= rd_ex;
    ld_res_mem   <= ld_res_ex;
    ld_b0_mem    <= ld_b0_ex;
    ld_b1_mem    <= ld_b1_ex;
    ld_hi_mem    <= ld_hi_ex;
    ld_sgn_b_mem <= ld_sgn_b_ex;
    ld_sgn_h_mem <= ld_sgn_h_ex;
  end

  // ======================== MEM stage ========================
  // addr_i/we_i/wdata_i/size_i driven straight from EX's combinational
  // outputs -- dmem's own internal register captures these on this
  // exact clock edge, becoming valid for the whole MEM cycle, aligned
  // with everything else above. wdata_i uses rdata2_ex_fwd, not plain
  // rdata2_ex (S-type keeps rs2 in the standard position, same as
  // core.sv) -- a store's value-to-write needs forwarding exactly like
  // any other use of a register value; addr_i (agu_sum_ex, the
  // dedicated rs1+imm adder) is forwarding-aware via rdata1_ex_fwd.
  // Only the raw word is used: the core formats loads itself (below).
  // rdata_o is left unconnected and its formatting logic optimized away.
  logic [31:0] dmem_word_mem;

  generate
    if (USE_SRAM_DMEM) begin : gen_dmem_sram
      dmem_sram u_dmem (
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
    end else begin : gen_dmem_ff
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

  // Load formatting, data half: one flat AND-OR from the raw word (and
  // result_mem for a non-load) under the selects decoded in EX. Exactly
  // the memories' own read table followed by sign/zero extension and
  // the old load-vs-result 2:1 (tb_load_fmt.sv checks every case).
  logic [31:0] wdata_mem;
  load_fmt u_ld_fmt (
      .word_i    (dmem_word_mem),
      .res_i     (result_mem),
      .b0_lane_i (ld_b0_mem),
      .b1_lane_i (ld_b1_mem),
      .hi_word_i (ld_hi_mem),
      .sgn_b_i   (ld_sgn_b_mem),
      .sgn_h_i   (ld_sgn_h_mem),
      .sel_res_i (ld_res_mem),
      .data_o    (wdata_mem)
  );

  // MEM/WB register. wdata_wb is the final writeback value, selected in
  // MEM and registered, so both the regfile write port and the WB-stage
  // forwarding path read it straight off a flop -- previously a 5-way
  // mux driven by WB-stage control bits (mem_read_wb etc.) sat at the
  // head of the dominant ASIC critical path. The load half of this mux
  // is on dmem's read path (dout launches at the SRAM's falling clock
  // edge, see dmem_sram.sv), which leaves half a cycle for dout ->
  // load_fmt's AND-OR -> setup; nothing else consumes dout in the same
  // cycle.
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      reg_we_wb <= 1'b0;
    end else begin
      reg_we_wb <= reg_we_mem;
    end
  end

  always_ff @(posedge clk_i) begin
    wdata_wb <= wdata_mem;
    rd_wb    <= rd_mem;
  end

  // ======================== WB stage ========================
  // Nothing left to compute here: the regfile writes wdata_wb/rd_wb
  // when reg_we_wb is set (see u_regfile in the ID stage).

  assign retired_o = reg_we_wb;
  assign pc_o       = pc;

endmodule
