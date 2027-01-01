`timescale 1ns / 1ps

// Decodes R-type, I-type ALU, B-type (branch), JAL/JALR (jump),
// LOAD/STORE, and U-type (LUI/AUIPC) instructions. Any other opcode
// falls into the default case below, which holds every *_o control
// flag low. That is deliberate, not an oversight — it means the core
// will do nothing (not something wrong) when it meets an instruction
// it doesn't understand yet.
//
// LUI/AUIPC need their own writeback path in the core, not the ALU's:
// U-type has no rs1 field at all (instr_i[19:15] is part of the
// immediate here, not a register number), so letting the ALU use
// rdata1 as its "a" operand the way JALR/LOAD/STORE do would read a
// garbage register. the core instead writes imm_o directly for LUI,
// and pc+imm_o for AUIPC — see lui_o/auipc_o below.
//
// Branches reuse the ALU rather than a dedicated comparator: BEQ/BNE map
// to ALU_SUB (equal <=> result is zero), BLT/BGE to ALU_SLT, and
// BLTU/BGEU to ALU_SLTU (result is 0 or 1; nonzero means "true"). See
// branch_taken_on_zero_o below for how the taken/not-taken decision
// reads that result.
//
// JALR's jump target (rs1 + imm) reuses the ALU too — it's exactly the
// same ADD an ordinary I-type instruction would do, so alu_src_b_o/
// alu_op_o are set the same way as ADDI. JAL needs no ALU at all (its
// target is pc + imm, independent of any register) — the core computes
// both jump targets, this module only decodes which case applies.
//
// LOAD/STORE's effective address (rs1 + imm) is the exact same ADD
// again — a third reuse of the same ALU path. mem_size_o is passed
// straight through from funct3[1:0], since LB/LH/LW (and SB/SH/SW)
// already encode byte/halfword/word in exactly that position — no
// translation needed, see rtl/dmem.sv's size_i.
module decoder (
    input  logic [31:0] instr_i,

    output logic [4:0]  rs1_o,
    output logic [4:0]  rs2_o,
    output logic [4:0]  rd_o,
    output logic [31:0] imm_o,

    output logic        reg_we_o,     // 1 = this instruction writes rd
    output logic        alu_src_b_o,  // 0 = ALU b operand is rs2, 1 = imm_o
    output logic [3:0]  alu_op_o,     // matches rtl/alu.sv's op_i encoding

    output logic        branch_o,               // 1 = this is a branch
    output logic        branch_taken_on_zero_o,  // 1 = taken when ALU result
                                                  // is zero, 0 = taken when
                                                  // nonzero (meaningless
                                                  // when branch_o is 0)

    output logic        jal_o,   // 1 = JAL  (target = pc + imm_o)
    output logic        jalr_o,  // 1 = JALR (target = alu_result with
                                  // bit 0 cleared; alu_result = rs1+imm_o)

    output logic        lui_o,    // 1 = LUI   (writes imm_o into rd)
    output logic        auipc_o,  // 1 = AUIPC (writes pc+imm_o into rd)

    output logic        mem_read_o,          // 1 = this is a load
    output logic        mem_write_o,         // 1 = this is a store
    output logic [1:0]  mem_size_o,          // 00=byte, 01=half, 10=word
    output logic        mem_load_unsigned_o  // 1 = zero-extend (LBU/LHU),
                                              // 0 = sign-extend (meaningless
                                              // when mem_read_o is 0)
);

  // These five bit positions are fixed across every RV32I instruction
  // format, so they can be pulled out unconditionally, before we even know
  // which format this instruction is.
  logic [6:0] opcode;
  logic [2:0] funct3;
  logic       funct7_bit5;  // instr_i[30]: ADD/SUB and SRL/SRA share
                             // everything except this one bit.

  assign opcode      = instr_i[6:0];
  assign rd_o        = instr_i[11:7];
  assign funct3      = instr_i[14:12];
  assign rs1_o       = instr_i[19:15];
  assign rs2_o       = instr_i[24:20];
  assign funct7_bit5 = instr_i[30];

  // I-type immediate: sign-extend the 12-bit field at instr_i[31:20].
  // For SLLI/SRLI/SRAI this also happens to land the correct 5-bit shift
  // amount in imm_o[4:0] — alu.sv already masks shifts to b_i[4:0], so no
  // separate shift-immediate decode is needed. Meaningless (but harmless)
  // for R-type, same as before.
  logic [31:0] imm_itype;
  assign imm_itype = {{20{instr_i[31]}}, instr_i[31:20]};

  // B-type immediate: the bits are scattered across the instruction
  // (rs1/rs2/funct3/opcode stay in the same positions as every other
  // format, so the immediate gets split into whatever's left over).
  // instr_i[31]=imm[12], instr_i[7]=imm[11], instr_i[30:25]=imm[10:5],
  // instr_i[11:8]=imm[4:1]. imm[0] is never stored — branch targets are
  // always 2-byte aligned, so it's always 0 by construction.
  logic [31:0] imm_btype;
  assign imm_btype = {{19{instr_i[31]}}, instr_i[31], instr_i[7],
                       instr_i[30:25], instr_i[11:8], 1'b0};

  // J-type immediate (JAL only — JALR is I-type shaped and reuses
  // imm_itype above): scattered even more than B-type's. instr_i[31]=
  // imm[20], instr_i[19:12]=imm[19:12], instr_i[20]=imm[11],
  // instr_i[30:21]=imm[10:1]. imm[0] is implicit zero, same alignment
  // argument as branches.
  logic [31:0] imm_jtype;
  assign imm_jtype = {{11{instr_i[31]}}, instr_i[31], instr_i[19:12],
                       instr_i[20], instr_i[30:21], 1'b0};

  // S-type immediate (STORE only — LOAD is I-type shaped and reuses
  // imm_itype above): simpler than B-type/J-type, just two contiguous
  // pieces instead of four. instr_i[31:25]=imm[11:5], instr_i[11:7]=
  // imm[4:0]. No implicit-zero bit here — unlike branch/jump targets, a
  // byte memory offset has no alignment requirement forcing a bit to 0.
  logic [31:0] imm_stype;
  assign imm_stype = {{20{instr_i[31]}}, instr_i[31:25], instr_i[11:7]};

  // U-type immediate (LUI/AUIPC): the simplest of all five formats —
  // instr_i[31:12] IS the top 20 bits of the result directly, with the
  // bottom 12 bits always zero. No sign-extension step is needed the
  // way the other formats need one: placing a 20-bit field straight
  // into bits 31:12 already reproduces the correct signed 32-bit value
  // on its own (instr_i[31] lands exactly on the result's own sign
  // bit), unlike imm_itype/imm_btype/imm_jtype/imm_stype, which start
  // from a narrower field and must explicitly replicate its top bit
  // upward to fill the rest of the word.
  logic [31:0] imm_utype;
  assign imm_utype = {instr_i[31:12], 12'b0};

  // imm_o carries whichever decode is relevant to the current
  // instruction's opcode; neither path is evaluated by anything that
  // doesn't ask for it (R-type's alu_src_b_o=0 means imm_itype is never
  // selected into the ALU, for instance). JALR and LOAD both fall into
  // the imm_itype default case below since their immediate layout is
  // the ordinary I-type one.
  always_comb begin
    case (opcode)
      OPCODE_B_TYPE:  imm_o = imm_btype;
      OPCODE_JAL:     imm_o = imm_jtype;
      OPCODE_STORE:   imm_o = imm_stype;
      OPCODE_LUI:     imm_o = imm_utype;
      OPCODE_AUIPC:   imm_o = imm_utype;
      default:        imm_o = imm_itype;
    endcase
  end

  localparam logic [6:0] OPCODE_R_TYPE = 7'b0110011;
  localparam logic [6:0] OPCODE_I_TYPE = 7'b0010011;
  localparam logic [6:0] OPCODE_B_TYPE = 7'b1100011;
  localparam logic [6:0] OPCODE_JAL    = 7'b1101111;
  localparam logic [6:0] OPCODE_JALR   = 7'b1100111;
  localparam logic [6:0] OPCODE_LOAD   = 7'b0000011;
  localparam logic [6:0] OPCODE_STORE  = 7'b0100011;
  localparam logic [6:0] OPCODE_LUI    = 7'b0110111;
  localparam logic [6:0] OPCODE_AUIPC  = 7'b0010111;

  // alu_op_o values, copied from rtl/alu.sv so the two files can't drift
  // silently out of sync if alu.sv's encoding ever changes.
  localparam logic [3:0] ALU_ADD  = 4'b0001;
  localparam logic [3:0] ALU_SUB  = 4'b0010;
  localparam logic [3:0] ALU_AND  = 4'b0011;
  localparam logic [3:0] ALU_OR   = 4'b0100;
  localparam logic [3:0] ALU_XOR  = 4'b0101;
  localparam logic [3:0] ALU_SLL  = 4'b0110;
  localparam logic [3:0] ALU_SRL  = 4'b0111;
  localparam logic [3:0] ALU_SRA  = 4'b1000;
  localparam logic [3:0] ALU_SLT  = 4'b1001;
  localparam logic [3:0] ALU_SLTU = 4'b1010;

  always_comb begin
    // Safe defaults for any opcode we don't recognize below.
    reg_we_o    = 1'b0;
    alu_src_b_o = 1'b0;
    alu_op_o    = ALU_ADD;
    branch_o               = 1'b0;
    branch_taken_on_zero_o = 1'b1;  // arbitrary; irrelevant while branch_o=0
    jal_o                  = 1'b0;
    jalr_o                 = 1'b0;
    lui_o                  = 1'b0;
    auipc_o                = 1'b0;
    mem_read_o          = 1'b0;
    mem_write_o         = 1'b0;
    mem_size_o          = 2'b10;  // arbitrary; irrelevant while mem_read_o
                                  // and mem_write_o are both 0
    mem_load_unsigned_o = 1'b0;

    case (opcode)
      OPCODE_R_TYPE: begin
        reg_we_o    = 1'b1;
        alu_src_b_o = 1'b0;  // ALU b operand = rs2's register value
        case (funct3)
          3'b000:  alu_op_o = funct7_bit5 ? ALU_SUB : ALU_ADD;
          3'b001:  alu_op_o = ALU_SLL;
          3'b010:  alu_op_o = ALU_SLT;
          3'b011:  alu_op_o = ALU_SLTU;
          3'b100:  alu_op_o = ALU_XOR;
          3'b101:  alu_op_o = funct7_bit5 ? ALU_SRA : ALU_SRL;
          3'b110:  alu_op_o = ALU_OR;
          3'b111:  alu_op_o = ALU_AND;
        endcase
      end

      OPCODE_I_TYPE: begin
        reg_we_o    = 1'b1;
        alu_src_b_o = 1'b1;  // ALU b operand = sign-extended immediate
        case (funct3)
          3'b000:  alu_op_o = ALU_ADD;   // ADDI — no SUBI exists
          3'b001:  alu_op_o = ALU_SLL;   // SLLI
          3'b010:  alu_op_o = ALU_SLT;   // SLTI
          3'b011:  alu_op_o = ALU_SLTU;  // SLTIU
          3'b100:  alu_op_o = ALU_XOR;   // XORI
          3'b101:  alu_op_o = funct7_bit5 ? ALU_SRA : ALU_SRL; // SRAI : SRLI
          3'b110:  alu_op_o = ALU_OR;    // ORI
          3'b111:  alu_op_o = ALU_AND;   // ANDI
        endcase
      end

      OPCODE_B_TYPE: begin
        reg_we_o    = 1'b0;  // branches never write a register
        alu_src_b_o = 1'b0;  // compare rs1 vs rs2 (registers), not imm_o
        branch_o    = 1'b1;
        // funct3 selects which comparison, and separately which ALU
        // result value ("taken") means: for BEQ/BNE the ALU computes
        // rs1-rs2 (ALU_SUB), and equal means that result is exactly
        // zero. For BLT/BGE/BLTU/BGEU the ALU computes a 1-bit less-than
        // result (ALU_SLT/ALU_SLTU), so "true" means the result is
        // nonzero, not zero — opposite sense from the SUB case.
        case (funct3)
          3'b000: begin alu_op_o = ALU_SUB;  branch_taken_on_zero_o = 1'b1; end  // BEQ
          3'b001: begin alu_op_o = ALU_SUB;  branch_taken_on_zero_o = 1'b0; end  // BNE
          3'b100: begin alu_op_o = ALU_SLT;  branch_taken_on_zero_o = 1'b0; end  // BLT
          3'b101: begin alu_op_o = ALU_SLT;  branch_taken_on_zero_o = 1'b1; end  // BGE
          3'b110: begin alu_op_o = ALU_SLTU; branch_taken_on_zero_o = 1'b0; end  // BLTU
          3'b111: begin alu_op_o = ALU_SLTU; branch_taken_on_zero_o = 1'b1; end  // BGEU
          default: begin
            // funct3 010/011 are reserved — not valid branch encodings.
            branch_o = 1'b0;
          end
        endcase
      end

      OPCODE_JAL: begin
        // Target = pc + imm_o (computed in the core); writes pc+4 into
        // rd. The ALU is unused here — alu_src_b_o/alu_op_o stay at
        // their defaults above, same "don't care, left harmless"
        // situation as R-type's imm_o.
        reg_we_o = 1'b1;
        jal_o    = 1'b1;
      end

      OPCODE_JALR: begin
        // Target = (rs1 + imm_o) with bit 0 cleared; the core reads that
        // sum straight off alu_result, since this is set up exactly
        // like an ordinary ADDI. Writes pc+4 into rd, same as JAL.
        if (funct3 == 3'b000) begin
          reg_we_o    = 1'b1;
          alu_src_b_o = 1'b1;     // ALU b operand = imm_o
          alu_op_o    = ALU_ADD;  // alu_result = rs1 + imm_o
          jalr_o      = 1'b1;
        end
        // else: funct3 != 000 is not a valid JALR encoding; reg_we_o
        // and jalr_o stay at their safe defaults (0).
      end

      OPCODE_LOAD: begin
        alu_src_b_o = 1'b1;     // effective address = rs1 + imm_o
        alu_op_o    = ALU_ADD;
        mem_size_o  = funct3[1:0];
        case (funct3)
          3'b000, 3'b001, 3'b010: begin  // LB, LH, LW — sign-extend
            reg_we_o            = 1'b1;
            mem_read_o          = 1'b1;
            mem_load_unsigned_o = 1'b0;
          end
          3'b100, 3'b101: begin  // LBU, LHU — zero-extend
            reg_we_o            = 1'b1;
            mem_read_o          = 1'b1;
            mem_load_unsigned_o = 1'b1;
          end
          default: ; // funct3 011/110/111 are reserved — not valid loads.
        endcase
      end

      OPCODE_STORE: begin
        alu_src_b_o = 1'b1;     // effective address = rs1 + imm_o
        alu_op_o    = ALU_ADD;
        mem_size_o  = funct3[1:0];
        case (funct3)
          3'b000, 3'b001, 3'b010: mem_write_o = 1'b1;  // SB, SH, SW
          default: ; // funct3 011-111 are reserved — not valid stores.
        endcase
      end

      OPCODE_LUI: begin
        // Writes imm_o (already the full {imm[31:12], 12'b0} value)
        // straight into rd — the core bypasses the ALU for this, since
        // rdata1 isn't a real register value here. alu_src_b_o/
        // alu_op_o stay at their defaults, same "don't care, left
        // harmless" situation as JAL's.
        reg_we_o = 1'b1;
        lui_o    = 1'b1;
      end

      OPCODE_AUIPC: begin
        // Writes pc+imm_o into rd — the core computes that sum
        // directly (the same pc+imm adder already used for JAL/branch
        // targets), not through the ALU, for the same rdata1-isn't-
        // meaningful reason as LUI above.
        reg_we_o = 1'b1;
        auipc_o  = 1'b1;
      end

      default: begin
        // Not yet implemented: anything outside R/I/B/JAL/JALR/LOAD/
        // STORE/LUI/AUIPC (e.g. SYSTEM — ECALL/EBREAK/CSR — and
        // FENCE). reg_we_o and every other control flag stay at their
        // safe defaults above.
      end
    endcase
  end

endmodule
