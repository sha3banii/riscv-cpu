`timescale 1ns / 1ps

module tb_decoder;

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

  logic [31:0] r_instr;
  logic [4:0]  w_rs1, w_rs2, w_rd;
  logic [31:0] w_imm;
  logic        w_reg_we;
  logic        w_alu_src_b;
  logic [3:0]  w_alu_op;
  logic        w_branch;
  logic        w_branch_taken_on_zero;
  logic        w_jal;
  logic        w_jalr;
  logic        w_lui;
  logic        w_auipc;
  logic        w_mem_read;
  logic        w_mem_write;
  logic [1:0]  w_mem_size;
  logic        w_mem_load_unsigned;
  int          errors;

  decoder DUT (
    .instr_i                (r_instr),
    .rs1_o                  (w_rs1),
    .rs2_o                  (w_rs2),
    .rd_o                   (w_rd),
    .imm_o                  (w_imm),
    .reg_we_o               (w_reg_we),
    .alu_src_b_o            (w_alu_src_b),
    .alu_op_o               (w_alu_op),
    .branch_o               (w_branch),
    .branch_taken_on_zero_o (w_branch_taken_on_zero),
    .jal_o                  (w_jal),
    .jalr_o                 (w_jalr),
    .lui_o                  (w_lui),
    .auipc_o                (w_auipc),
    .mem_read_o             (w_mem_read),
    .mem_write_o            (w_mem_write),
    .mem_size_o             (w_mem_size),
    .mem_load_unsigned_o    (w_mem_load_unsigned)
  );

  // Purely combinational DUT: no clock, just settle and sample.
  task automatic check(
    input string       label,
    input logic [31:0] instr,
    input logic [4:0]  exp_rs1,
    input logic [4:0]  exp_rs2,
    input logic [4:0]  exp_rd,
    input logic [31:0] exp_imm,
    input logic        exp_reg_we,
    input logic        exp_alu_src_b,
    input logic [3:0]  exp_alu_op,
    input logic        exp_branch,
    input logic        exp_branch_taken_on_zero,
    input logic        exp_jal,
    input logic        exp_jalr,
    input logic        exp_mem_read,
    input logic        exp_mem_write,
    input logic [1:0]  exp_mem_size,
    input logic        exp_mem_load_unsigned,
    input logic        exp_lui,
    input logic        exp_auipc
  );
    r_instr = instr;
    #1;
    if (w_rs1 !== exp_rs1 || w_rs2 !== exp_rs2 || w_rd !== exp_rd ||
        w_imm !== exp_imm || w_reg_we !== exp_reg_we ||
        w_alu_src_b !== exp_alu_src_b || w_alu_op !== exp_alu_op ||
        w_branch !== exp_branch || w_branch_taken_on_zero !== exp_branch_taken_on_zero ||
        w_jal !== exp_jal || w_jalr !== exp_jalr ||
        w_mem_read !== exp_mem_read || w_mem_write !== exp_mem_write ||
        w_mem_size !== exp_mem_size || w_mem_load_unsigned !== exp_mem_load_unsigned ||
        w_lui !== exp_lui || w_auipc !== exp_auipc) begin
      $display("FAIL: %s", label);
      $display("      got  rs1=%0d rs2=%0d rd=%0d imm=%h we=%b src_b=%b op=%b branch=%b taken_on_zero=%b jal=%b jalr=%b mr=%b mw=%b msz=%b mu=%b lui=%b auipc=%b",
                w_rs1, w_rs2, w_rd, w_imm, w_reg_we, w_alu_src_b, w_alu_op, w_branch, w_branch_taken_on_zero,
                w_jal, w_jalr, w_mem_read, w_mem_write, w_mem_size, w_mem_load_unsigned, w_lui, w_auipc);
      $display("      exp  rs1=%0d rs2=%0d rd=%0d imm=%h we=%b src_b=%b op=%b branch=%b taken_on_zero=%b jal=%b jalr=%b mr=%b mw=%b msz=%b mu=%b lui=%b auipc=%b",
                exp_rs1, exp_rs2, exp_rd, exp_imm, exp_reg_we, exp_alu_src_b, exp_alu_op, exp_branch, exp_branch_taken_on_zero,
                exp_jal, exp_jalr, exp_mem_read, exp_mem_write, exp_mem_size, exp_mem_load_unsigned, exp_lui, exp_auipc);
      errors++;
    end else begin
      $display("PASS: %s", label);
    end
  endtask

  initial begin
    $dumpfile("tb_decoder.vcd");
    $dumpvars(0, tb_decoder);

    errors = 0;

    // R-type: funct7 bit distinguishes ADD/SUB and SRL/SRA.
    // All encode rd=3, rs1=1, rs2=2 — add x3, x1, x2 (etc).
    //
    // imm_o is always instr_i[31:20] sign-extended, regardless of format.
    // For R-type that range is funct7++rs2, not a real immediate, so it's
    // only numerically equal to rs2 when funct7=0000000 (ADD-shaped ops);
    // SUB/SRA have funct7=0100000, which changes imm_o's expected value
    // too. The top-level wiring will never actually read imm_o here,
    // since alu_src_b_o=0 for every R-type instruction — this is just
    // confirming the decoder's output is deterministic, not meaningful.
    //
    // mem_size_o's default (2'b10) is untouched by every opcode below
    // that isn't LOAD/STORE, so it's part of the expected value even
    // when mem_read_o/mem_write_o are both 0.
    check("ADD  x3,x1,x2", 32'h002081B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_ADD,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("SUB  x3,x1,x2", 32'h402081B3, 1, 2, 3, 32'h00000402, 1, 0, ALU_SUB,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("SLL  x3,x1,x2", 32'h002091B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SLL,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("SLT  x3,x1,x2", 32'h0020A1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SLT,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("SLTU x3,x1,x2", 32'h0020B1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SLTU, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("XOR  x3,x1,x2", 32'h0020C1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_XOR,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("SRL  x3,x1,x2", 32'h0020D1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_SRL,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("SRA  x3,x1,x2", 32'h4020D1B3, 1, 2, 3, 32'h00000402, 1, 0, ALU_SRA,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("OR   x3,x1,x2", 32'h0020E1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_OR,   0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("AND  x3,x1,x2", 32'h0020F1B3, 1, 2, 3, 32'h00000002, 1, 0, ALU_AND,  0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);

    // I-type: immediate sign extension, and alu_src_b must switch to 1.
    // rs2_o is still a real decoded field here (the assign is
    // unconditional), even though I-type instructions don't use it —
    // the top-level wiring just won't select it when alu_src_b_o=1.
    check("ADDI x3,x1,-1", 32'hFFF08193, 1, 31, 3, 32'hFFFFFFFF, 1, 1, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("ADDI x3,x1,5",  32'h00508193, 1, 5,  3, 32'h00000005, 1, 1, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);

    // Shift-immediate: funct7 bit still selects SRLI vs SRAI, and the
    // sign-extended immediate's low 5 bits still carry the right shamt.
    check("SRLI x3,x1,4",  32'h0040D193, 1, 4, 3, 32'h00000004, 1, 1, ALU_SRL, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("SRAI x3,x1,4",  32'h4040D193, 1, 4, 3, 32'h00000404, 1, 1, ALU_SRA, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);

    // U-type: LUI writes imm_o (={imm[31:12],12'b0}) straight to rd;
    // AUIPC's actual pc+imm_o sum is computed in the core, not here —
    // this just confirms auipc_o fires and imm_o decodes correctly.
    // rs1_o/rs2_o decode to whatever bits happen to overlap the
    // immediate field here (U-type has no real rs1/rs2) — same
    // "deterministic garbage, harmless" situation as every other
    // format whose fields don't apply to a given instruction.
    check("LUI   x3,0x12345", 32'h123451B7, 8, 3, 3, 32'h12345000, 1, 0, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b10, 0, 1, 0);
    check("AUIPC x3,0",       32'h00000197, 0, 0, 3, 32'h00000000, 1, 0, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 1);

    // B-type: all six branches, encoded for real (rs1=x1, rs2=x2) via
    // the official bit layout (instr[31]=imm[12], instr[30:25]=imm[10:5],
    // instr[11:8]=imm[4:1], instr[7]=imm[11], imm[0] implicit 0).
    // rd_o still decodes to a real value here too — instr[11:7] overlaps
    // imm[4:1]/imm[11] for B-type, so rd_o reads as part of the
    // immediate reinterpreted as a register number. Harmless (reg_we_o=0
    // for every branch), same "deterministic garbage" situation as
    // R-type's imm_o, just the other field this time.
    //
    // BEQ/BNE reuse ALU_SUB (equal <=> result zero); BLT/BGE reuse
    // ALU_SLT; BLTU/BGEU reuse ALU_SLTU. taken_on_zero flips per op —
    // see the comment above decoder.sv's OPCODE_B_TYPE case.
    check("BEQ  x1,x2,+8",  32'h00208463, 1, 2, 8,  32'h00000008, 0, 0, ALU_SUB,  1, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("BNE  x1,x2,-4",  32'hFE209EE3, 1, 2, 29, 32'hFFFFFFFC, 0, 0, ALU_SUB,  1, 0, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("BLT  x1,x2,+16", 32'h0020C863, 1, 2, 16, 32'h00000010, 0, 0, ALU_SLT,  1, 0, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("BGE  x1,x2,-4",  32'hFE20DEE3, 1, 2, 29, 32'hFFFFFFFC, 0, 0, ALU_SLT,  1, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("BLTU x1,x2,+8",  32'h0020E463, 1, 2, 8,  32'h00000008, 0, 0, ALU_SLTU, 1, 0, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("BGEU x1,x2,+8",  32'h0020F463, 1, 2, 8,  32'h00000008, 0, 0, ALU_SLTU, 1, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);

    // funct3 010/011 are reserved under the branch opcode — not a valid
    // instruction. branch_o must stay 0 (safe no-op), same philosophy as
    // the unimplemented-opcode default case.
    check("reserved funct3=010", 32'h0020A463, 1, 2, 8, 32'h00000008, 0, 0, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);
    check("reserved funct3=011", 32'h0020B463, 1, 2, 8, 32'h00000008, 0, 0, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);

    // J-type (JAL): target = pc + imm_o (computed in the core, not here).
    // The ALU is unused, so alu_src_b/alu_op stay at their defaults
    // (0 / ALU_ADD) — same "don't care, harmless" situation as every
    // other field that doesn't apply to a given instruction.
    // rs1_o/rs2_o decode to garbage here too: J-type has no rs1/rs2
    // fields at all, those bit ranges are entirely repurposed for the
    // scattered immediate.
    check("JAL  x1,+16",   32'h010000EF, 0,  16, 1, 32'h00000010, 1, 0, ALU_ADD, 0, 1, 1, 0, 0, 0, 2'b10, 0, 0, 0);
    check("JAL  x2,-1024", 32'hC01FF16F, 31, 1,  2, 32'hFFFFFC00, 1, 0, ALU_ADD, 0, 1, 1, 0, 0, 0, 2'b10, 0, 0, 0);

    // I-type (JALR): target = alu_result (rs1+imm_o) with bit 0 cleared,
    // computed in the core — here we just confirm the ALU is set up
    // exactly like an ordinary ADDI (alu_src_b=1, alu_op=ALU_ADD).
    check("JALR x1,4(x2)",  32'h004100E7, 2, 4,  1, 32'h00000004, 1, 1, ALU_ADD, 0, 1, 0, 1, 0, 0, 2'b10, 0, 0, 0);
    check("JALR x0,-4(x1)", 32'hFFC08067, 1, 28, 0, 32'hFFFFFFFC, 1, 1, ALU_ADD, 0, 1, 0, 1, 0, 0, 2'b10, 0, 0, 0);

    // funct3 != 000 is not a valid JALR encoding — must not claim a
    // register write or a jump, same reserved-encoding philosophy as
    // the branch funct3 010/011 case above.
    check("JALR bad funct3", 32'h004110E7, 2, 4, 1, 32'h00000004, 0, 0, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b10, 0, 0, 0);

    // LOAD (I-type layout, reuses imm_itype): effective address = rs1 +
    // imm_o, computed via the ALU exactly like ADDI (alu_src_b=1,
    // alu_op=ALU_ADD). mem_size_o is funct3[1:0] passed straight
    // through; mem_load_unsigned_o distinguishes LB/LH (sign-extend)
    // from LBU/LHU (zero-extend).
    check("LW  x3,8(x1)",  32'h0080A183, 1, 8,  3, 32'h00000008, 1, 1, ALU_ADD, 0, 1, 0, 0, 1, 0, 2'b10, 0, 0, 0);
    check("LB  x3,-1(x1)", 32'hFFF08183, 1, 31, 3, 32'hFFFFFFFF, 1, 1, ALU_ADD, 0, 1, 0, 0, 1, 0, 2'b00, 0, 0, 0);
    check("LBU x3,2(x1)",  32'h0020C183, 1, 2,  3, 32'h00000002, 1, 1, ALU_ADD, 0, 1, 0, 0, 1, 0, 2'b00, 1, 0, 0);
    check("LH  x3,4(x1)",  32'h00409183, 1, 4,  3, 32'h00000004, 1, 1, ALU_ADD, 0, 1, 0, 0, 1, 0, 2'b01, 0, 0, 0);
    check("LHU x3,4(x1)",  32'h0040D183, 1, 4,  3, 32'h00000004, 1, 1, ALU_ADD, 0, 1, 0, 0, 1, 0, 2'b01, 1, 0, 0);

    // funct3 011/110/111 are reserved under the LOAD opcode — not valid
    // loads. mem_read_o/reg_we_o must stay 0, same reserved-encoding
    // philosophy as branches and JALR above. alu_src_b_o/alu_op_o are
    // set unconditionally before the funct3 sub-case runs, so they stay
    // at 1/ALU_ADD even here — harmless, since nothing reads alu_result
    // when mem_read_o/reg_we_o are both 0, same "don't care" situation
    // as elsewhere in this file.
    check("LOAD bad funct3", 32'h0040B183, 1, 4, 3, 32'h00000004, 0, 1, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b11, 0, 0, 0);

    // STORE (S-type: two contiguous immediate pieces, no implicit-zero
    // bit — a byte offset has no alignment requirement forcing one).
    // Never writes a register. rd_o decodes to garbage here too — S-type
    // has no rd field, that bit range is imm[4:0].
    check("SW x2,8(x1)",  32'h0020A423, 1, 2, 8,  32'h00000008, 0, 1, ALU_ADD, 0, 1, 0, 0, 0, 1, 2'b10, 0, 0, 0);
    check("SB x2,-1(x1)", 32'hFE208FA3, 1, 2, 31, 32'hFFFFFFFF, 0, 1, ALU_ADD, 0, 1, 0, 0, 0, 1, 2'b00, 0, 0, 0);
    check("SH x2,4(x1)",  32'h00209223, 1, 2, 4,  32'h00000004, 0, 1, ALU_ADD, 0, 1, 0, 0, 0, 1, 2'b01, 0, 0, 0);

    // funct3 011-111 are reserved under the STORE opcode.
    check("STORE bad funct3", 32'h0020B223, 1, 2, 4, 32'h00000004, 0, 1, ALU_ADD, 0, 1, 0, 0, 0, 0, 2'b11, 0, 0, 0);

    if (errors == 0) $display("ALL TESTS PASSED");
    else $display("%0d TEST(S) FAILED", errors);

    $finish;
  end

endmodule
