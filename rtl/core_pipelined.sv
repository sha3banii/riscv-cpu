`timescale 1ns / 1ps

// Stage 1 of this project's pipelining work (see docs/design-notes.md's
// 2026-10-17 "pipelining scope" entry for the full plan): a real 5-stage
// IF/ID/EX/MEM/WB structure with pipeline registers at every boundary,
// but DELIBERATELY NO HAZARD HANDLING YET -- no stalls for data or
// load-use hazards, no flush for control hazards, no forwarding. This
// is intentional, not an oversight: the goal of this stage is to prove
// the basic staging/signal-threading is wired correctly before adding
// hazard logic on top of it, matching how this whole project has
// always proved one piece at a time.
//
// Direct consequence: this core is only correct on a hazard-free
// instruction stream (no branch/jump at all yet -- PC always just
// advances by 4, see pc_next below -- and enough independent
// instructions between any register write and its later read; see
// sim/progs/pipeline_stage1_test.hex / the matching testbench for
// exactly how much separation that requires). Branches/jumps are fully
// DECODED and their target/taken values computed in EX, but nothing
// uses them to redirect the PC yet -- wiring that without the matching
// flush logic would be worse than not wiring it at all (silently wrong
// instead of simply absent). Stage 2 adds stalling (data, load-use,
// control) together; stage 3 adds forwarding + early branch resolution.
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

  // No redirect yet (see header) -- always sequential. jal_ex/jalr_ex/
  // branch_taken_ex exist below (computed, unused) purely so stage 2
  // can wire them into this mux without restructuring anything else.
  assign pc_next = pc + 32'd4;

  imem_pipelined #(.INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS)) u_imem (
      .clk_i  (clk_i),
      .addr_i (pc),
      .instr_o(instr_id)
  );

  // IF/ID register: just the PC value paired with instr_id above --
  // both captured off the same `pc`, on the same clock edge, so they
  // stay correctly matched to the same instruction.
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

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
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
  // branch_taken_ex: computed now so stage 2 can wire it into pc_next
  // without restructuring this stage again, but genuinely unused until
  // then -- see this module's header for why that's deliberate.
  /* verilator lint_off UNUSEDSIGNAL */
  logic        branch_taken_ex;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [31:0] pc_plus_imm_ex;

  assign alu_b_ex = alu_src_b_ex ? imm_ex : rdata2_ex;

  alu u_alu (
      .a_i      (rdata1_ex),
      .b_i      (alu_b_ex),
      .op_i     (alu_op_ex),
      .result_o (alu_result_ex)
  );

  // Computed but not yet used to redirect fetch -- see header.
  assign alu_is_zero_ex   = (alu_result_ex == 32'b0);
  assign branch_taken_ex  = branch_ex_r && (branch_taken_on_zero_ex ? alu_is_zero_ex : !alu_is_zero_ex);
  assign pc_plus_imm_ex   = pc_ex + imm_ex;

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
