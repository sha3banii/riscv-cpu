`timescale 1ns / 1ps

// core_pipelined fetch stage (IF): the PC register, next-PC selection and
// the IF/ID register's PC half. (The instruction half of IF/ID is the
// instruction memory's own registered output, instr_id, so imem lives in
// the top level with the other memories.)
//
// Next PC, in priority order:
//   1. flush_d: an EX-resolved redirect (mispredicted branch, or a JALR
//      that wasn't correctly predicted), registered one cycle after EX
//      computed it so the PC never sees EX's long compare path in the
//      same cycle -- target pc_redirect_target_d;
//   2. an ID-stage prediction (predict_redirect_raw): a JAL, a backward
//      (predicted-taken) branch, or a `ret` predicted by the return-
//      address stack -- target from the dedicated JAL/branch adders below
//      or the RAS top. Suppressed while an older redirect is still
//      squashing the wrong path (flush_d, flush_d2, predict_redirect_id_d)
//      and in the first cycle after reset (id_stale), when ID holds no
//      real instruction;
//   3. the branch predictor's hit on the PC being fetched (cp_bpred, BPRED):
//      the instruction fetched now is a jump last seen going to btb_target.
//      Instructions predicted here don't redirect again in ID; the rest do,
//      in the direction the predictor's counters say;
//   4. pc + 4.
// PC_W: the program counter keeps the bits that address the instruction
// memory; beyond it, fetch has always wrapped.
// A load-use stall holds the PC through its write enable rather than as
// a mux level, so the late stall signal is the last gate before the flop.
//
// Design history and measurements: docs/design-notes.md (stages 3c-3s).
module cp_fetch #(
    parameter int PC_W        = 32,
    parameter bit BPRED       = 1'b0,
    parameter int NBANKS      = 1,      // instruction memory banks of 4KB
    parameter bit FAST_ADDERS = 1'b1   // ks_adder implementation, see ks_adder.sv
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    // EX-resolved redirect, registered (see cp_execute).
    input  logic        flush_d_i,
    input  logic        flush_d2_i,
    input  logic [31:0] pc_redirect_target_d_i,
    input  logic        predict_redirect_id_d_i,
    input  logic        id_stale_i,
    input  logic        stall_i,            // load-use stall or divide hold (cp_decode)
    // From the instruction register (imem_pipelined).
    /* verilator lint_off UNUSEDSIGNAL */   // [24:15] come from rs_hz_id_i
    input  logic [31:0] instr_id_i,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [9:0]  rs_hz_id_i,      // instr_id[24:15], low-fanout copy
    input  logic [3:0]  pd_id_i,         // {branch, any prediction, ret, jal}
    /* verilator lint_off UNUSEDSIGNAL */   // BPRED only
    input  logic        bp_hit_i,        // cp_bpred: pc_o jumps to bp_target_i
    input  logic [31:0] bp_target_i,
    input  logic        bp_hit_id_i,     // the instruction in ID was predicted at fetch
    input  logic        bp_dis_id_i,     // a branch in ID goes against the static guess
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [31:0] ras_target_id_i, // return-address stack top
    output logic [31:0] pc_o,
    output logic [31:0] pc_d_o,          // pc's next state (imem REG_OUT read address)
    // pc_d's bank, decoded: bp_hit_i && bank_use_o ? bank_bp_o : bank_base_o.
    output logic [NBANKS-1:0] bank_base_o,
    output logic [NBANKS-1:0] bank_bp_o,
    output logic        bank_use_o,
    output logic [31:0] bp_pc_ahead_o,   // cp_bpred: the next PC, if bp_ahead_o; pc_we_o: it moves
    output logic        bp_ahead_o,
    output logic        pc_we_o,
    output logic [31:0] pc_id_o,         // IF/ID: the PC of instr_id
    output logic        predict_redirect_id_o
);

  localparam logic [31:0] PC_MASK = 32'((33'd1 << PC_W) - 33'd1);
  logic [31:0] pc, pc_base;
  logic        pc_we;
  logic        predict_redirect_raw;

  // pc's next state exactly (synchronous reset, then write enable).
  assign pc_d_o = (bp_hit_i && bank_use_o) ? PC_MASK & bp_target_i : pc_base;

  d_ff #(.WIDTH(32)) u_pc (
      .clk_i  (clk_i),
      .rst_ni (1'b1),              // pc_d has the reset and the hold
      .we_i   (1'b1),
      .d_i    (pc_d_o),
      .q_o    (pc)
  );

  // Fetch-redirect targets: the only pc-relative predictions are a JAL
  // (J-type immediate) and a predicted-taken branch (B-type), so each has
  // its own adder straight from the raw instruction bits, selected after
  // the add. Bits [24:15] come from the low-fanout rs copy.
  logic [31:0] imm_b_raw_id, imm_j_raw_id, br_target_id, jal_target_id;
  logic        br_target_unused_cout, jal_target_unused_cout;
  assign imm_b_raw_id = {{20{instr_id_i[31]}}, instr_id_i[7], instr_id_i[30:25], instr_id_i[11:8], 1'b0};
  assign imm_j_raw_id = {{12{instr_id_i[31]}}, rs_hz_id_i[4:0], instr_id_i[14:12], rs_hz_id_i[5],
                         instr_id_i[30:25], rs_hz_id_i[9:6], 1'b0};
  ks_adder #(.W(PC_W), .FAST(FAST_ADDERS)) u_br_target (
      .a_i(pc_id_o[PC_W-1:0]), .b_i(imm_b_raw_id[PC_W-1:0]), .cin_i(1'b0), .sum_o(br_target_id[PC_W-1:0]), .cout_o(br_target_unused_cout));
  ks_adder #(.W(PC_W), .FAST(FAST_ADDERS)) u_jal_target (
      .a_i(pc_id_o[PC_W-1:0]), .b_i(imm_j_raw_id[PC_W-1:0]), .cin_i(1'b0), .sum_o(jal_target_id[PC_W-1:0]), .cout_o(jal_target_unused_cout));

  if (PC_W < 32) begin : g_hi0
    assign br_target_id[31:PC_W] = '0;
    assign jal_target_id[31:PC_W] = '0;
  end

  // The redirect is deliberately not gated by EX's raw (unregistered)
  // flush: flush_d has top priority anyway, so in the one cycle where
  // flush = 1 and flush_d = 0, a wrong-path instruction in ID may steer
  // fetch -- harmlessly, since everything fetched is still wrong-path and
  // is squashed on schedule.
  logic want_redirect;
  if (BPRED) begin : g_bp_id
    assign want_redirect = (pd_id_i[1] || pd_id_i[0] || (pd_id_i[3] && (instr_id_i[31] ^ bp_dis_id_i))) && !bp_hit_id_i;
  end else begin : g_static
    assign want_redirect = pd_id_i[2];
  end
  assign predict_redirect_raw  = want_redirect && !(flush_d_i || flush_d2_i || predict_redirect_id_d_i || id_stale_i);
  // The stall-gated copy feeds predict_redirect_id_d (in cp_execute): a
  // stalled instruction's prediction must not be recorded as taken yet.
  assign predict_redirect_id_o = predict_redirect_raw && !stall_i;
  assign pc_we   = flush_d_i || !stall_i;
  logic [31:0] pc_inc;
  logic        pc_inc_unused_cout;
  ks_adder #(.W(PC_W), .FAST(FAST_ADDERS)) u_inc (.a_i(pc[PC_W-1:0]), .b_i(PC_W'(4)), .cin_i(1'b0),
      .sum_o(pc_inc[PC_W-1:0]), .cout_o(pc_inc_unused_cout));
  if (PC_W < 32) begin : g_inc_hi
    assign pc_inc[31:PC_W] = '0;
  end
  // The predictor's next lookup: right (bp_ahead_o) unless a prediction, here or in ID, moves the PC.
  assign bp_pc_ahead_o = flush_d_i ? PC_MASK & pc_redirect_target_d_i : pc_inc;
  assign bp_ahead_o    = flush_d_i || !(predict_redirect_raw || bp_hit_i);
  assign pc_we_o       = pc_we;
  // The bank is decoded for both outcomes of the predictor's lookup, which
  // settles last; as a decoder on pc_d it was the slowest path.
  assign pc_base = !rst_ni ? 32'b0 : !pc_we ? pc : PC_MASK & (flush_d_i ? pc_redirect_target_d_i :
                   predict_redirect_raw ? (pd_id_i[1] ? ras_target_id_i :
                                           pd_id_i[0] ? jal_target_id : br_target_id) : pc_inc);
  assign bank_use_o = BPRED && rst_ni && pc_we && !flush_d_i && !predict_redirect_raw;
  for (genvar b = 0; b < NBANKS; b++) begin : g_bank
    assign bank_base_o[b] = (pc_base >> 12) == 32'(b);
    assign bank_bp_o[b]   = ((PC_MASK & bp_target_i) >> 12) == 32'(b);
  end

  // IF/ID PC: held with the instruction register during a load-use stall,
  // so the stalled instruction keeps its own PC for its pc-relative work.
  always_ff @(posedge clk_i) begin
    if (!rst_ni)                pc_id_o <= 32'b0;
    else if (!stall_i) pc_id_o <= pc;
  end

  assign pc_o = pc;

endmodule
