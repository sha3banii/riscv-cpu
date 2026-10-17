`timescale 1ns / 1ps

// Stage 2 of this project's pipelining work (see docs/design-notes.md's
// 2026-10-17 "pipelining scope" entry for the full plan): adds
// stall-only hazard handling on top of stage 1's plain IF/ID/EX/MEM/WB
// staging -- correctness over performance, matching how every other
// phase of this project has proved a simple version before optimizing.
//
// Data hazards (including load-use -- see below): stall_data_hazard
// compares the ID-stage instruction's rs1/rs2 against the destination
// register of every instruction still in flight (EX, MEM, or WB, i.e.
// anything that hasn't yet actually written the regfile) and holds
// the ID-stage instruction in place, injecting a bubble into EX, for
// as many cycles as it takes for the producer to drain past WB.
// regfile.sv's BYPASS_EN=0 means a WB-stage write during cycle T is
// only visible to a read starting cycle T+1 -- confirmed directly
// from its read assignment (plain reg_out[raddr], no same-cycle
// forwarding term) before relying on it here.
//
// There's deliberately no separate "load-use" case: with no
// forwarding at all yet, a load and a plain ALU op become visible to
// the regfile at the exact same relative cycle (5 stages after their
// own IF), so the same uniform stall rule already covers both. Load-
// use only becomes a DISTINCT case once forwarding exists (stage 3) --
// forwarding can resolve a regular ALU-result dependency immediately,
// but a load's value genuinely isn't ready until MEM finishes, one
// cycle later than an ALU result's end-of-EX availability, so it
// keeps needing its own one-cycle stall even then.
//
// Control hazards: all branches/jumps resolve in EX (reusing the ALU,
// same as before -- no early resolution yet, that's stage 3) and
// always flush on redirect, regardless of whether the branch was
// actually mispredicted in the sense of costing anything cheaper --
// simplest correct approach, not the fastest one. Because resolution
// happens 2 stages after IF, both the instruction currently in ID
// (this cycle) and the one that was in IF last cycle (now about to
// enter ID) are wrong-path and need squashing -- flush handles the
// first, the one-cycle-delayed flush_d handles the second.
//
// Expect this stage to be CORRECT but SLOWER than the single-cycle
// core.sv on anything with real dependencies or branches -- stalling
// is the "prove it's right" step; stage 3's forwarding is what's
// supposed to recover (and ideally surpass) single-cycle performance.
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

  // Hazard/flush signals -- declared here so pc_next (right below) can
  // use them; actually computed further down once the signals they
  // depend on exist (rd_mem/rd_wb for stall_data_hazard; alu_result_ex/
  // branch_taken_ex/jal_ex/jalr_ex for flush/pc_redirect_target_ex).
  // SystemVerilog doesn't require declaration-before-use within a
  // module, but a human reader does, hence this note.
  logic        flush;
  logic        flush_d;
  logic        stall_data_hazard;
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

  // flush/stall_data_hazard/pc_redirect_target_ex are computed down in
  // the EX stage (need alu_result_ex, branch_taken_ex, etc.) -- declared
  // here, ahead of their use, since SystemVerilog nets don't need
  // forward declarations but a reader does need to know these exist
  // before reaching this assign.
  assign pc_next = flush             ? pc_redirect_target_ex :
                    stall_data_hazard ? pc                    :
                    pc + 32'd4;

  imem_pipelined #(.INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS)) u_imem (
      .clk_i  (clk_i),
      .hold_i (stall_data_hazard),
      .addr_i (pc),
      .instr_o(instr_id)
  );

  // IF/ID register: just the PC value paired with instr_id above.
  // Must be held in lockstep with instr_id's own hold (imem_pipelined's
  // hold_i) during a stall -- found the hard way: pc freezes at the
  // CURRENT cycle's value the moment a stall is detected, but by then
  // IF has already moved pc past the stalled instruction's own address
  // (fetch runs one stage ahead of the hazard check that triggers the
  // stall). Without this same hold, pc_id would race ahead to that
  // already-fetched-next-instruction's address while instr_id correctly
  // stays frozen on the stalled instruction -- corrupting any branch
  // target / JAL/JALR return address computed from pc_id for whatever
  // instruction is actually stalled.
  logic [31:0] pc_id;
  always_ff @(posedge clk_i) begin
    if (!rst_ni) pc_id <= 32'b0;
    else if (!stall_data_hazard) pc_id <= pc;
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
  logic [31:0] rdata1_ex, rdata2_ex, imm_ex, pc_ex, pc_plus_4_ex;
  logic [4:0]  rd_ex;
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
  // immediate successor), on flush_d (last cycle's IF, now in ID, is
  // ALSO wrong-path), or on a data hazard (ID's instruction isn't
  // ready to proceed yet -- held in place via pc_next/pc_id above,
  // this is what keeps it from prematurely entering EX in the
  // meantime). Only the signals that could cause a side effect need
  // forcing to 0 -- rdata1_ex/imm_ex/etc are harmless garbage when
  // nothing downstream acts on them.
  always_ff @(posedge clk_i) begin
    if (!rst_ni || flush || flush_d || stall_data_hazard) begin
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
  logic [31:0] alu_b_ex, alu_result_ex;
  logic        alu_is_zero_ex;
  logic        branch_taken_ex;
  logic [31:0] pc_plus_imm_ex;

  assign alu_b_ex = alu_src_b_ex ? imm_ex : rdata2_ex;

  alu u_alu (
      .a_i      (rdata1_ex),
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

  // Data hazard (covers load-use too -- see header): stall whenever ID's
  // rs1/rs2 matches a still-in-flight destination register (anything in
  // EX, MEM, or WB that hasn't actually written the regfile yet). x0 is
  // excluded since writing it is architecturally a no-op (regfile.sv
  // ties it off entirely -- see its own gen_regs[0] special case), never
  // a real hazard.
  assign stall_data_hazard =
      (reg_we_ex  && rd_ex  != 5'd0 && (rd_ex  == rs1 || rd_ex  == rs2)) ||
      (reg_we_mem && rd_mem != 5'd0 && (rd_mem == rs1 || rd_mem == rs2)) ||
      (reg_we_wb  && rd_wb  != 5'd0 && (rd_wb  == rs1 || rd_wb  == rs2));

  // ======================== MEM stage ========================
  // addr_i/we_i/wdata_i/size_i driven straight from EX's combinational
  // outputs (rdata2_ex is the store's data -- S-type always keeps rs2
  // in the standard position, same as core.sv) -- dmem's own internal
  // register captures these on this exact clock edge, becoming valid
  // for the whole MEM cycle, aligned with everything else above.
  logic [31:0] dmem_rdata_mem;

  dmem #(.DEPTH_BYTES(DMEM_DEPTH_BYTES)) u_dmem (
      .clk_i   (clk_i),
      .addr_i  (alu_result_ex),
      .we_i    (mem_write_ex),
      .wdata_i (rdata2_ex),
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
