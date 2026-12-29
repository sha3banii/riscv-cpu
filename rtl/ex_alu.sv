`timescale 1ns / 1ps

// The pipelined core's EX-stage result unit: alu.sv's ten operations plus
// the three non-ALU results (pc+4 for JAL/JALR, the immediate for LUI,
// pc+imm for AUIPC), selected by a ONE-HOT vector decoded a stage early
// in ID. Functionally identical to alu.sv followed by core_pipelined's
// old result mux (tb_ex_alu.sv checks every operation against alu.sv);
// structurally built for speed on the ASIC flow, where these paths are
// logic-depth dominated:
//   - one Kogge-Stone adder (ks_adder.sv) shared by ADD, SUB, SLT and
//     SLTU: subtraction is a + ~b + 1 (sub_i inverts b and supplies the
//     carry-in), and a <u b is simply "no carry out" of that subtract;
//   - no 4-bit opcode decode in EX and no second mux behind the ALU:
//     the result is a single AND-OR over thirteen candidates.
// alu.sv itself is unchanged -- the single-cycle core still uses it.
module ex_alu #(
    parameter bit FAST = 1'b1    // ks_adder implementation, see ks_adder.sv
) (
    input  logic [31:0] a_i,
    input  logic [31:0] b_i,
    // The same two operands again, for the adder only: core_pipelined.sv
    // drives these from dedicated copies (DUP_CRITICAL) so the carry
    // chain doesn't share its inputs' load with the shifter and logic
    // ops. Must equal a_i / b_i.
    input  logic [31:0] a_add_i,
    input  logic [31:0] b_add_i,
    input  logic        sub_i,       // SUB/SLT/SLTU: compute a - b
    input  logic [11:0] sel_i,       // one-hot, see SEL_* below
    input  logic [31:0] pc_plus_4_i,
    input  logic [31:0] imm_i,
    input  logic [31:0] pc_plus_imm_i,
    output logic        lt_o,        // with sub_i: a < b, signed and unsigned (the branches use them too)
    output logic        ltu_o,
    output logic [31:0] result_o
);

  localparam int SEL_SUM   = 0;   // ADD / SUB
  localparam int SEL_SLT   = 1;
  localparam int SEL_SLTU  = 2;
  localparam int SEL_AND   = 3;
  localparam int SEL_OR    = 4;
  localparam int SEL_XOR   = 5;
  localparam int SEL_SLL   = 6;
  localparam int SEL_SRL   = 7;
  localparam int SEL_SRA   = 8;
  localparam int SEL_PC4   = 9;   // JAL / JALR link value
  localparam int SEL_IMM   = 10;  // LUI
  localparam int SEL_PCIMM = 11;  // AUIPC

  logic [31:0] sum;
  logic        cout;
  ks_adder #(.W(32), .FAST(FAST)) u_add (
      .a_i   (a_add_i),
      .b_i   (b_add_i ^ {32{sub_i}}),
      .cin_i (sub_i),
      .sum_o (sum),
      .cout_o(cout)
  );

  // Valid when sub_i is set: a + ~b + 1 carries out exactly when a >= b
  // (unsigned). Signed: if the signs differ, a is less iff a is negative;
  // if they match, the unsigned order of the full words is the signed
  // order too.
  logic ltu, lt;
  assign ltu = !cout;
  assign lt  = (a_i[31] ^ b_i[31]) ? a_i[31] : ltu;

  assign lt_o  = lt;
  assign ltu_o = ltu;

  logic [4:0] shamt;
  assign shamt = b_i[4:0];

  assign result_o = ({32{sel_i[SEL_SUM]}}   & sum)
                  | ({32{sel_i[SEL_SLT]}}   & {31'b0, lt})
                  | ({32{sel_i[SEL_SLTU]}}  & {31'b0, ltu})
                  | ({32{sel_i[SEL_AND]}}   & (a_i & b_i))
                  | ({32{sel_i[SEL_OR]}}    & (a_i | b_i))
                  | ({32{sel_i[SEL_XOR]}}   & (a_i ^ b_i))
                  | ({32{sel_i[SEL_SLL]}}   & (a_i << shamt))
                  | ({32{sel_i[SEL_SRL]}}   & (a_i >> shamt))
                  | ({32{sel_i[SEL_SRA]}}   & 32'($signed(a_i) >>> shamt))
                  | ({32{sel_i[SEL_PC4]}}   & pc_plus_4_i)
                  | ({32{sel_i[SEL_IMM]}}   & imm_i)
                  | ({32{sel_i[SEL_PCIMM]}} & pc_plus_imm_i);

endmodule
