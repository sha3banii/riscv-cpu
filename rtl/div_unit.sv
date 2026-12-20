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
// Timeline: start (operands registered) -> PREP (magnitudes) -> 32 x ITER
// -> FIX (signs, result registered) -> DONE. The core holds the divide in
// EX from its start cycle until done_o, 36 cycles in all.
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

  typedef enum logic [2:0] {IDLE, PREP, ITER, FIX, DONE} state_t;
  state_t state;

  logic [31:0] a_q, b_q;        // raw dividend; divisor, raw then magnitude
  logic        neg_a, neg_b;    // operand negative (signed op)
  logic        rem_q;
  logic [31:0] r_q, q_q;        // partial remainder; dividend bits shifting out, quotient bits in
  logic [4:0]  count;

  // One negator, shared: PREP negates the dividend, FIX the result.
  // (The divisor gets its own, also in PREP.)
  logic [31:0] neg_in, neg_out, negb_out, res_mag;
  logic        unused_c0, unused_c1, unused_c2;
  assign res_mag = rem_q ? r_q : q_q;
  assign neg_in  = (state == PREP) ? a_q : res_mag;
  ks_adder #(.W(32), .FAST(FAST)) u_neg  (.a_i(~neg_in), .b_i(32'b0), .cin_i(1'b1),
                                          .sum_o(neg_out), .cout_o(unused_c0));
  ks_adder #(.W(32), .FAST(FAST)) u_negb (.a_i(~b_q), .b_i(32'b0), .cin_i(1'b1),
                                          .sum_o(negb_out), .cout_o(unused_c1));

  // One long-division step: bring down the next dividend bit, and if the
  // divisor fits, subtract it and set the quotient bit.
  logic [32:0] shifted, diff;
  assign shifted = {r_q, q_q[31]};
  ks_adder #(.W(33), .FAST(FAST)) u_sub (.a_i(shifted), .b_i(~{1'b0, b_q}), .cin_i(1'b1),
                                         .sum_o(diff), .cout_o(unused_c2));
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
        IDLE: if (start_i) state <= PREP;
        PREP: state <= ITER;
        ITER: if (count == 5'd31) state <= FIX;
        FIX:  state <= DONE;
        DONE: state <= IDLE;
        default: state <= IDLE;
      endcase
    end
  end

  always_ff @(posedge clk_i) begin
    case (state)
      IDLE: if (start_i) begin
        a_q   <= a_i;
        b_q   <= b_i;
        neg_a <= signed_i & a_i[31];
        neg_b <= signed_i & b_i[31];
        rem_q <= rem_i;
      end
      PREP: begin
        if (neg_b) b_q <= negb_out;
        q_q   <= neg_a ? neg_out : a_q;
        r_q   <= 32'b0;
        count <= 5'd0;
      end
      ITER: begin
        r_q   <= fits ? diff[31:0] : shifted[31:0];
        q_q   <= {q_q[30:0], fits};
        count <= count + 5'd1;
      end
      FIX: result_o <= neg_res ? neg_out : res_mag;
      default: ;
    endcase
  end

  assign busy_o = (state != IDLE) && (state != DONE);
  assign done_o = (state == DONE);

endmodule
