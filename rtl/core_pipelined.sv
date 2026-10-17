`timescale 1ns / 1ps

// Stage 3a of this project's pipelining work (see docs/design-notes.md's
// 2026-10-17 "pipelining scope" entry for the full plan): replaces
// stage 2's stall-only data-hazard handling with forwarding. EX/MEM and
// MEM/WB stage results are routed directly into the ALU's inputs, so a
// dependent instruction no longer has to wait for the regfile write to
// land -- stall_data_hazard and the hold_i/pc_id-freeze machinery it
// needed are gone entirely, not just unused.
//
// Perhaps-surprising result, specific to THIS core's memory design, not
// a general pipelining truth: there's no separate "load-use" stall
// needed either. The textbook load-use hazard exists because a typical
// pipeline's memory access completes partway through (or at the very
// end of) the MEM stage, so the loaded value isn't combinationally
// available until a further register (MEM/WB) latches it. Here,
// dmem.sv's read is ALREADY registered -- its address is presented
// during the producer's EX stage, and dmem's own internal register
// makes the data valid starting the very first cycle of MEM, with
// nothing further to wait for. A consumer one instruction behind is in
// EX exactly when the producer is in MEM, and load_data_mem (fed by
// fwd_value_mem below) is already stable by then. Forwarding from MEM
// stage covers loads exactly the same way it covers a plain ALU result.
//
// fwd_value_mem mirrors the WB-stage wdata_wb mux one stage earlier, so
// whichever of alu_result/load_data/pc_plus_4/imm/pc_plus_imm is
// actually this instruction's real result is what gets forwarded, not
// just alu_result (which would be wrong for a load, JAL/JALR, LUI, or
// AUIPC). WB-stage forwarding reuses wdata_wb directly, since that's
// already the exact same computation.
//
// Priority: EX/MEM forwarding wins over MEM/WB forwarding when both
// happen to match (a closer producer is more recent in program order
// than a farther one, so its value is the correct one to use).
//
// Control hazards unchanged from stage 2 for now (still EX-resolved,
// always-flush) -- early branch resolution is stage 3b, on top of this.
//
// Same core.sv is untouched and still the default everywhere else --
// this is a new, separate module so nothing already passing is at risk.
module core_pipelined #(
    parameter INIT_FILE = "progs/basic_test.hex",
    parameter int IMEM_DEPTH_WORDS = 256,
    parameter int DMEM_DEPTH_BYTES = 1024
) (
    input logic clk_i,
    input logic rst_ni
);

  // Flush/redirect signals -- declared here so pc_next (right below)
  // can use them; actually computed further down once the signals
  // they depend on exist (alu_result_ex/branch_taken_ex/jal_ex/
  // jalr_ex). SystemVerilog doesn't require declaration-before-use
  // within a module, but a human reader does, hence this note.
  logic        flush;
  logic        flush_d;
  logic [31:0] pc_redirect_target_ex;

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

  // flush/pc_redirect_target_ex are computed down in the EX stage
  // (need alu_result_ex, branch_taken_ex, etc.) -- declared here,
  // ahead of their use, since SystemVerilog nets don't need forward
  // declarations but a reader does need to know these exist before
  // reaching this assign.
  assign pc_next = flush ? pc_redirect_target_ex : pc + 32'd4;

  // hold_i tied off: no stall condition exists in this stage (see
  // header) -- imem_pipelined's own registered fetch latency is the
  // only latency involved, nothing extra to freeze for.
  imem_pipelined #(.INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS)) u_imem (
      .clk_i  (clk_i),
      .hold_i (1'b0),
      .addr_i (pc),
      .instr_o(instr_id)
  );

  // IF/ID register: just the PC value paired with instr_id above --
  // both captured off the same `pc`, on the same clock edge, so they
  // stay correctly matched to the same instruction. (Stage 2 needed an
  // extra hold condition here to stay in lockstep with a stall; with
  // no stall condition left, that's gone too.)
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

  // BYPASS_EN=0: no same-cycle write-then-read forwarding yet -- a
  // write from WB and a read from ID to the same register in the same
  // cycle sees the OLD value. Deliberately wrong for a tightly-spaced
  // dependency (that's exactly what stage 2's hazard handling fixes);
  // harmless for this stage's hazard-free-by-construction test program.
  regfile #(.BYPASS_EN(1'b0)) u_regfile (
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
  logic        branch_ex_r, branch_taken_on_zero_ex;
  logic        jal_ex, jalr_ex, lui_ex, auipc_ex;
  logic        mem_read_ex, mem_write_ex;
  logic [1:0]  mem_size_ex;
  logic        mem_load_unsigned_ex;

  // Bubble (force a NOP's control signals) on reset, on a flush (this
  // cycle's ID holds a wrong-path instruction -- the branch/jump's
  // immediate successor), or on flush_d (last cycle's IF, now in ID,
  // is ALSO wrong-path). No data-hazard condition anymore -- forwarding
  // replaces it entirely (see header). Only the signals that could
  // cause a side effect need forcing to 0 -- rdata1_ex/imm_ex/etc are
  // harmless garbage when nothing downstream acts on them.
  always_ff @(posedge clk_i) begin
    if (!rst_ni || flush || flush_d) begin
      reg_we_ex   <= 1'b0;
      mem_write_ex <= 1'b0;
      branch_ex_r <= 1'b0;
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
      branch_ex_r             <= branch_id;
      branch_taken_on_zero_ex <= branch_taken_on_zero_id;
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
  logic        alu_is_zero_ex;
  logic        branch_taken_ex;
  logic [31:0] pc_plus_imm_ex;

  assign alu_b_ex = alu_src_b_ex ? imm_ex : rdata2_ex_fwd;

  alu u_alu (
      .a_i      (rdata1_ex_fwd),
      .b_i      (alu_b_ex),
      .op_i     (alu_op_ex),
      .result_o (alu_result_ex)
  );

  assign alu_is_zero_ex   = (alu_result_ex == 32'b0);
  assign branch_taken_ex  = branch_ex_r && (branch_taken_on_zero_ex ? alu_is_zero_ex : !alu_is_zero_ex);
  assign pc_plus_imm_ex   = pc_ex + imm_ex;

  // Redirect whenever EX holds a taken branch or any JAL/JALR --
  // JAL/JALR are unconditional, so jal_ex/jalr_ex alone (no taken
  // check) is enough for them. JALR's target reuses alu_result_ex
  // (rdata1_ex + imm_ex, decoder.sv already sets the ALU up for
  // exactly that) with bit 0 cleared, same as core.sv's pc_next;
  // branch/JAL both target pc+imm.
  assign flush = branch_taken_ex || jal_ex || jalr_ex;
  assign pc_redirect_target_ex = jalr_ex ? {alu_result_ex[31:1], 1'b0} : pc_plus_imm_ex;

  // One-cycle-delayed flush: resolution happens in EX, 2 stages after
  // IF, so TWO wrong-path instructions are already in flight when a
  // redirect is decided -- whatever's in ID this cycle (flush) and
  // whatever was in IF last cycle, now entering ID this cycle but not
  // yet latched into ID/EX until NEXT cycle (flush_d, checked then).
  always_ff @(posedge clk_i) begin
    if (!rst_ni) flush_d <= 1'b0;
    else flush_d <= flush;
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

endmodule
