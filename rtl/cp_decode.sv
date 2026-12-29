`timescale 1ns / 1ps

// core_pipelined decode stage (ID) and the ID/EX register.
//
// Besides decoding, ID precomputes as much of EX's work as it can, so EX
// starts from flops:
//   * forwarding selects: which bypass (EX/MEM or MEM/WB) each operand
//     will need, compared here against the instructions now in EX and MEM
//     -- exact, because EX->MEM->WB always advance -- and resolved to a
//     one-hot choice, with the register-file value zeroed when a bypass
//     applies, so EX forwards with a single AND-OR;
//   * the one-hot ALU result select (ex_alu_decode) and branch-compare
//     type, and ALU operand B's imm-or-rs2 choice;
//   * the static branch prediction: backward branches predicted taken.
//   * M extension (M_EXT): the multiply's sign/high-half selects.
//
// Hazards:
//   * load_use_stall: the instruction in ID needs the result of a load
//     now in EX. It is held in ID one cycle (a bubble enters EX) and then
//     forwards the loaded value from WB -- there is no MEM-stage load
//     bypass, which would put the data memory's read delay in series with
//     the ALU. With LOAD_FMT_WB a load's value only exists (formatted) in
//     WB, so the stall also covers a matching load in MEM: the consumer
//     waits in ID until the load is in WB and reads the value through the
//     register file's write-through bypass (2 cycles right after a load,
//     1 cycle one instruction later). An aligned word needs no formatting:
//     it forwards from WB straight off the memory's register, one cycle
//     less (the core then keeps load_mem_i low). A multiply's product likewise only
//     exists at the end of MEM (mul_unit), so a multiply in EX stalls its
//     immediate consumer one cycle too; the product is a registered value
//     in WB, so it then forwards normally. With LOAD_FMT_WB the product
//     is finished in WB instead, and the core flags a multiply in MEM as
//     a load (load_mem_i), so it gets a load's second stall cycle too
//     (docs/m_extension_design.md).
//   * Bubbles (control fields forced to 0) on reset, in the first cycle
//     after reset (id_stale: ID holds no real instruction), for the
//     wrong-path instructions behind an EX redirect (flush_d, flush_d2)
//     or an ID prediction (predict_redirect_id_d), and on load_use_stall.
//     The newest wrong-path instruction -- the one in ID when EX's raw
//     flush fires -- is killed one step later, by ex_killed masking the
//     control fields while it is in EX: flush is the latest signal in the
//     core and this keeps it off nine flop resets.
// Only control fields are bubbled; data fields are captured every cycle,
// because their effects are always gated by a control field.
//
// Design history and measurements: docs/design-notes.md (stages 3c-3s).
module cp_decode #(
    parameter int PC_W        = 32,    // see cp_fetch.sv
    parameter bit FAST_ADDERS = 1'b1,  // see core_pipelined.sv
    parameter bit LOAD_FMT_WB = 1'b0,  // see core_pipelined.sv
    parameter bit M_EXT       = 1'b1,  // see core_pipelined.sv
    parameter bit WFI_EN      = 1'b0   // WFI sleeps while acc_busy_i (else it is a no-op)
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic [31:0] instr_id_i,
    input  logic [31:0] pc_id_i,
    input  logic [9:0]  rs_hz_id_i,       // {rs2, rs1}: low-fanout copy for the stall compare
    input  logic        ras_predict_id_i, // a predicted `ret` (predecoded at fetch)
    input  logic [31:0] ras_target_id_i,
    input  logic [31:0] rdata1_id_i,      // register file reads
    input  logic [31:0] rdata2_id_i,
    // The instruction now in MEM, for the MEM/WB forwarding compare.
    input  logic        reg_we_mem_i,
    input  logic [4:0]  rd_mem_i,
    /* verilator lint_off UNUSEDSIGNAL */   // LOAD_FMT_WB only
    input  logic        load_mem_i,       // the instruction in MEM is a load whose value comes late
    /* verilator lint_on UNUSEDSIGNAL */
    // Squash controls (see header).
    input  logic        flush_i,
    input  logic        flush_d_i,
    input  logic        flush_d2_i,
    input  logic        predict_redirect_id_d_i,
    input  logic        id_stale_i,
    input  logic        bp_dis_id_i,      // cp_bpred: this branch goes against the static guess
    // The divider (cp_execute): working, or presenting its result.
    /* verilator lint_off UNUSEDSIGNAL */   // M_EXT only
    input  logic        div_busy_i,
    input  logic        div_done_i,
    input  logic        acc_busy_i,       // WFI_EN: the accelerator works (registered)
    /* verilator lint_on UNUSEDSIGNAL */
    // WFI_EN: asleep, and not in the last cycle of it: no fetch is needed.
    output logic        sleep_o,
    output logic        quiet_o,          // EX, MEM and WB hold bubbles: their data registers may stand still

    output logic [4:0]  rs1_o,
    output logic [4:0]  rs2_o,
    output logic        load_use_stall_o,
    // Freeze fetch and decode, bubble into EX: a load-use stall, or a
    // divide in progress (see div_hold).
    output logic        stall_o,
    // ID-stage forwarding selects, for cp_execute's dedicated adder copies.
    output logic        fwd1_mem_id_o,
    output logic        fwd1_wbo_id_o,
    output logic        fwd2a_mem_id_o,
    output logic        fwd2a_wbo_id_o,
    output logic        fwd2_mem_id_o,    // rs2 selects, for the multiplier's operand copy
    output logic        fwd2_wbo_id_o,

    // ID/EX register: control (bubbled; effective, ex_killed-masked values).
    output logic        reg_we_ex_o,
    output logic        mem_read_ex_o,
    output logic        mem_write_ex_o,
    output logic        jal_ex_o,
    output logic        jalr_ex_o,
    output logic        branch_ex_o,
    output logic        ras_predict_ex_o,
    output logic        mul_ex_o,         // a multiply is in EX (M_EXT)
    output logic        div_ex_o,         // a divide is in EX (M_EXT): its start cycle
    // ID/EX register: data.
    output logic [31:0] rdata1_ex_o,      // zeroed when a bypass applies
    output logic [31:0] rdata2_ex_o,      // zeroed when a bypass applies
    output logic [31:0] alu_b_base_ex_o,  // imm or rs2; zeroed when a bypass applies
    output logic [31:0] imm_ex_o,
    output logic [31:0] pc_ex_o,
    output logic [31:0] pc_plus_4_ex_o,
    output logic [4:0]  rd_ex_o,
    output logic [4:0]  rs1_ex_o,
    output logic [11:0] alu_sel_ex_o,
    output logic        alu_sub_ex_o,
    output logic        fwd1_mem_ex_o,
    output logic        fwd1_wb_ex_o,
    output logic        fwd2_mem_ex_o,
    output logic        fwd2_wb_ex_o,
    output logic        fwd2a_mem_ex_o,
    output logic        fwd2a_wb_ex_o,
    output logic        predict_taken_ex_o,
    output logic [31:0] ras_target_ex_o,
    output logic [1:0]  mem_size_ex_o,
    output logic        mem_load_unsigned_ex_o,
    output logic        br_eq_ex_o,
    output logic        br_lt_ex_o,
    output logic        br_invert_ex_o,
    output logic        mul_a_signed_ex_o,
    output logic        mul_b_signed_ex_o,
    output logic        mul_hi_ex_o,
    output logic        div_signed_ex_o,
    output logic        div_rem_ex_o
);

  // ---- Decode ----
  logic [4:0]  rs1, rs2, rd_id;
  logic [31:0] imm_id;
  logic        reg_we_id, alu_src_b_id, branch_id, branch_taken_on_zero_id;
  logic [3:0]  alu_op_id;
  logic        jal_id, jalr_id, lui_id, auipc_id;
  logic        mem_read_id, mem_write_id, mem_load_unsigned_id;
  logic [1:0]  mem_size_id;

  decoder u_decoder (
      .instr_i                (instr_id_i),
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
  assign rs1_o = rs1;
  assign rs2_o = rs2;

  // M extension: opcode OP (0110011) with funct7 = 0000001. The base
  // decoder ignores all of funct7 but bit 5, so it already treats these as
  // R-type ALU ops (rs2 operand, writes rd); only the result is replaced,
  // by mul_unit's, in MEM. funct3: 000 MUL, 001 MULH, 010 MULHSU, 011 MULHU
  // 1xx: DIV, DIVU, REM, REMU (div_unit; signed = !funct3[0], remainder =
  // funct3[1]).
  logic mul_id, mul_a_signed_id, mul_b_signed_id, mul_hi_id;
  logic div_id, div_signed_id, div_rem_id;
  assign div_id        = M_EXT && instr_id_i[6:0] == 7'b0110011 && instr_id_i[31:25] == 7'b0000001 &&
                         instr_id_i[14];
  assign div_signed_id = !instr_id_i[12];
  assign div_rem_id    = instr_id_i[13];
  assign mul_id = M_EXT && instr_id_i[6:0] == 7'b0110011 && instr_id_i[31:25] == 7'b0000001 &&
                  !instr_id_i[14];
  assign mul_a_signed_id = instr_id_i[13:12] != 2'b11;   // MUL, MULH, MULHSU
  assign mul_b_signed_id = instr_id_i[13:12] == 2'b01 || instr_id_i[13:12] == 2'b00;  // MUL, MULH
  assign mul_hi_id       = instr_id_i[13:12] != 2'b00;   // MULH*

  logic [31:0] pc_plus_4_id;
  logic        pc4_unused_cout;
  ks_adder #(.W(PC_W), .FAST(FAST_ADDERS)) u_pc4 (.a_i(pc_id_i[PC_W-1:0]), .b_i(PC_W'(4)), .cin_i(1'b0),
      .sum_o(pc_plus_4_id[PC_W-1:0]), .cout_o(pc4_unused_cout));
  if (PC_W < 32) begin : g_pc4_hi
    assign pc_plus_4_id[31:PC_W] = '0;
  end

  // Static branch prediction: backward (negative offset) predicts taken.
  logic predict_taken_id;
  assign predict_taken_id = branch_id && (imm_id[31] ^ bp_dis_id_i);

  // ---- Forwarding selects (compared now, registered for EX) ----
  // reg_we_ex/rd_ex: the instruction now in EX, which will be in MEM when
  // this one reaches EX (EX/MEM bypass); reg_we_mem/rd_mem: the one now
  // in MEM, which will be in WB (MEM/WB bypass). x0 never forwards.
  logic reg_we_ex;
  logic [4:0] rd_ex;
  logic fwd1_mem_id, fwd1_wb_id, fwd2_mem_id, fwd2_wb_id;
  assign fwd1_mem_id = reg_we_ex    && rd_ex    != 5'd0 && rd_ex    == rs1;
  assign fwd1_wb_id  = reg_we_mem_i && rd_mem_i != 5'd0 && rd_mem_i == rs1;
  assign fwd2_mem_id = reg_we_ex    && rd_ex    != 5'd0 && rd_ex    == rs2;
  assign fwd2_wb_id  = reg_we_mem_i && rd_mem_i != 5'd0 && rd_mem_i == rs2;

  // Branch compare type (decoder: BEQ/BNE use ALU_SUB, BLT/BGE ALU_SLT,
  // BLTU/BGEU ALU_SLTU), and the taken-on-zero polarity folded together
  // with the prediction: in EX, mispredict = compare ^ br_invert.
  logic br_eq_id, br_lt_id, br_invert_id;
  assign br_eq_id     = alu_op_id == 4'b0010;
  assign br_lt_id     = alu_op_id == 4'b1001;
  assign br_invert_id = branch_taken_on_zero_id ^ predict_taken_id;

  // One-hot EX result select and subtract flag (see ex_alu.sv).
  logic [11:0] alu_sel_id;
  logic        alu_sub_id;
  ex_alu_decode u_alu_dec (
      .alu_op_i (alu_op_id),
      .jal_i    (jal_id),
      .jalr_i   (jalr_id),
      .lui_i    (lui_id),
      .auipc_i  (auipc_id),
      .sel_o    (alu_sel_id),
      .sub_o    (alu_sub_id)
  );

  // ALU operand B chosen now (imm or rs2), so EX only forwards it. Its
  // forwarding selects are suppressed when it's the immediate. rdata2
  // itself still travels separately for store data and branch compares.
  logic [31:0] alu_b_base_id;
  logic        fwd2a_mem_id, fwd2a_wb_id;
  assign alu_b_base_id = alu_src_b_id ? imm_id : rdata2_id_i;
  assign fwd2a_mem_id  = fwd2_mem_id && !alu_src_b_id;
  assign fwd2a_wb_id   = fwd2_wb_id  && !alu_src_b_id;

  // One-hot forwarding: EX/MEM wins over MEM/WB, and the register-file
  // value is zeroed when either bypass applies, so EX ORs three terms.
  logic        fwd1_wbo_id, fwd2_wbo_id, fwd2a_wbo_id;
  logic [31:0] rdata1_g_id, rdata2_g_id, alu_b_base_g_id;
  assign fwd1_wbo_id     = fwd1_wb_id  && !fwd1_mem_id;
  assign fwd2_wbo_id     = fwd2_wb_id  && !fwd2_mem_id;
  assign fwd2a_wbo_id    = fwd2a_wb_id && !fwd2a_mem_id;
  assign rdata1_g_id     = (fwd1_mem_id  || fwd1_wb_id)  ? 32'b0 : rdata1_id_i;
  assign rdata2_g_id     = (fwd2_mem_id  || fwd2_wb_id)  ? 32'b0 : rdata2_id_i;
  assign alu_b_base_g_id = (fwd2a_mem_id || fwd2a_wb_id) ? 32'b0 : alu_b_base_id;

  assign fwd1_mem_id_o  = fwd1_mem_id;
  assign fwd1_wbo_id_o  = fwd1_wbo_id;
  assign fwd2a_mem_id_o = fwd2a_mem_id;
  assign fwd2a_wbo_id_o = fwd2a_wbo_id;
  assign fwd2_mem_id_o  = fwd2_mem_id;
  assign fwd2_wbo_id_o  = fwd2_wbo_id;

  // ---- Load-use stall ----
  // Uses the low-fanout rs copy: the decoder's rs1/rs2 also select the
  // whole register-file read.
  logic mem_read_ex, mul_ex, stall_ex, stall_mem;
  assign stall_ex  = (mem_read_ex || mul_ex) && rd_ex != 5'd0 &&
                     (rd_ex == rs_hz_id_i[4:0] || rd_ex == rs_hz_id_i[9:5]);
  // A load in MEM can sit right behind a redirecting instruction now in
  // EX, so -- unlike stall_ex, which needs a load in EX -- this can hit an
  // instruction that is being squashed this cycle (the one-cycle
  // predict_redirect_id_d window, or flush_d/flush_d2). Stalling it would
  // hold that wrong-path instruction in ID past its squash and drop the
  // correct fetch behind it, so it is suppressed: a squashed instruction
  // needs no operands.
  assign stall_mem = LOAD_FMT_WB && load_mem_i && rd_mem_i != 5'd0 &&
                     (rd_mem_i == rs_hz_id_i[4:0] || rd_mem_i == rs_hz_id_i[9:5]) &&
                     !(predict_redirect_id_d_i || flush_d_i || flush_d2_i || id_stale_i);
  assign load_use_stall_o = stall_ex || stall_mem;

  // ---- Divide hold ----
  // A divide spends 37 cycles in the divider. From the cycle it reaches EX
  // (div_ex: the divider captures its operands; the divide itself goes on
  // into MEM as a bubble) until the divider presents the result (done),
  // fetch and decode are frozen and EX receives bubbles -- the load-use
  // stall's own mechanism -- while older instructions in MEM and WB drain.
  // At the done edge cp_execute puts the result into EX/MEM with the
  // divide's rd, and the stall drops: the next instruction enters EX one
  // cycle later, when the divide is in WB, and takes the value from the
  // WB bypass. No redirect can occur in the hold: EX holds only bubbles,
  // and a prediction in ID is gated by the stall.
  logic div_ex, div_hold, ex_killed;
  assign div_hold = div_ex || div_busy_i || div_done_i;

  // ---- Sleep (WFI, WFI_EN) ----
  // The divide hold's mechanism again: from the cycle WFI is in EX until
  // the accelerator is idle, the instruction after it waits in ID and EX
  // receives bubbles. So the core makes no memory access, and with the
  // fetch off (sleep_o) nothing in it switches but the clock. In the last
  // cycle (acc_busy_i low) the instruction memory reads again: the word
  // at pc, which the instruction register takes when the hold drops. If
  // the accelerator is idle already, WFI costs two cycles. It is a level,
  // not an event, so there is nothing to miss; as RISC-V allows wakeups
  // without a reason, software waits in a loop.
  logic wfi_id, wfi_ex_q, sleep_q, sleep_hold;
  if (WFI_EN) begin : g_wfi
    assign wfi_id = instr_id_i == 32'h1050_0073;
    always_ff @(posedge clk_i) begin
      if (!rst_ni) sleep_q <= 1'b0;
      else         sleep_q <= (wfi_ex_q && !ex_killed) || (sleep_q && acc_busy_i);
    end
    assign sleep_hold = (wfi_ex_q && !ex_killed) || sleep_q;
    assign sleep_o    = sleep_q && acc_busy_i;
  end else begin : g_no_wfi
    assign wfi_id     = 1'b0;
    assign sleep_q    = 1'b0;
    assign sleep_hold = 1'b0;
    assign sleep_o    = 1'b0;
  end
  assign stall_o  = load_use_stall_o || div_hold || sleep_hold;

  // ---- ID/EX register: control fields ----
  logic reg_we_ex_q, mem_write_ex_q, jal_ex_q, jalr_ex_q;
  logic branch_ex_q, ras_predict_ex_q, mem_read_ex_q, mul_ex_q, div_ex_q;

  always_ff @(posedge clk_i) begin
    if (!rst_ni || id_stale_i || flush_d_i || flush_d2_i || predict_redirect_id_d_i || stall_o) begin
      reg_we_ex_q      <= 1'b0;
      mem_write_ex_q   <= 1'b0;
      jal_ex_q         <= 1'b0;
      jalr_ex_q        <= 1'b0;
      branch_ex_q      <= 1'b0;
      ras_predict_ex_q <= 1'b0;
      mem_read_ex_q    <= 1'b0;
      mul_ex_q         <= 1'b0;
      div_ex_q         <= 1'b0;
      wfi_ex_q         <= 1'b0;
    end else begin
      reg_we_ex_q      <= reg_we_id;
      jal_ex_q         <= jal_id;
      jalr_ex_q        <= jalr_id;
      branch_ex_q      <= branch_id;
      ras_predict_ex_q <= ras_predict_id_i;
      mem_read_ex_q    <= mem_read_id;
      mem_write_ex_q   <= mem_write_id;
      mul_ex_q         <= mul_id;
      div_ex_q         <= div_id;
      wfi_ex_q         <= wfi_id;
    end
  end

  // The instruction that was in ID when EX's flush fired is now in EX:
  // mask its control fields for that one cycle (it cannot flush itself).
  // A copy of cp_execute's flush_d, kept apart: that one is on the way to the instruction memory's address.
  keep_reg #(.W(1), .COPY(70)) u_killed (.clk_i(clk_i), .en_i(1'b1), .d_i(rst_ni && flush_i), .q_o(ex_killed));

  assign reg_we_ex = reg_we_ex_q && !ex_killed;
  assign mem_read_ex = mem_read_ex_q && !ex_killed;
  assign mul_ex      = mul_ex_q      && !ex_killed;
  assign mul_ex_o    = mul_ex;
  assign div_ex      = div_ex_q      && !ex_killed;
  assign div_ex_o    = div_ex;
  assign reg_we_ex_o      = reg_we_ex;
  assign mem_read_ex_o    = mem_read_ex;
  assign mem_write_ex_o   = mem_write_ex_q   && !ex_killed;
  assign jal_ex_o         = jal_ex_q         && !ex_killed;
  assign jalr_ex_o        = jalr_ex_q        && !ex_killed;
  assign branch_ex_o      = branch_ex_q      && !ex_killed;
  assign ras_predict_ex_o = ras_predict_ex_q && !ex_killed;

  // ---- ID/EX register: data fields (no reset) ----
  // While the core sleeps or divides, EX, MEM and WB hold bubbles after the first cycle, so
  // none of their data registers needs a clock.
  assign quiet_o = sleep_q || div_busy_i;
  localparam int EXW = $bits({
      rdata1_ex_o, rdata2_ex_o, imm_ex_o, pc_ex_o, pc_plus_4_ex_o, rd_ex,
      rs1_ex_o, alu_sel_ex_o, alu_sub_ex_o, alu_b_base_ex_o, fwd2a_mem_ex_o, fwd2a_wb_ex_o,
      predict_taken_ex_o, ras_target_ex_o, mem_size_ex_o, mem_load_unsigned_ex_o, fwd1_mem_ex_o, fwd1_wb_ex_o,
      fwd2_mem_ex_o, fwd2_wb_ex_o, br_eq_ex_o, br_lt_ex_o, br_invert_ex_o, mul_a_signed_ex_o,
      mul_b_signed_ex_o, mul_hi_ex_o, div_signed_ex_o, div_rem_ex_o});
  nn_regw #(.W(EXW)) u_ex (.clk_i(clk_i), .en_i(!quiet_o),
      .d_i({
      rdata1_g_id, rdata2_g_id, imm_id, pc_id_i, pc_plus_4_id, rd_id,
      rs1, alu_sel_id, alu_sub_id, alu_b_base_g_id, fwd2a_mem_id, fwd2a_wbo_id,
      predict_taken_id, ras_target_id_i, mem_size_id, mem_load_unsigned_id, fwd1_mem_id, fwd1_wbo_id,
      fwd2_mem_id, fwd2_wbo_id, br_eq_id, br_lt_id, br_invert_id, mul_a_signed_id,
      mul_b_signed_id, mul_hi_id, div_signed_id, div_rem_id}),
      .q_o({
      rdata1_ex_o, rdata2_ex_o, imm_ex_o, pc_ex_o, pc_plus_4_ex_o, rd_ex,
      rs1_ex_o, alu_sel_ex_o, alu_sub_ex_o, alu_b_base_ex_o, fwd2a_mem_ex_o, fwd2a_wb_ex_o,
      predict_taken_ex_o, ras_target_ex_o, mem_size_ex_o, mem_load_unsigned_ex_o, fwd1_mem_ex_o, fwd1_wb_ex_o,
      fwd2_mem_ex_o, fwd2_wb_ex_o, br_eq_ex_o, br_lt_ex_o, br_invert_ex_o, mul_a_signed_ex_o,
      mul_b_signed_ex_o, mul_hi_ex_o, div_signed_ex_o, div_rem_ex_o}));
  assign rd_ex_o = rd_ex;

endmodule
