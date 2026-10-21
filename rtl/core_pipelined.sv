`timescale 1ns / 1ps

// Stage 3b of this project's pipelining work (see docs/design-notes.md's
// 2026-10-17 "pipelining scope" entry for the full plan): adds early
// branch resolution on top of stage 3a's forwarding. Branches now
// resolve in ID instead of EX, via a second ALU instance (u_alu_id)
// reusing the exact same comparison decoder.sv already sets up
// (alu_src_b_o=0, alu_op_o=SUB/SLT/SLTU by funct3 -- see decoder.sv's
// OPCODE_BRANCH case) -- just fed from ID's own operands instead of
// EX's. Resolving one stage earlier halves the misprediction penalty
// for a taken branch: only ONE wrong-path instruction is ever in
// flight (whatever was in IF the cycle the branch was in ID) instead
// of two.
//
// JAL/JALR are deliberately NOT moved to ID this stage -- a real, not
// accidental, scope line. JAL needs no register at all (target =
// pc+imm) so moving it would be free, but JALR needs rs1, and giving
// it the same early-resolution treatment would mean forwarding into ID
// for JALR's target too, on top of what branches already need, for a
// smaller win than branches (less frequent in the riscv-arch-test data
// already measured this session). They keep resolving in EX exactly as
// stage 2/3a, via the unchanged flush/flush_d mechanism.
//
// Early resolution needs its OWN forwarding into ID (EX/MEM/WB
// producers feeding rdata1_id_fwd/rdata2_id_fwd), reusing the same
// fwd_value_mem/wdata_wb sources stage 3a already built for EX.
//
// REVISED 2026-10-18 (Phase 2, Fmax fix): originally this also forwarded
// from an EX-stage producer (the immediately preceding instruction) via
// a now-removed fwd_value_ex, with the EX-stage load case alone caught by
// a stall (stall_branch_on_ex_producer). Real Vivado place & route found the
// EX-stage forward was the single biggest contributor to a critical path
// that missed 100MHz by ~9.3ns: a load's value threading through dmem's
// extraction logic, through ANOTHER instruction's full EX-stage ALU
// computation (fwd_value_ex, same-cycle-fresh), into THIS branch's own
// comparator (u_alu_id), into the redirect logic, into the PC register
// -- three dependent instructions' worth of combinational logic (load,
// use, branch) resolving in a single cycle. Removing the EX-stage
// forward for branches entirely (now only MEM/WB producers forward into
// ID) cuts that chain at its deepest point. The stall that used to be
// load-specific (stall_branch_on_ex_producer) is now stall_branch_on_ex_producer
// -- ANY EX-stage producer feeding a branch's operand stalls one cycle,
// not just a load one, so the branch always resolves against a value at
// least one cycle old (MEM or WB), never a same-cycle-fresh EX result.
// This reuses the identical hold_i/pc_id-freeze stall mechanism
// unchanged -- only the trigger condition widened, not the plumbing.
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
  // note. flush/pc_redirect_target_ex: JAL/JALR, resolved in EX, same
  // as stage 2. flush_id/pc_redirect_target_id: branches, resolved in
  // ID this stage. stall_branch_on_ex_producer: the one residual case
  // early resolution can't forward around -- see header.
  logic        flush;
  logic        flush_d;
  logic [31:0] pc_redirect_target_ex;
  logic        flush_id;
  logic [31:0] pc_redirect_target_id;
  logic        stall_branch_on_ex_producer;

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

  // Priority: flush (JAL/JALR in EX -- older in program order than
  // anything ID currently holds) over flush_id (branch in ID) over
  // stall_branch_on_ex_producer over plain pc+4. If EX ever redirects, ID
  // is holding B's successor already discarded by that redirect, so
  // whatever ID's own branch-resolution logic concluded this cycle is
  // moot regardless -- this priority is what makes that safe to ignore.
  assign pc_next = flush                   ? pc_redirect_target_ex :
                    flush_id                 ? pc_redirect_target_id :
                    stall_branch_on_ex_producer   ? pc                     :
                    pc + 32'd4;

  // hold_i: only stall_branch_on_ex_producer freezes fetch now -- see
  // header for why this specific case can't be forwarded around.
  imem_pipelined #(.INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS)) u_imem (
      .clk_i  (clk_i),
      .hold_i (stall_branch_on_ex_producer),
      .addr_i (pc),
      .instr_o(instr_id)
  );

  // IF/ID register: just the PC value paired with instr_id above.
  // Gated by the same stall_branch_on_ex_producer as imem_pipelined's
  // hold_i -- stage 2 found the hard way that pc_id races ahead of a
  // frozen instr_id without this, corrupting exactly the kind of
  // pc-based arithmetic (here, the branch target pc_id+imm_id) this
  // stall exists to protect in the first place.
  logic [31:0] pc_id;
  always_ff @(posedge clk_i) begin
    if (!rst_ni) pc_id <= 32'b0;
    else if (!stall_branch_on_ex_producer) pc_id <= pc;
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
  // any of this module's own EX-stage/ID-stage forwarding paths catch
  // it -- by the time the consumer reaches EX (or, for branches, by
  // the time ID's own forwarding mux checks WB), the producer has
  // already fully drained past WB with nothing left to forward from.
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

  // Early branch resolution's own forwarding, into ID instead of EX --
  // see this module's header. Only a MEM producer forwards explicitly
  // here (fwd_value_mem, reusing stage 3a's own EX-stage forwarding
  // source unchanged) -- deliberately NOT an EX-stage producer, removed
  // 2026-10-18 (Phase 2, Fmax fix) for being the single biggest
  // contributor to a critical path that missed 100MHz by ~9.3ns (see
  // this module's header). Any branch whose operand comes from the
  // immediately preceding (EX-stage) instruction stalls instead --
  // stall_branch_on_ex_producer below -- rather than using that
  // producer's same-cycle-fresh result.
  //
  // REVISED 2026-10-22 (Fmax fix, round 2): there is deliberately no
  // separate WB-stage check here anymore -- it was a real redundancy,
  // not a second safety net. u_regfile's own BYPASS_EN=1 (see its own
  // instantiation above) already makes rdata1_id/rdata2_id equal
  // wdata_wb whenever reg_we_wb && rd_wb==rs1/rs2 && rd_wb!=0 -- the
  // exact same condition this mux used to check again, serially,
  // after the regfile's own bypass had already resolved it. Two
  // comparator+mux stages in series computing the identical condition
  // was pure wasted critical-path depth for this specific (ID-stage,
  // branch-only) consumer -- removing the outer, duplicate one is safe
  // specifically because rdata1_id/rdata2_id are the ONLY thing this
  // mux falls back to, so whatever BYPASS_EN already resolved is
  // exactly what falling through here produces too. This is NOT the
  // same as disabling BYPASS_EN itself, which stays on -- rdata1_id/
  // rdata2_id are also captured directly into rdata1_ex/rdata2_ex
  // further below, for the MAIN ALU's own operands, and BYPASS_EN's
  // own header explains a real bug (a producer whose WB-stage value
  // has nothing else left to forward from by the time a 3-apart
  // consumer needs it) that only the regfile's own bypass catches for
  // THAT path -- this mux's redundant copy of the same check was never
  // protecting anything the regfile wasn't already protecting first.
  logic [31:0] rdata1_id_fwd, rdata2_id_fwd;
  assign rdata1_id_fwd =
      (reg_we_mem && rd_mem != 5'd0 && rd_mem == rs1) ? fwd_value_mem :
                                                          rdata1_id;
  assign rdata2_id_fwd =
      (reg_we_mem && rd_mem != 5'd0 && rd_mem == rs2) ? fwd_value_mem :
                                                          rdata2_id;

  // stall_branch_on_ex_producer: branch_id needs rs1 and/or rs2
  // (decoder.sv always sets alu_src_b_o=0 for a branch -- register-
  // register compare, never an immediate), and the immediately
  // preceding instruction (still in EX) produces one of them --
  // ANY EX-stage producer, not just a load (widened 2026-10-18, Phase 2
  // Fmax fix -- see this module's header for why the EX-stage forward
  // this used to cover for non-load producers was removed instead of
  // kept). The branch simply waits one cycle for that producer to reach
  // MEM, where fwd_value_mem (already proven sufficient in stage 3a)
  // takes over -- same stall mechanism as before, just a wider trigger.
  //
  // Both this and flush_id below are gated by
  // !(flush || flush_d || flush_id_d): found the hard way (first with
  // flush/flush_d, 2026-10-18 CoreMark debugging found a second,
  // parallel gap with flush_id_d) that a wrong-path branch -- one
  // that's ALREADY being squashed because an older redirect landed on
  // it, whether that redirect was EX-resolved JAL/JALR (flush this
  // cycle, flush_d the cycle before) OR itself an ID-resolved branch
  // (flush_id_d: a flush_id one cycle before) -- still independently
  // evaluates its OWN branch condition using whatever (irrelevant)
  // operands it happens to have, and without this gate, its
  // flush_id/pc_redirect_target_id still overrides the REAL,
  // already-correct redirect on the very next cycle. The ID/EX bubble
  // (flush||flush_d||flush_id_d) already correctly suppresses this
  // instruction's own register-write side effects -- but that bubble
  // has no say over pc_next, which flush_id drives independently.
  // The flush_id_d gap specifically: CoreMark's core_list_mergesort
  // has two branches back-to-back (e.g. `bgtz s0,41c` immediately
  // followed by `blez s4,48c`) -- when the first one's flush_id fires,
  // the second one is still sitting in ID one cycle later (the same
  // one-cycle-in-flight gap flush/flush_d exists to cover for
  // EX-resolved redirects), independently evaluates true, and hijacks
  // pc_next to ITS OWN (wrong-path, irrelevant) target instead of
  // letting the first branch's real redirect land -- silently
  // skipping a loop iteration mid-merge-sort, corrupting data without
  // ever crashing or looping forever, the reason this took a full
  // retirement-sequence trace down to signal level to find.
  assign stall_branch_on_ex_producer =
      branch_id && reg_we_ex && rd_ex != 5'd0 &&
      (rd_ex == rs1 || rd_ex == rs2) && !(flush || flush_d || flush_id_d);

  // Second ALU instance, reusing decoder.sv's existing branch setup
  // (alu_src_b_o=0, alu_op_o=SUB/SLT/SLTU by funct3) a stage earlier
  // than before -- same comparison stage 2/3a did in EX, just fed from
  // ID's (forwarded) operands instead.
  logic [31:0] alu_result_id;
  alu u_alu_id (
      .a_i      (rdata1_id_fwd),
      .b_i      (rdata2_id_fwd),
      .op_i     (alu_op_id),
      .result_o (alu_result_id)
  );

  logic branch_taken_id;
  assign branch_taken_id = branch_id && (branch_taken_on_zero_id ? (alu_result_id == 32'b0) : (alu_result_id != 32'b0));

  // Gated by !stall_branch_on_ex_producer (while that stall holds, this
  // cycle's comparison may be using a not-yet-valid forwarded operand
  // -- the real resolution happens once the stall clears) and by
  // !(flush || flush_d || flush_id_d) -- see stall_branch_on_ex_producer's
  // own comment above for why a wrong-path branch's conclusion must
  // never be allowed to redirect pc_next, even though its
  // register-write side effects are already correctly suppressed by
  // the ID/EX bubble.
  assign flush_id = branch_taken_id && !stall_branch_on_ex_producer && !(flush || flush_d || flush_id_d);
  assign pc_redirect_target_id = pc_id + imm_id;

  // One wrong-path instruction when a branch resolves in ID (half of
  // stage 2's two, since resolution is a stage earlier): whatever's in
  // IF the same cycle flush_id fires, using the pre-redirect PC. It
  // isn't latched into ID/EX until the cycle after it reaches ID --
  // flush_id_d (declared with the EX-stage flush_d, used in the same
  // ID/EX bubble condition) is what squashes it there. Unlike stage
  // 2's EX-resolved flush, flush_id itself needs no immediate bubble
  // this cycle: ID still holds the branch itself when flush_id fires,
  // and a branch (reg_we_id=0 always) flowing through to EX unbubbled
  // is already as harmless as an explicit bubble would be.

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
  logic        mem_read_ex, mem_write_ex;
  logic [1:0]  mem_size_ex;
  logic        mem_load_unsigned_ex;

  // Bubble (force a NOP's control signals) on reset, on flush (JAL/
  // JALR in EX, this cycle's ID is its wrong-path successor), on
  // flush_d (one-cycle-delayed copy, for the instruction that was in
  // IF when flush fired), or on flush_id_d (branches resolved in ID
  // one stage earlier -- same role, one wrong-path instruction instead
  // of two, see flush_id's own declaration above for why no immediate,
  // un-delayed term is needed for it here). No data-hazard condition
  // -- forwarding replaces it entirely (stage 3a). branch_id/
  // branch_taken_on_zero_id no longer carried into EX at all: branches
  // fully resolve in ID now, nothing left for EX to do with one.
  always_ff @(posedge clk_i) begin
    if (!rst_ni || flush || flush_d || flush_id_d) begin
      reg_we_ex   <= 1'b0;
      mem_write_ex <= 1'b0;
      jal_ex      <= 1'b0;
      jalr_ex     <= 1'b0;
      lui_ex      <= 1'b0;
      auipc_ex    <= 1'b0;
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

  // Redirect whenever EX holds any JAL/JALR -- branches no longer
  // reach here at all (resolved in ID, see flush_id above). JALR's
  // target reuses alu_result_ex (rdata1_ex_fwd + imm_ex, decoder.sv
  // already sets the ALU up for exactly that) with bit 0 cleared, same
  // as core.sv's pc_next; JAL targets pc+imm.
  assign flush = jal_ex || jalr_ex;
  assign pc_redirect_target_ex = jalr_ex ? {alu_result_ex[31:1], 1'b0} : pc_plus_imm_ex;

  // One-cycle-delayed flush/flush_id: resolution happens in EX (JAL/
  // JALR, 2 stages after IF -- two wrong-path instructions, flush then
  // flush_d) or in ID (branches, 1 stage after IF -- one wrong-path
  // instruction, flush_id_d alone; flush_id's own declaration above
  // explains why no un-delayed term is needed for it in the ID/EX
  // bubble condition).
  logic flush_id_d;
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      flush_d    <= 1'b0;
      flush_id_d <= 1'b0;
    end else begin
      flush_d    <= flush;
      flush_id_d <= flush_id;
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
