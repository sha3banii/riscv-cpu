`timescale 1ns / 1ps

// Iterative 32-bit divider for the M extension: DIV, DIVU, REM, REMU.
// Long division in binary, one quotient bit per cycle, on the operands'
// magnitudes; the signs are applied at the end.
//
//   start_i   pulse with the operands (only while idle): begins a divide.
//   signed_i  DIV/REM (two's complement) vs DIVU/REMU.
//   rem_i     return the remainder (REM*) instead of the quotient (DIV*).
//   done_o    one cycle: result_o holds the answer (a register output).
//
// Timeline: start (operands registered) -> PREP_A, PREP_B (magnitudes) -> 32 x ITER
// -> FIX (signs, result registered) -> DONE. The core holds the divide in
// EX from its start cycle until done_o, 37 cycles in all.
//
// The special cases need no extra logic except one. The spec's results:
//   * divide by zero: quotient all ones, remainder = the dividend. Long
//     division by 0 gives exactly that on magnitudes (every step
//     "subtracts" 0), and the remainder takes the dividend's sign as
//     usual -- but the quotient must stay all ones, so its negation is
//     suppressed when the divisor is 0 (the one special case).
//   * -2^31 / -1 (signed overflow): quotient -2^31, remainder 0. The
//     magnitude of -2^31 is 2^31, which still fits 32 unsigned bits; 2^31
//     / 1 = 2^31 = 0x80000000, and with both signs negative no negation
//     happens, so the quotient comes out as 0x80000000 = -2^31 by itself.
//
// Every stage is register -> one adder -> register, so the divider adds
// nothing to the core's EX forwarding path except the operand capture.
module div_unit #(
    parameter bit FAST = 1'b1   // Kogge-Stone adders (ASIC) vs behavioral (FPGA)
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        start_i,
    input  logic [31:0] a_i,       // dividend (rs1)
    input  logic [31:0] b_i,       // divisor (rs2)
    input  logic        signed_i,
    input  logic        rem_i,
    output logic        busy_o,    // a divide is in progress (start..FIX)
    output logic        done_o,
    output logic [31:0] result_o
);

  typedef enum logic [2:0] {IDLE, PREP_A, PREP_B, ITER, FIX, DONE} state_t;
  state_t state;

  logic [31:0] b_q;             // divisor, raw then magnitude
  logic        neg_a, neg_b;    // operand negative (signed op)
  logic        rem_q;
  logic [31:0] r_q, q_q;        // partial remainder; dividend (raw, then magnitude) shifting out, quotient bits in
  logic [4:0]  count;

  // One adder for everything: in ITER the long-division step (bring down the next dividend
  // bit, and if the divisor fits, subtract it and set the quotient bit), otherwise a negation:
  // of the dividend, the divisor, and at the end the result.
  logic [31:0] res_mag, sub;
  logic [32:0] shifted, diff;
  logic        iter, unused_c;
  assign iter    = state == ITER;
  assign res_mag = rem_q ? r_q : q_q;
  assign shifted = {r_q, q_q[31]};
  assign sub     = (iter || state == PREP_B) ? b_q : state == PREP_A ? q_q : res_mag;
  ks_adder #(.W(33), .FAST(FAST)) u_sub (.a_i(shifted & {33{iter}}), .b_i(~{1'b0, sub}), .cin_i(1'b1),
                                         .sum_o(diff), .cout_o(unused_c));
  logic fits;
  assign fits = !diff[32];      // no borrow: shifted >= divisor

  // Result sign: the quotient is negative if exactly one operand is (but
  // never for a zero divisor, see above); the remainder takes the
  // dividend's sign.
  logic neg_res;
  assign neg_res = rem_q ? neg_a : (neg_a ^ neg_b) && (b_q != 32'b0);

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      state <= IDLE;
    end else begin
      case (state)
        IDLE:   if (start_i) state <= PREP_A;
        PREP_A: state <= PREP_B;
        PREP_B: state <= ITER;
        ITER:   if (count == 5'd31) state <= FIX;
        FIX:    state <= DONE;
        DONE:   state <= IDLE;
        default: state <= IDLE;
      endcase
    end
  end

  logic start;
  assign start = state == IDLE && start_i;
  // Enabled only when they change, so each is one clock gate and plain flip-flops.
  nn_reg #(.W(3)) u_ctl (.clk_i(clk_i), .en_i(start),
      .d_i({rem_i, signed_i & a_i[31], signed_i & b_i[31]}), .q_o({rem_q, neg_a, neg_b}));
  nn_reg #(.W(32)) u_b (.clk_i(clk_i), .en_i(start || (state == PREP_B && neg_b)),
      .d_i(state == IDLE ? b_i : diff[31:0]), .q_o(b_q));
  nn_reg #(.W(32)) u_q (.clk_i(clk_i), .en_i(start || iter || (state == PREP_A && neg_a)),
      .d_i(state == IDLE ? a_i : iter ? {q_q[30:0], fits} : diff[31:0]), .q_o(q_q));
  nn_reg #(.W(37)) u_r (.clk_i(clk_i), .en_i(state == PREP_A || iter),
      .d_i(iter ? {count + 5'd1, fits ? diff[31:0] : shifted[31:0]} : 37'b0), .q_o({count, r_q}));
  nn_reg #(.W(32)) u_res (.clk_i(clk_i), .en_i(state == FIX), .d_i(neg_res ? diff[31:0] : res_mag), .q_o(result_o));

  assign busy_o = (state != IDLE) && (state != DONE);
  assign done_o = (state == DONE);

endmodule
