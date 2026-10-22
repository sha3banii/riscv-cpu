`timescale 1ns / 1ps

// Stage 3c of this project's pipelining work: static branch
// prediction, replacing stages 3b/round-2's early-ID-resolution
// entirely. See docs/design-notes.md's 2026-10-22 entries for the
// full history this supersedes: round 1/2 trimmed early-ID-resolution's
// own critical path twice (real Fmax wins, +34%/+3.0%), a third attempt
// moved resolution to EX wholesale and was tested, measured, and
// reverted (worse on both Fmax AND cycle count -- a branch's result
// driving the PC the same cycle, with zero slack, is simply a bad fit
// for EX-stage forwarding's own timing). None of those three addressed
// the real, measured cost: with every branch resolving blind (no
// prediction), EVERY taken branch paid a bubble and ANY branch whose
// operand was still in EX paid a stall, regardless of how predictable
// that branch actually was -- 26.6% of all CoreMark cycles (17.3%
// bubble + 9.3% stall) were pure pipeline overhead, not real work same
// instruction mix core.sv itself executes in 93.1% of its own cycles.
//
// Real, measured CoreMark branch behavior (tb_coremark_pipelined.sv's
// own instrumentation, checked BEFORE committing to this restructure,
// not assumed): a trivial "backward branch (negative offset) predicts
// taken, forward predicts not-taken" static heuristic -- using
// instr_id[31], the B-type immediate's own sign bit, already available
// straight off decode with no operand/forwarding dependency at all --
// gets 75.0% of CoreMark's real (non-wrong-path) branches right. Loop
// back-edges dominate that count and are backward, so this catches the
// common "predict the loop keeps iterating" case cheaply.
//
// New structure: predict_taken_id (ID, this module, below) decides
// what to fetch immediately on decode -- no operand needed, so no
// stall. The branch itself flows through to EX like any other
// instruction (branch_ex/branch_taken_on_zero_ex/predict_taken_ex
// carried via the ID/EX register below), where it's VERIFIED using the
// same already-proven EX-stage forwarding (rdata1_ex_fwd/rdata2_ex_fwd)
// and the same main ALU every other EX-stage consumer uses --
// mispredict_ex (EX stage, below) is the only new combinational check,
// feeding the EXISTING flush/flush_d redirect mechanism unchanged
// (same 2-wrong-path-instruction bubble JAL/JALR already pays, now
// paid only on an actual misprediction instead of on every taken
// branch). Correctly predicted branches (the common case) cost zero
// bubble cycles; previously every taken branch cost one, unconditionally.
//
// The ID-stage speculative-fetch redirect (predict_taken_id ? pc_id+
// imm_id : pc_id+4, in pc_next below) is gated by !(flush||flush_d) --
// the exact same wrong-path-hijack bug class 2026-10-18's
// flush_id_d/CoreMark mergesort bug taught this project to always
// check for: without this gate, a wrong-path branch already being
// squashed by an OLDER EX-resolved redirect would still independently
// evaluate its own (irrelevant) prediction and hijack pc_next on the
// very next cycle, exactly as the original bug did for flush_id.
//
// Same core.sv is untouched and still the default everywhere else --
// this is a new, separate module so nothing already passing is at risk.
module core_pipelined #(
    parameter INIT_FILE = "progs/basic_test.hex",
    parameter int IMEM_DEPTH_WORDS = 256,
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
  // branches, all resolved/verified in EX -- see header.
  logic        flush;
  logic        flush_d;
  logic        predict_redirect_id_d;
  logic [31:0] pc_redirect_target_ex;
  // predict_taken_id: computed in the ID stage below (from branch_id/
  // imm_id, straight off decode -- no operand needed), used here in
  // pc_next. Declared early for a human reader; SystemVerilog itself
  // doesn't require it.
  logic        predict_taken_id;
  // predict_redirect_id: true exactly when pc_next below redirects
  // early, in ID, to pc_id+imm_id -- either a predicted-taken branch
  // (may be wrong; verified in EX, see mispredict_ex) or a JAL (always
  // taken, target needs no operand, so always right -- added once the
  // branch predictor's own bubble mechanism was already proven safe
  // for this exact "early redirect, one cycle before verification"
  // shape; JAL just never needs the verification step a branch does).
  // predict_redirect_id_d (declared with flush_d, registered one cycle
  // later) is needed for a real reason found by testing, not assumed:
  // even a CORRECTLY predicted taken branch (and, by the same logic,
  // JAL) has exactly one wrong-path instruction already in flight --
  // whatever pc+4 fetched the same cycle the redirecting instruction
  // was still being decoded, before the redirect could take effect the
  // following cycle. Unlike a misprediction (caught by flush/flush_d),
  // nothing was squashing this one, and it would silently flow through
  // to execution -- confirmed by riscv-arch-test hanging: a loop's own
  // counter-decrement got overwritten by its branch's wrong-path
  // fall-through instruction, which happened to also write the same
  // register, so the loop never terminated.
  logic        predict_redirect_id;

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

  // Priority: flush (JALR/mispredicted branch, resolved in EX -- older
  // in program order than anything ID currently holds) over the
  // ID-stage speculative-fetch redirect over plain pc+4. The
  // speculative redirect (predict_redirect_id, declared above) is
  // gated by !(flush||flush_d||predict_redirect_id_d) -- see its own
  // declaration for why: without this, a wrong-path branch or JAL
  // already being squashed by an older redirect (EX-resolved OR this
  // module's own ID-stage speculative one) would still independently
  // evaluate its own (irrelevant) prediction and hijack pc_next.
  // Only a predicted-TAKEN branch needs a special-cased redirect here
  // -- predicted-not-taken is already exactly what plain pc+4 produces
  // (pc_id+4 would equal pc itself under normal operation, since pc_id
  // lags pc by exactly one stage -- using it here would silently
  // freeze fetch instead of advancing it, a real bug found via
  // riscv-arch-test hanging on every branch test before this fix). JAL
  // is unconditional -- jal_id alone, no prediction to check.
  assign predict_redirect_id = (jal_id || (branch_id && predict_taken_id)) && !(flush || flush_d || predict_redirect_id_d);
  assign pc_next = flush ? pc_redirect_target_ex :
                    predict_redirect_id ? (pc_id + imm_id) :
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
  logic        mem_read_ex, mem_write_ex;
  logic [1:0]  mem_size_ex;
  logic        mem_load_unsigned_ex;

  // Bubble (force a NOP's control signals) on reset, on flush (JAL/
  // JALR/mispredicted branch in EX, this cycle's ID is its wrong-path
  // successor), on flush_d (one-cycle-delayed copy, for the
  // instruction that was in IF when flush fired) -- two wrong-path
  // instructions for any EX-resolved redirect, same as stage 2/3a --
  // or on predict_redirect_id_d (one-cycle-delayed copy of the
  // ID-stage speculative redirect; squashes the single wrong-path
  // instruction already in flight when a branch redirects on a
  // prediction, correct or not -- see predict_redirect_id's own
  // declaration near pc_next for the real bug this fixes). No
  // data-hazard condition -- forwarding replaces it entirely (stage
  // 3a), now covering branch verification too since it happens in EX
  // like everything else. branch_ex is included in the bubble's
  // forced-0 list so a bubbled branch can never spuriously mispredict.
  always_ff @(posedge clk_i) begin
    if (!rst_ni || flush || flush_d || predict_redirect_id_d) begin
      reg_we_ex   <= 1'b0;
      mem_write_ex <= 1'b0;
      jal_ex      <= 1'b0;
      jalr_ex     <= 1'b0;
      lui_ex      <= 1'b0;
      auipc_ex    <= 1'b0;
      branch_ex   <= 1'b0;
      mem_read_ex <= 1'b0;
    end else begin
      rdata1_ex               <= rdata1_id;
      rdata2_ex               <= rdata2_id;
      imm_ex                  <= imm_id;
      pc_ex                   <= pc_id;
      pc_plus_4_ex            <= pc_plus_4_id;
      rd_ex                   <= rd_id;
      rs1_ex                  <= rs1;
      rs2_ex                  <= rs2;
      reg_we_ex               <= reg_we_id;
      alu_src_b_ex            <= alu_src_b_id;
      alu_op_ex               <= alu_op_id;
      jal_ex                  <= jal_id;
      jalr_ex                 <= jalr_id;
      lui_ex                  <= lui_id;
      auipc_ex                <= auipc_id;
      branch_ex               <= branch_id;
      branch_taken_on_zero_ex <= branch_taken_on_zero_id;
      predict_taken_ex        <= predict_taken_id;
      mem_read_ex             <= mem_read_id;
      mem_write_ex            <= mem_write_id;
      mem_size_ex             <= mem_size_id;
      mem_load_unsigned_ex    <= mem_load_unsigned_id;
    end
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

  // Redirect whenever EX holds a JAL/JALR or a mispredicted branch --
  // a CORRECTLY predicted branch needs no redirect at all (fetch is
  // already on the right path). JALR's target reuses alu_result_ex
  // (rdata1_ex_fwd + imm_ex, decoder.sv already sets the ALU up for
  // exactly that) with bit 0 cleared, same as core.sv's pc_next. JAL
  // no longer reaches here at all -- see predict_redirect_id's own
  // declaration (ID stage, above) for why: JAL's target (pc+imm) needs
  // no operand and is unconditionally taken, so it gets the exact same
  // free early-ID redirect a correctly-predicted branch does, at zero
  // misprediction risk (unlike a branch, there's nothing to get wrong).
  // A mispredicted branch's correct target is whichever path the
  // speculative fetch did NOT take: pc+imm if the real outcome was
  // taken (predicted not-taken), pc+4 if not (predicted taken) -- the
  // only remaining non-JALR case once JAL moved to ID, so no separate
  // JAL fallback term is needed here any more.
  assign flush = jalr_ex || mispredict_ex;
  assign pc_redirect_target_ex =
      jalr_ex ? {alu_result_ex[31:1], 1'b0} :
                (branch_taken_actual_ex ? pc_plus_imm_ex : pc_plus_4_ex);

  // One-cycle-delayed flush: two wrong-path instructions for any
  // EX-resolved redirect (JAL/JALR/mispredicted branch alike), same as
  // stage 2/3a. predict_redirect_id_d: one-cycle-delayed copy of the
  // ID-stage speculative redirect (predict_redirect_id, declared near
  // pc_next) -- squashes the single wrong-path instruction that's
  // always already in flight when a predicted-taken branch redirects,
  // even when the prediction turns out correct. See that signal's own
  // declaration for the real bug this fixes.
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      flush_d                <= 1'b0;
      predict_redirect_id_d  <= 1'b0;
    end else begin
      flush_d                <= flush;
      predict_redirect_id_d  <= predict_redirect_id;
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

  dmem #(.DEPTH_BYTES(DMEM_DEPTH_BYTES)) u_dmem (
      .clk_i   (clk_i),
      .addr_i  (alu_result_ex),
      .we_i    (mem_write_ex),
      .wdata_i (rdata2_ex_fwd),
      .size_i  (mem_size_ex),
      .rdata_o (dmem_rdata_mem)
  );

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
