`timescale 1ns / 1ps

// Wires fetch -> decode -> register read -> execute -> writeback into a
// mostly-single-cycle core: every instruction except a LOAD completes in
// one clock cycle. LOADs take two — dmem.sv's read is registered (one
// cycle of latency, matching how real SRAM behaves, confirmed against
// an actual OpenRAM sky130 macro's model — see rtl/dmem_sram.sv), so a
// load's result isn't ready until the cycle after its address is
// issued. load_wait/load_stall below is the first real stall in this
// core: everything before this always advanced the PC and wrote back
// every single cycle, no exceptions.
//
// Supports what decoder.sv supports: R-type/I-type ALU instructions,
// B-type branches, JAL/JALR jumps, LOAD/STORE, and LUI/AUIPC.
module core #(
    parameter INIT_FILE = "progs/basic_test.hex",  // passed through to imem
    // 0 (default): dmem.sv, the flip-flop array -- used for simulation
    // and FPGA, where there's no real hard-macro SRAM to instantiate.
    // 1: dmem_sram.sv, the real sky130 SRAM macro wrapper -- the actual
    // ASIC target. Same external interface either way (see dmem_sram.sv's
    // own header for the two real differences: natural alignment
    // required, one extra cycle of load latency -- core.sv's load_wait
    // already accounts for that, not size-specific).
    parameter USE_SRAM_DMEM = 0,
    // Pass-through overrides for imem.sv/dmem.sv's own depth parameters.
    // Defaults match imem.sv/dmem.sv's own defaults (1KB each) -- every
    // existing testbench relies on that and is untouched by adding
    // these. Only used with USE_SRAM_DMEM=0 (dmem_sram.sv has no depth
    // parameter at all; its capacity is fixed by the real macro).
    // Needed for riscv-arch-test's self-checking ELFs, whose compiled
    // code and baked-in signature data are far bigger than this core's
    // real 1KB/1KB targets -- see riscv-arch-test-config/link.ld.
    parameter int IMEM_DEPTH_WORDS = 256,
    parameter int DMEM_DEPTH_BYTES = 1024
) (
    input logic clk_i,
    input logic rst_ni,
    // Debug-only outputs, not part of this core's real architectural
    // interface: a synthesis top level (fpga_top.sv) needs some
    // observable effect to keep this core's logic from being proven
    // dead and deleted (see fpga_top.sv's header). Hierarchical dot-
    // access to these same internal signals from a sibling module
    // (the first thing tried) isn't reliably synthesizable in Yosys's
    // SV frontend -- it silently resolved to a 1-bit implicit wire
    // instead of erroring, which is worse than just not working.
    // Plain output ports are the portable way to do this.
    output logic        retired_o,
    output logic [31:0] pc_o
);

  logic [31:0] pc, pc_next;
  logic [31:0] instr;

  logic [4:0]  rs1, rs2, rd;
  logic [31:0] imm;
  logic        reg_we;
  logic        alu_src_b;
  logic [3:0]  alu_op;
  logic        branch;
  logic        branch_taken_on_zero;
  logic        jal;
  logic        jalr;
  logic        lui;
  logic        auipc;
  logic        mem_read;
  logic        mem_write;
  logic [1:0]  mem_size;
  logic        mem_load_unsigned;

  logic [31:0] rdata1, rdata2;
  logic [31:0] alu_b;
  logic [31:0] alu_result;
  logic        alu_is_zero;
  logic        branch_taken;
  logic [31:0] pc_plus_4;
  logic [31:0] pc_plus_imm;
  logic [31:0] dmem_rdata;
  logic [31:0] load_data;
  logic        load_wait;
  logic        load_stall;

  // --- Fetch ---
  // The PC register is just a 32-bit d_ff, always enabled: it always
  // loads pc_next on the clock edge.
  d_ff #(.WIDTH(32)) u_pc (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .we_i   (1'b1),
      .d_i    (pc_next),
      .q_o    (pc)
  );

  // load_wait: 1 for exactly the cycle after a load's address was first
  // issued. The SAME load instruction is still sitting at pc (pc hasn't
  // advanced), so it gets fetched and decoded a second time — mem_read
  // is 1 again, but now load_wait is 1 too, so load_stall (below) is 0
  // and this second pass is the one that actually completes. Nothing
  // needs to be latched to make this work: re-decoding the same
  // instruction a cycle later is cheap and gives the same rs1/rs2/imm
  // for free.
  //
  // load_stall=1 means "this is the first cycle of a load; the data
  // isn't back yet" — hold the PC and suppress this instruction's own
  // (not-yet-ready) register write.
  assign load_stall = mem_read && !load_wait;

  d_ff #(.WIDTH(1)) u_load_wait (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .we_i   (1'b1),
      .d_i    (load_stall),
      .q_o    (load_wait)
  );

  // branch_taken decides between the two possible next-PC sources for a
  // branch; see the comment above u_decoder for why the zero-check's
  // sense flips between the SUB-based and SLT-based branch comparisons.
  assign alu_is_zero  = (alu_result == 32'b0);
  assign branch_taken = branch && (branch_taken_on_zero ? alu_is_zero : !alu_is_zero);
  assign pc_plus_4     = pc + 32'd4;
  // Same adder JAL/branch targets need; AUIPC's writeback (below) reuses
  // it too, since "pc + imm" is exactly what AUIPC computes — just
  // written to rd instead of becoming the next PC.
  assign pc_plus_imm   = pc + imm;

  // Five possible next-PC sources, in priority order: a load still
  // waiting on its data holds the PC in place (re-fetching itself next
  // cycle). Otherwise, JALR's target is (rs1+imm) with bit 0 cleared —
  // already sitting in alu_result, since decoder.sv set the ALU up to
  // compute exactly that sum. JAL and a taken branch both target pc+imm
  // (just a different imm_o, already selected correctly by decoder.sv
  // based on opcode). Otherwise, the ordinary pc+4.
  assign pc_next = load_stall           ? pc                       :
                   jalr                 ? {alu_result[31:1], 1'b0} :
                   (jal || branch_taken) ? pc_plus_imm              :
                   pc_plus_4;

  imem #(.INIT_FILE(INIT_FILE), .DEPTH_WORDS(IMEM_DEPTH_WORDS)) u_imem (
      .addr_i  (pc),
      .instr_o (instr)
  );

  // --- Decode ---
  decoder u_decoder (
      .instr_i                (instr),
      .rs1_o                  (rs1),
      .rs2_o                  (rs2),
      .rd_o                   (rd),
      .imm_o                  (imm),
      .reg_we_o               (reg_we),
      .alu_src_b_o            (alu_src_b),
      .alu_op_o               (alu_op),
      .branch_o               (branch),
      .branch_taken_on_zero_o (branch_taken_on_zero),
      .jal_o                  (jal),
      .jalr_o                 (jalr),
      .lui_o                  (lui),
      .auipc_o                (auipc),
      .mem_read_o             (mem_read),
      .mem_write_o            (mem_write),
      .mem_size_o             (mem_size),
      .mem_load_unsigned_o    (mem_load_unsigned)
  );

  // --- Register read (and, at the bottom of this same cycle, writeback) ---
  // BYPASS_EN=0: read and write both belong to the SAME instruction in a
  // single-cycle core (no pipeline overlap), so there is no hazard to
  // forward around here — and forwarding would create a combinational
  // loop through alu_result whenever rd==rs1/rs2. See rtl/regfile.sv.
  regfile #(.BYPASS_EN(1'b0)) u_regfile (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      // load_stall=1 means this load's data isn't back yet — the
      // decoded reg_we=1 is real, but premature; suppress it for this
      // one cycle. The second pass through the same instruction (once
      // load_wait=1) has load_stall=0, and that's when the write lands.
      .we_i     (reg_we && !load_stall),
      .waddr_i  (rd),
      // JAL/JALR write the return address (pc+4); LUI writes the
      // decoded immediate directly; AUIPC writes pc+imm. None of these
      // three go through the ALU's result — for JAL/LUI the ALU is
      // simply unused, and for JALR/AUIPC it's busy computing a
      // different sum (JALR's own jump target) or isn't the right
      // operand source at all (AUIPC/LUI have no real rs1 to feed
      // rdata1 — see decoder.sv's header comment).
      .wdata_i  ((jal || jalr) ? pc_plus_4   :
                 lui            ? imm         :
                 auipc          ? pc_plus_imm :
                 mem_read       ? load_data   :
                                  alu_result),
      .raddr1_i (rs1),
      .rdata1_o (rdata1),
      .raddr2_i (rs2),
      .rdata2_o (rdata2)
  );

  // --- Execute ---
  // alu_src_b_o picks the ALU's b operand: rs2's register value for
  // R-type, or the decoded immediate for I-type.
  assign alu_b = alu_src_b ? imm : rdata2;

  alu u_alu (
      .a_i      (rdata1),
      .b_i      (alu_b),
      .op_i     (alu_op),
      .result_o (alu_result)
  );

  // --- Memory ---
  // Effective address (rs1+imm) is alu_result — decoder.sv already set
  // the ALU up to compute exactly that for both LOAD and STORE. The
  // value a store writes is always rs2 (S-type keeps rs2 in the
  // standard position), never the ALU's result.
  generate
    if (USE_SRAM_DMEM) begin : gen_dmem_sram
      dmem_sram u_dmem (
          .clk_i   (clk_i),
          .addr_i  (alu_result),
          .we_i    (mem_write),
          .wdata_i (rdata2),
          .size_i  (mem_size),
          .rdata_o (dmem_rdata)
      );
    end else begin : gen_dmem_ff
      dmem #(.DEPTH_BYTES(DMEM_DEPTH_BYTES)) u_dmem (
          .clk_i   (clk_i),
          .addr_i  (alu_result),
          .we_i    (mem_write),
          .wdata_i (rdata2),
          .size_i  (mem_size),
          .rdata_o (dmem_rdata)
      );
    end
  endgenerate

  // dmem returns raw, zero-filled bits; whether a load sign-extends
  // (LB/LH) or zero-extends (LBU/LHU) is an ISA-level decision decoder.sv
  // already made (mem_load_unsigned), not something memory itself knows.
  always_comb begin
    case (mem_size)
      2'b00: load_data = mem_load_unsigned ? {24'b0, dmem_rdata[7:0]}
                                            : {{24{dmem_rdata[7]}}, dmem_rdata[7:0]};
      2'b01: load_data = mem_load_unsigned ? {16'b0, dmem_rdata[15:0]}
                                            : {{16{dmem_rdata[15]}}, dmem_rdata[15:0]};
      default: load_data = dmem_rdata;  // word: already the full 32 bits
    endcase
  end

  // --- Writeback ---
  // alu_result/load_data/pc_plus_4 and reg_we already feed regfile's
  // write port above (wdata_i, we_i) — writeback isn't a separate step
  // in time here, it's just where this single cycle's combinational
  // chain ends up.

  assign retired_o = !load_stall;
  assign pc_o       = pc;

endmodule
