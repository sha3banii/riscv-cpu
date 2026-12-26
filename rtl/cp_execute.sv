`timescale 1ns / 1ps

// core_pipelined execute stage (EX) and the EX/MEM register.
//
//   * Forwarding: each operand is the one-hot OR of result_mem (EX/MEM
//     bypass), wdata_wb (MEM/WB bypass) and the register-file value, with
//     every select and value coming from a flop (see cp_decode). Loads
//     never forward from MEM: cp_decode's load-use stall makes their
//     consumers forward from WB.
//   * ex_alu: all ALU operations plus the pc+4 / imm / pc+imm results,
//     one-hot selected; one adder for ADD/SUB/SLT/SLTU.
//   * A dedicated branch comparator and a dedicated address adder (AGU,
//     rs1 + imm: load/store addresses and JALR targets), each in parallel
//     with the ALU rather than behind it.
//   * Redirect: a mispredicted branch, or a JALR not correctly predicted
//     by the return-address stack, raises flush. The redirect itself is
//     registered (flush_d, pc_redirect_target_d) before fetch uses it, so
//     the PC never waits on this stage's compare; the cost is one extra
//     wrong-path instruction, squashed via flush_d2.
//
// DUP_CRITICAL (ASIC): the two adders get their own forwarded-operand
// copies and select flops (keep_dup.sv), so the carry chains don't share
// a heavily loaded operand net with the shifter and logic ops.
//
// Design history and measurements: docs/design-notes.md (stages 3d-3o).
module cp_execute #(
    parameter bit FAST_ADDERS  = 1'b1,
    parameter bit DUP_CRITICAL = 1'b1,
    parameter bit M_EXT        = 1'b1,  // multiplier (see core_pipelined.sv)
    parameter int PC_W         = 32,    // see cp_fetch
    parameter bit MUL_LATE     = 1'b0   // product ready in WB, not MEM (LOAD_FMT_WB)
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    // ID/EX register (see cp_decode).
    input  logic        reg_we_ex_i,
    input  logic        mem_read_ex_i,
    input  logic        jalr_ex_i,
    input  logic        branch_ex_i,
    input  logic        ras_predict_ex_i,
    input  logic [31:0] rdata1_ex_i,
    input  logic [31:0] rdata2_ex_i,
    input  logic [31:0] alu_b_base_ex_i,
    input  logic [31:0] imm_ex_i,
    input  logic [31:0] pc_ex_i,
    input  logic [31:0] pc_plus_4_ex_i,
    input  logic [4:0]  rd_ex_i,
    input  logic [11:0] alu_sel_ex_i,
    input  logic        alu_sub_ex_i,
    input  logic        fwd1_mem_ex_i,
    input  logic        fwd1_wb_ex_i,
    input  logic        fwd2_mem_ex_i,
    input  logic        fwd2_wb_ex_i,
    input  logic        fwd2a_mem_ex_i,
    input  logic        fwd2a_wb_ex_i,
    input  logic        predict_taken_ex_i,
    input  logic [31:0] ras_target_ex_i,
    input  logic [1:0]  mem_size_ex_i,
    input  logic        mem_load_unsigned_ex_i,
    input  logic        br_eq_ex_i,
    input  logic        br_lt_ex_i,
    input  logic        br_invert_ex_i,
    // M extension: a multiply in EX and its decoded selects (cp_decode).
    /* verilator lint_off UNUSEDSIGNAL */   // unused without M_EXT
    input  logic        mul_ex_i,
    input  logic        mul_a_signed_ex_i,
    input  logic        mul_b_signed_ex_i,
    input  logic        mul_hi_ex_i,
    input  logic        div_ex_i,          // a divide in EX: its start cycle
    input  logic        div_signed_ex_i,
    input  logic        div_rem_ex_i,
    /* verilator lint_on UNUSEDSIGNAL */
    // ID-stage forwarding selects, for the DUP_CRITICAL adder copies.
    /* verilator lint_off UNUSEDSIGNAL */   // unused without DUP_CRITICAL
    input  logic        fwd1_mem_id_i,
    input  logic        fwd1_wbo_id_i,
    input  logic        fwd2a_mem_id_i,
    input  logic        fwd2a_wbo_id_i,
    input  logic        fwd2_mem_id_i,    // rs2 selects, for the multiplier's copy
    input  logic        fwd2_wbo_id_i,
    /* verilator lint_on UNUSEDSIGNAL */
    // MEM/WB value, for the MEM/WB bypass.
    input  logic [31:0] wdata_wb_i,
    // ID-stage prediction (from cp_fetch), registered here.
    input  logic        predict_redirect_id_i,

    // To the data memory (it registers address/data itself).
    output logic [31:0] agu_sum_ex_o,
    output logic [31:0] rdata2_ex_fwd_o,
    // Branch/JALR verification.
    output logic        mispredict_ex_o,
    output logic        ras_target_mismatch_ex_o,
    output logic        flush_o,
    output logic        flush_d_o,
    output logic        flush_d2_o,
    output logic [31:0] pc_redirect_target_d_o,
    output logic        predict_redirect_id_d_o,
    output logic [31:0] pc_plus_imm_ex_o,   // a branch's or JAL's target, for cp_bpred
    // EX/MEM register.
    output logic [31:0] result_mem_o,
    output logic        reg_we_mem_o,
    output logic [4:0]  rd_mem_o,
    output logic        ld_res_mem_o,
    output logic [3:0]  ld_b0_mem_o,
    output logic [2:0]  ld_b1_mem_o,
    output logic        ld_hi_mem_o,
    output logic [3:0]  ld_sgn_b_mem_o,
    output logic [2:0]  ld_sgn_h_mem_o,
    // M extension: a multiply is in MEM, and its product (valid late in
    // MEM; replaces result_mem on the way into MEM/WB).
    output logic        mul_mem_o,
    output logic [31:0] mul_result_mem_o,
    // Divider: hold controls for cp_decode; the result, injected into
    // EX/MEM at done (div_mem_o marks it there), is div_result_o.
    output logic        div_busy_o,
    output logic        div_done_o,
    output logic        div_mem_o,
    output logic [31:0] div_result_o
);

  logic [31:0] result_mem;

  // ---- Forwarding (one-hot: at most one term is nonzero) ----
  logic [31:0] rdata1_ex_fwd, rdata2_ex_fwd, alu_b_ex;
  assign rdata1_ex_fwd = ({32{fwd1_mem_ex_i}}  & result_mem) |
                         ({32{fwd1_wb_ex_i}}   & wdata_wb_i) | rdata1_ex_i;
  assign rdata2_ex_fwd = ({32{fwd2_mem_ex_i}}  & result_mem) |
                         ({32{fwd2_wb_ex_i}}   & wdata_wb_i) | rdata2_ex_i;
  assign alu_b_ex      = ({32{fwd2a_mem_ex_i}} & result_mem) |
                         ({32{fwd2a_wb_ex_i}}  & wdata_wb_i) | alu_b_base_ex_i;
  assign rdata2_ex_fwd_o = rdata2_ex_fwd;

  // Dedicated operand copies for the ALU adder and the AGU (DUP_CRITICAL);
  // identical values to rdata1_ex_fwd / alu_b_ex.
  logic [31:0] rdata1_add_ex, alu_b_add_ex, rdata1_agu_ex;
  // The multiplier's operands (rs1, rs2: M ops are R-type); see
  // g_mul_copy below.
  /* verilator lint_off UNUSEDSIGNAL */   // unused without M_EXT
  logic [31:0] rdata1_mul_ex, rdata2_mul_ex, rdata1_mul2_ex, rdata2_mul2_ex;
  /* verilator lint_on UNUSEDSIGNAL */
  if (DUP_CRITICAL) begin : g_fwd_dup
    logic [1:0] fsel_a_add, fsel_b_add, fsel_a_agu;
    keep_reg #(.W(2), .COPY(1)) u_fsel_a_add (
        .clk_i(clk_i), .en_i(1'b1), .d_i({fwd1_mem_id_i, fwd1_wbo_id_i}), .q_o(fsel_a_add));
    keep_reg #(.W(2), .COPY(2)) u_fsel_b_add (
        .clk_i(clk_i), .en_i(1'b1), .d_i({fwd2a_mem_id_i, fwd2a_wbo_id_i}), .q_o(fsel_b_add));
    keep_reg #(.W(2), .COPY(3)) u_fsel_a_agu (
        .clk_i(clk_i), .en_i(1'b1), .d_i({fwd1_mem_id_i, fwd1_wbo_id_i}), .q_o(fsel_a_agu));
    keep_fwd #(.COPY(1)) u_fwd_a_add (
        .sel_a_i(fsel_a_add[1]), .a_i(result_mem), .sel_b_i(fsel_a_add[0]), .b_i(wdata_wb_i),
        .c_i(rdata1_ex_i), .y_o(rdata1_add_ex));
    keep_fwd #(.COPY(2)) u_fwd_b_add (
        .sel_a_i(fsel_b_add[1]), .a_i(result_mem), .sel_b_i(fsel_b_add[0]), .b_i(wdata_wb_i),
        .c_i(alu_b_base_ex_i), .y_o(alu_b_add_ex));
    keep_fwd #(.COPY(3)) u_fwd_a_agu (
        .sel_a_i(fsel_a_agu[1]), .a_i(result_mem), .sel_b_i(fsel_a_agu[0]), .b_i(wdata_wb_i),
        .c_i(rdata1_ex_i), .y_o(rdata1_agu_ex));
  end else begin : g_fwd_shared
    assign rdata1_add_ex = rdata1_ex_fwd;
    assign alu_b_add_ex  = alu_b_ex;
    assign rdata1_agu_ex = rdata1_ex_fwd;
  end

  // The multiplier's own operand copies, in both configurations: on the
  // ASIC each operand bit would otherwise add ~64 gate loads to the shared
  // nets; on the FPGA a copy (with its own select flops) can sit by the
  // DSP column, where the shared forwarding LUTs were 2.2ns of routing
  // away (Vivado, 2026-12-20).
  if (M_EXT) begin : g_mul_copy
    // Four operand copies: rs1 and rs2, twice each (each copy feeds half
    // the multiplier's tiles; mul_unit's a2_i/b2_i). Each copy's forwarding
    // selects are registered once per byte (keep_reg COPY 8..23, one
    // instance each so synthesis cannot merge them), so a select flop
    // drives 8 mux bits, not 32: with one select pair per copy its buffer
    // tree was ~0.9ns of the TT stage-1 path (2026-12-20).
    logic [4*32-1:0] mul_ops;
    for (genvar k = 0; k < 4; k++) begin : g_op
      logic [3:0] sel_mem, sel_wbo;
      for (genvar y = 0; y < 4; y++) begin : g_byte
        logic [1:0] q;
        keep_reg #(.W(2), .COPY(8 + 4*k + y)) u_fsel (
            .clk_i(clk_i), .en_i(1'b1),
            .d_i((k % 2 == 0) ? {fwd1_mem_id_i, fwd1_wbo_id_i} : {fwd2_mem_id_i, fwd2_wbo_id_i}),
            .q_o(q));
        assign sel_mem[y] = q[1];
        assign sel_wbo[y] = q[0];
      end
      keep_fwd #(.COPY(4 + k), .NSEL(4)) u_fwd (
          .sel_a_i(sel_mem), .a_i(result_mem), .sel_b_i(sel_wbo), .b_i(wdata_wb_i),
          .c_i((k % 2 == 0) ? rdata1_ex_i : rdata2_ex_i), .y_o(mul_ops[32*k +: 32]));
    end
    assign rdata1_mul_ex  = mul_ops[31:0];
    assign rdata2_mul_ex  = mul_ops[63:32];
    assign rdata1_mul2_ex = mul_ops[95:64];
    assign rdata2_mul2_ex = mul_ops[127:96];
  end else begin : g_no_mul_copy
    assign rdata1_mul_ex  = rdata1_ex_fwd;
    assign rdata2_mul_ex  = rdata2_ex_fwd;
    assign rdata1_mul2_ex = rdata1_ex_fwd;
    assign rdata2_mul2_ex = rdata2_ex_fwd;
  end

  // ---- Multiplier (M extension): stage 1 here in EX, stage 2 in MEM ----
  // (and with MUL_LATE the final add in WB: mul_result_mem_o is then a WB
  // value, despite its name).
  if (M_EXT) begin : g_mul
    mul_unit #(.TILED(FAST_ADDERS), .FINAL_LATE(MUL_LATE)) u_mul (
        .clk_i     (clk_i),
        .en_i      (mul_ex_i),
        .a_i       (rdata1_mul_ex),
        .b_i       (rdata2_mul_ex),
        .a2_i      (rdata1_mul2_ex),
        .b2_i      (rdata2_mul2_ex),
        .a_signed_i(mul_a_signed_ex_i),
        .b_signed_i(mul_b_signed_ex_i),
        .hi_i      (mul_hi_ex_i),
        .result_o  (mul_result_mem_o)
    );
    always_ff @(posedge clk_i) begin
      if (!rst_ni) mul_mem_o <= 1'b0;
      else         mul_mem_o <= mul_ex_i;
    end
  end else begin : g_no_mul
    assign mul_result_mem_o = 32'b0;
    assign mul_mem_o        = 1'b0;
  end

  // ---- Divider (M extension): iterative, see cp_decode's divide hold ----
  // Started by the divide's one cycle in EX, on the multiplier's operand
  // copies (forwarded values, captured: the forwarding sources move on
  // while the divider works). The divide's rd is kept here until done,
  // when the EX/MEM register takes it, with the result, instead of the
  // bubble in EX.
  logic [4:0] div_rd_q;
  logic       div_inject;
  if (M_EXT) begin : g_div
    div_unit #(.FAST(FAST_ADDERS)) u_div (
        .clk_i   (clk_i),
        .rst_ni  (rst_ni),
        .start_i (div_ex_i),
        .a_i     (rdata1_mul2_ex),
        .b_i     (rdata2_mul2_ex),
        .signed_i(div_signed_ex_i),
        .rem_i   (div_rem_ex_i),
        .busy_o  (div_busy_o),
        .done_o  (div_done_o),
        .result_o(div_result_o)
    );
    always_ff @(posedge clk_i) if (div_ex_i) div_rd_q <= rd_ex_i;
    assign div_inject = div_done_o;
    always_ff @(posedge clk_i) begin
      if (!rst_ni) div_mem_o <= 1'b0;
      else         div_mem_o <= div_inject;
    end
  end else begin : g_no_div
    assign div_busy_o   = 1'b0;
    assign div_done_o   = 1'b0;
    assign div_result_o = 32'b0;
    assign div_mem_o    = 1'b0;
    assign div_inject   = 1'b0;
    assign div_rd_q     = 5'd0;
  end

  // ---- ALU and the instruction's (non-load) result ----
  logic [31:0] pc_plus_imm_ex;
  assign pc_plus_imm_ex = pc_ex_i + imm_ex_i;

  logic [31:0] result_ex;
  ex_alu #(.FAST(FAST_ADDERS)) u_ex_alu (
      .a_i           (rdata1_ex_fwd),
      .b_i           (alu_b_ex),
      .a_add_i       (rdata1_add_ex),
      .b_add_i       (alu_b_add_ex),
      .sub_i         (alu_sub_ex_i),
      .sel_i         (alu_sel_ex_i),
      .pc_plus_4_i   (pc_plus_4_ex_i),
      .imm_i         (imm_ex_i),
      .pc_plus_imm_i (pc_plus_imm_ex),
      .result_o      (result_ex)
  );

  // ---- Branch comparator ----
  // Is the branch's "SUB/SLT/SLTU result" nonzero: a != b, a < b signed,
  // or a < b unsigned. Signed: if the signs differ, a is less iff a is
  // negative; otherwise the unsigned order is the signed order.
  // Unsigned a < b is the borrow out of a - b: a + ~b + 1 carries out iff
  // a >= b. Built on ks_adder (log-depth with FAST_ADDERS) rather than a
  // behavioral `<`, whose structure is left to synthesis: after the
  // divider was added, ABC built it as a chain of or4 gates and this path
  // went from ~11ns to ~13.5ns at SS (2026-12-20).
  logic cmp_ltu, cmp_lt, cmp_nz_ex;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] cmp_diff_unused;
  /* verilator lint_on UNUSEDSIGNAL */
  logic        cmp_cout;
  ks_adder #(.W(32), .FAST(FAST_ADDERS)) u_cmp_sub (
      .a_i(rdata1_ex_fwd), .b_i(~rdata2_ex_fwd), .cin_i(1'b1),
      .sum_o(cmp_diff_unused), .cout_o(cmp_cout));
  assign cmp_ltu   = !cmp_cout;
  assign cmp_lt    = (rdata1_ex_fwd[31] ^ rdata2_ex_fwd[31]) ? rdata1_ex_fwd[31] : cmp_ltu;
  logic cmp_eq, ret_eq;
  fast_eq #(.W(32)) u_cmp_eq (.a_i(rdata1_ex_fwd), .b_i(rdata2_ex_fwd), .eq_o(cmp_eq));
  assign cmp_nz_ex = br_eq_ex_i ? !cmp_eq :
                     br_lt_ex_i ? cmp_lt : cmp_ltu;

  // taken = cmp_nz ^ taken_on_zero; mispredict = taken != predicted, with
  // taken_on_zero ^ predicted folded into br_invert in ID.
  assign mispredict_ex_o = branch_ex_i && (cmp_nz_ex ^ br_invert_ex_i);

  // ---- Address generation: rs1 + imm (loads, stores, JALR) ----
  logic [31:0] agu_sum_ex;
  logic        agu_unused_cout;
  ks_adder #(.W(32), .FAST(FAST_ADDERS)) u_agu (
      .a_i   (rdata1_agu_ex),
      .b_i   (imm_ex_i),
      .cin_i (1'b0),
      .sum_o (agu_sum_ex),
      .cout_o(agu_unused_cout)
  );
  assign agu_sum_ex_o = agu_sum_ex;

  // A predicted `ret` has imm = 0 (see cp_fetch/imem predecode), so its
  // real target is {rs1[31:1], 0}: verified by an equality compare, with
  // no adder in front. Only meaningful when ras_predict_ex is set.
  logic [31:0] jalr_target_ex;
  assign jalr_target_ex           = {agu_sum_ex[31:1], 1'b0};
  fast_eq #(.W(PC_W)) u_ret_eq (.a_i({rdata1_ex_fwd[PC_W-1:1], 1'b0}), .b_i(ras_target_ex_i[PC_W-1:0]), .eq_o(ret_eq));
  assign ras_target_mismatch_ex_o = !ret_eq;

  // ---- Redirect ----
  // A mispredicted branch's correct target is whichever path fetch did
  // not take: pc+4 if it was predicted taken, pc+imm otherwise -- chosen
  // by the prediction flop alone, so the compare isn't in the target mux.
  // A JAL never redirects here (fetch handles it in ID).
  logic        flush;
  logic [31:0] pc_redirect_target_ex;
  assign flush = (jalr_ex_i && (!ras_predict_ex_i || ras_target_mismatch_ex_o)) || mispredict_ex_o;
  assign pc_redirect_target_ex =
      jalr_ex_i          ? jalr_target_ex :
      predict_taken_ex_i ? pc_plus_4_ex_i :
                           pc_plus_imm_ex;
  assign flush_o = flush;
  assign pc_plus_imm_ex_o = pc_plus_imm_ex;
  localparam logic [31:0] PC_MASK = 32'((33'd1 << PC_W) - 33'd1);

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      flush_d_o               <= 1'b0;
      flush_d2_o              <= 1'b0;
      predict_redirect_id_d_o <= 1'b0;
    end else begin
      flush_d_o               <= flush;
      pc_redirect_target_d_o  <= pc_redirect_target_ex & PC_MASK;
      flush_d2_o              <= flush_d_o;
      predict_redirect_id_d_o <= predict_redirect_id_i;
    end
  end

  // ---- Load formatting, decode half ----
  // Byte-lane / sign / load-vs-result selects for cp_memory's AND-OR,
  // from EX values only, so none of it is on the data memory's read path.
  logic        ld_res_ex;
  logic [3:0]  ld_b0_ex, ld_sgn_b_ex;
  logic [2:0]  ld_b1_ex, ld_sgn_h_ex;
  logic        ld_hi_ex;
  load_fmt_decode u_ld_dec (
      .is_load_i (mem_read_ex_i),
      .size_i    (mem_size_ex_i),
      .unsigned_i(mem_load_unsigned_ex_i),
      .off_i     (agu_sum_ex[1:0]),
      .b0_lane_o (ld_b0_ex),
      .b1_lane_o (ld_b1_ex),
      .hi_word_o (ld_hi_ex),
      .sgn_b_o   (ld_sgn_b_ex),
      .sgn_h_o   (ld_sgn_h_ex),
      .sel_res_o (ld_res_ex)
  );

  // ---- EX/MEM register ----
  always_ff @(posedge clk_i) begin
    // A divide in EX goes on as a bubble (it writes at done, see g_div).
    if (!rst_ni) reg_we_mem_o <= 1'b0;
    else         reg_we_mem_o <= (reg_we_ex_i && !div_ex_i) || (div_inject && div_rd_q != 5'd0);
  end

  // Data fields need no reset: they only matter when reg_we_wb is set.
  always_ff @(posedge clk_i) begin
    result_mem     <= result_ex;
    rd_mem_o       <= div_inject ? div_rd_q : rd_ex_i;
    ld_res_mem_o   <= ld_res_ex;
    ld_b0_mem_o    <= ld_b0_ex;
    ld_b1_mem_o    <= ld_b1_ex;
    ld_hi_mem_o    <= ld_hi_ex;
    ld_sgn_b_mem_o <= ld_sgn_b_ex;
    ld_sgn_h_mem_o <= ld_sgn_h_ex;
  end
  assign result_mem_o = result_mem;

endmodule
