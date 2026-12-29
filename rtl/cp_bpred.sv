`timescale 1ns / 1ps

// core_pipelined branch prediction: where taken jumps go, and which way
// branches go. Looked up with the fetch PC, so a predicted-taken jump costs
// no cycle (cp_fetch's ID-stage redirect costs one, a wrong guess three).
// The lookup is done a cycle ahead, with the address that comes next unless fetch jumps, and
// its answer registered: in the fetch cycle itself it was the chip's slowest path (tag compare, next PC,
// wires to the instruction SRAMs). So the first instruction after a predicted jump is not predicted here.
//
//   * Targets: BTB_N entries, direct-mapped, each {pc tag, target, backward,
//     jal}. The tag is the whole rest of the PC and the instruction memory
//     only changes in reset, so a hit is always this very instruction and its
//     target always right: EX has only the direction to check.
//   * Directions: BHT_N untagged 2-bit counters of how often a branch went
//     *against* the static guess (backward taken, forward not). Reset to 0,
//     an unknown branch is guessed statically, and branches sharing a counter
//     mostly agree with it. dis_id_o travels with the instruction; cp_fetch
//     uses the same bit for branches whose target isn't stored.
// Sizes: CoreMark trace, docs/nn_accel.md. Returns stay with cp_ras.
// Learned in EX, written a cycle later (the outcome is EX's latest signal).
module cp_bpred #(
    parameter int PC_W  = 14,
    parameter int BTB_N = 8,
    parameter int BHT_N = 64
) (
    input  logic            clk_i,
    input  logic            rst_ni,
    input  logic            stall_i,         // IF/ID holds
    input  logic [PC_W-1:0] pc_ahead_i,      // the next PC, if ahead_i
    input  logic            ahead_i,
    input  logic            pc_we_i,         // the PC moves on
    output logic            hit_o,           // continue at target_o
    output logic [PC_W-1:0] target_o,
    output logic            hit_id_o,        // the instruction in ID was predicted here
    output logic            dis_id_o,        // go against the static guess
    // The instruction in EX (zero for squashed ones).
    input  logic            branch_ex_i,
    input  logic            jal_ex_i,
    input  logic            mispredict_ex_i, // a branch: not as guessed (the latest signal of EX)
    input  logic            predict_ex_i,    // a branch: guessed taken
    input  logic            back_ex_i,
    input  logic [PC_W-1:0] pc_ex_i,
    input  logic [PC_W-1:0] target_ex_i
);

  localparam int BI = $clog2(BTB_N);
  localparam int HI = $clog2(BHT_N);
  localparam int TW = PC_W - 2 - BI;
  localparam int EW = TW + (PC_W - 2) + 2;

  // ---- Lookup ----
  logic [BTB_N-1:0] valid_q;
  logic [EW-1:0]    btb [0:BTB_N-1];
  logic [1:0]       bht [0:BHT_N-1];
  logic [EW-1:0]    e;
  logic [1:0]       ctr_a, ctr_if, ctr_id, ctr_ex;
  logic             hit_ex, hit_a;
  logic             known_if, known_id, known_ex;   // the counter was read: learn from it
  assign e        = btb[pc_ahead_i[2 +: BI]];
  assign ctr_a    = bht[pc_ahead_i[2 +: HI]];
  logic tag_eq;
  fast_eq #(.W(TW)) u_tag (.a_i(e[EW-1 -: TW]), .b_i(pc_ahead_i[PC_W-1 -: TW]), .eq_o(tag_eq));
  assign hit_a    = valid_q[pc_ahead_i[2 +: BI]] && tag_eq &&
                    (e[0] || (e[1] ^ ctr_a[1]));
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      hit_o    <= 1'b0;
      known_if <= 1'b0;
      ctr_if   <= 2'd0;
    end else if (pc_we_i) begin
      hit_o    <= ahead_i && hit_a;
      known_if <= ahead_i;
      ctr_if   <= ahead_i ? ctr_a : 2'd0;
    end
  end
  nn_reg #(.W(PC_W-2)) u_target (.clk_i(clk_i), .en_i(pc_we_i), .d_i(e[2 +: PC_W-2]), .q_o(target_o[PC_W-1:2]));
  assign target_o[1:0] = 2'b00;
  assign dis_id_o = ctr_id[1];

  always_ff @(posedge clk_i) begin
    if (!rst_ni)       hit_id_o <= 1'b0;
    else if (!stall_i) hit_id_o <= hit_o;
    if (!stall_i)      {known_id, ctr_id} <= {known_if, ctr_if};
    {known_ex, ctr_ex} <= {known_id, ctr_id};
    hit_ex <= hit_id_o;
  end

  // ---- Learn ----
  // mispredict_ex_i goes into a flip-flop as it is; what it means is worked out behind it.
  logic            br_q, brj_q, mis_q, pred_q, hit_q, new_q, against_q, taken_q, back_q, jal_q;
  assign taken_q   = mis_q ^ pred_q;
  assign against_q = taken_q ^ back_q;
  assign new_q     = brj_q && (jal_q || taken_q) && !hit_q;
  logic [1:0]      ctr_q, ctr_new;
  logic [PC_W-1:2] pc_q, tgt_q;
  always_ff @(posedge clk_i) begin
    br_q      <= rst_ni && branch_ex_i && known_ex;
    brj_q     <= rst_ni && (branch_ex_i || jal_ex_i);
    mis_q     <= mispredict_ex_i;
    pred_q    <= predict_ex_i;
    hit_q     <= hit_ex;
    back_q    <= back_ex_i;
    jal_q     <= jal_ex_i;
    ctr_q     <= ctr_ex;
  end
  nn_reg #(.W(2*PC_W-4)) u_learn (.clk_i(clk_i), .en_i(branch_ex_i || jal_ex_i),
      .d_i({pc_ex_i[PC_W-1:2], target_ex_i[PC_W-1:2]}), .q_o({pc_q, tgt_q}));
  assign ctr_new = against_q ? (ctr_q == 2'd3 ? 2'd3 : ctr_q + 2'd1)
                             : (ctr_q == 2'd0 ? 2'd0 : ctr_q - 2'd1);

  for (genvar i = 0; i < BTB_N; i++) begin : g_btb
    logic we;
    assign we = new_q && pc_q[2 +: BI] == BI'(i);
    always_ff @(posedge clk_i) begin
      if (!rst_ni) valid_q[i] <= 1'b0;
      else if (we) valid_q[i] <= 1'b1;
    end
    nn_reg #(.W(EW)) u_e (.clk_i(clk_i), .en_i(we), .d_i({pc_q[PC_W-1 -: TW], tgt_q, back_q, jal_q}), .q_o(btb[i]));
  end

  // Eight counters share a clock enable; reset clears all.
  for (genvar g = 0; g < BHT_N / 8; g++) begin : g_bht
    logic [15:0] d, q;
    logic        we;
    assign we = br_q && pc_q[5 +: HI-3] == (HI-3)'(g);
    for (genvar k = 0; k < 8; k++) begin : g_c
      assign d[2*k +: 2]  = !rst_ni ? 2'd0 : (pc_q[4:2] == 3'(k)) ? ctr_new : q[2*k +: 2];
      assign bht[8*g + k] = q[2*k +: 2];
    end
    nn_reg #(.W(16)) u_c (.clk_i(clk_i), .en_i(we || !rst_ni), .d_i(d), .q_o(q));
  end

endmodule
