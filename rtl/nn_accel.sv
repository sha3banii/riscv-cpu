`timescale 1ns / 1ps

// INT8 neural-network accelerator: 64 multipliers in an 8 x 8 array, four
// requantize units, and a sequencer that runs a whole network from a list of
// descriptors in data memory. docs/nn_accel.md is the full description.
//
// It has no memory of its own except a 512-byte operand buffer: it uses the
// core's data memory, 8 bytes (a "beat") per access, in the cycles
// the core does not use (the core always wins, so it never waits). It makes up
// to two accesses per cycle, if they are to different pairs of banks (8KB each):
//   port A  descriptors, inputs and weights: what the multipliers wait for;
//   port B  results, parameters and (roll) inputs. If both want the same pair, B goes first.
//
// Two operations, both bit-exact with TFLite's INT8 reference kernels:
//   MATMUL     out[p][c] = rq(bias[c] + sum_k in[p][k] * w[c][k])
//              Pointwise convolution, fully connected, and any convolution
//              whose input patches have been laid out in rows (im2col).
//              8 rows p at a time: each holds its inputs in the operand
//              buffer, and every beat of 8 weights goes to all 8 rows:
//              64 MACs per cycle. With 64 pixels and 64 channels or more ("roll") the weights go
//              round without a pause: row r changes pixel when channel group r
//              comes by, and its next inputs replace the old ones on port B during their last use.
//   DEPTHWISE  out[p][c] = rq(bias[c] + sum_t (in[p+t][c] + 128) * w[t][c])
//              Depthwise convolution (stride 1) and average pooling. The
//              weights sit in the buffer and the inputs stream, two output columns at a
//              time, down the whole map. Row 4*d + j adds up column ox + d of an output row; the
//              up to 4 output rows an input row belongs to are each in their own slot j, taken in turn. So an
//              input beat (8 channels) serves up to 8 output pixels, each with its own
//              weight: 48 MACs per cycle for a 3 x 3 kernel.
//
// Start: the core stores {16'hACCE, descriptor address} to DOORBELL; end: the
// accelerator writes 0 there. The store is observed, not decoded, so it also
// lands in memory, and the core polls the same word with ordinary loads.
//
// Descriptor (8 words; the next one follows it directly):
//   0  [0] depthwise  [1] single rounding  [2] last descriptor
//      [3] rewind the stream for every channel group (depthwise)
//      [7:4] K-1: words per row, K even (matmul), or kernel positions
//      (depthwise), K >= 2
//      [15:8] output channels/8 - 1   [23:16] output zero point (signed)
//   1  input address     2  stream address     3  output address
//   4  [15:0] bytes per input pixel, [31:16] per input row   (depthwise)
//   5  [15:0] output pixels (matmul) or bytes per output row (depthwise),
//      [31:16] bytes per output pixel
//   6  [7:0] input width-1, [15:8] input height-1,
//      [23:16] output width-1, [31:24] output height-1       (depthwise)
//   7  [15:0] parameter address; [20:16] kernel width-1,
//      [30:24] kernel height-1, [31] pad by 1                (depthwise)
// Descriptors, addresses and pitches are multiples of 8 bytes.
//
// Parameters, per output channel: {shift[7:0], bias[23:0]}, multiplier.
// Stream: matmul, per output channel: K weight words. Depthwise, per 8 channels:
// K beats of 8 weights (one per channel), one beat per kernel position.
// Fastest with the weights, the inputs and the outputs of a layer in different pairs of
// banks, and its parameters not with its weights; the results never depend on it.
//
// Depthwise: at most 4 kernel rows, or at most 4 output rows (pooling to one). Shapes must be consistent: the last output pixel's kernel ends at
// (or, padded, one past) the last input column and row.
/* verilator lint_off GENUNNAMED */
// NN_FAST_SIM (simulation of whole programs; Icarus Verilog can't do without) and NN_FPGA (DSP blocks, carry chains, distributed RAM;
// fpga/README.md): plain arithmetic instead of the structures built for sky130 below.
`ifdef NN_FAST_SIM
`define NN_BEHAV
`endif
`ifdef NN_FPGA
`define NN_BEHAV
`endif
module nn_accel #(
    parameter logic [15:0] DOORBELL = 16'hFFBC
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    // The core's use of the data memory this cycle (EX stage).
    input  logic        core_req_i,      // any access: the port is taken
    input  logic        core_we_word_i,  // a word store
    input  logic [15:0] core_addr_i,
    input  logic [31:0] core_wdata_i,
    // Data memory: used only when !core_req_i; a read's word is on
    // mem_rdata_i two edges later (a registered-memory read).
    output logic        mem_re_o,
    output logic [15:3] mem_addr_o,
    input  logic [63:0] mem_rdata_i,
    // Port B: takes effect only when !core_req_i.
    output logic        memb_v_o,
    output logic        memb_we_o,
    output logic [1:0]  memb_half_o,     // even word, odd word (writes)
    output logic [15:3] memb_addr_o,
    output logic [63:0] memb_wdata_o,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [63:0] memb_rdata_d_i,  // a read's word one edge later, from the memory itself
    input  logic [63:0] memb_rdata_i,    // registered, two edges later
    /* verilator lint_on UNUSEDSIGNAL */
    output logic        busy_o
);

  // ---- Doorbell ------------------------------------------------------
  // Compared on registered copies, so it adds nothing to the store path.
  logic        snp_v;
  logic [15:0] snp_a;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] snp_d;
  /* verilator lint_on UNUSEDSIGNAL */
  always_ff @(posedge clk_i) snp_v <= rst_ni && core_we_word_i;
  nn_reg #(.W(48)) u_snp (.clk_i(clk_i), .en_i(core_we_word_i), .d_i({core_addr_i, core_wdata_i}), .q_o({snp_a, snp_d}));
  logic go;
  assign go = snp_v && snp_a == DOORBELL && snp_d[31:16] == 16'hACCE;

  // ---- Clocks -----------------------------------------------------------
  // cclk: the control logic, stopped while there is nothing to do. The data
  // registers are nn_reg groups, each clocked only when it stores. Both are
  // real clock gates with NN_CLKGATE defined (ASIC); without it cclk is clk_i
  // and nn_reg has an enable, with the same behaviour.
  logic cclk;
  nn_clkgate u_cclk (.clk_i(clk_i), .en_i(!rst_ni || go || busy_o), .clk_o(cclk));

  // ---- Descriptor registers ------------------------------------------
  logic        c_dw, c_single, c_last, c_rewind;
  logic [3:0]  c_km1;
  logic [7:0]  c_ncgm1;
  logic signed [7:0] c_yzp;
  logic [15:3] c_in, c_stream, c_out, c_par;
  logic [15:0] c_ipitch, c_irow, c_npx, c_opitch;   // c_npx: also the output row pitch
  logic [7:0]  c_wm1, c_hm1, c_nxm1, c_nym1, c_kwm1, c_khm1;
  logic        c_pad;

  // ---- Request register and read tags --------------------------------
  typedef struct packed {
    logic       desc;    // descriptor beat idx
    logic       bufw;    // operand buffer: beat idx of row sel (all: depthwise)
    logic       mac;     // operand beat: multiply with buffer beat idx
    logic [3:0] fv;      // start from the bias: depthwise by slot, matmul all
    logic       last;    // the accumulators are complete after this one
    logic       nd;      // depthwise: two columns
    logic       rb, pk;  // depthwise: first beat of an input row; and of a padded column pair
    logic [2:0] sel;     // operand buffer row, the channel's parameter set (mac), or the oldest slot (depthwise)
    logic [3:0] idx;
    logic [7:0] rv;      // rows that use this beat
  } tag_t;

  logic        req_v;
  logic [15:3] req_addr;
  tag_t        req_tag;
  /* verilator lint_off UNUSEDSIGNAL */
  tag_t        t1, t2;       // t2: the beat is on mem_rdata_i
  /* verilator lint_on UNUSEDSIGNAL */

  // Port B's request register. B goes first, so a write is in the memory before any read
  // that was requested after it.
  logic        reqb_v, reqb_we, reqb_t1;   // t1: a parameter beat is on memb_rdata_d_i
  logic        reqb_buf;                   // operand beat (roll): buffer row sel, beat idx
  logic [2:0]  reqb_idx;
  logic        bt1_v, bt2_v;               // bt2: it is on memb_rdata_i
  logic [2:0]  bt1_row, bt2_row, bt1_idx, bt2_idx;
  logic [1:0]  reqb_half;
  logic [15:3] reqb_addr;
  logic [63:0] reqb_wdata;
  logic [2:0]  reqb_sel, reqb_s1;          // parameter set

  logic gnt, slot_free, same_pair, gntb, slotb_free;
  // 12 banks: the upper quarter of the addresses is a second view of the third one.
  assign same_pair  = req_addr[15] == reqb_addr[15] && req_addr[13] == reqb_addr[13] && (req_addr[14] == reqb_addr[14] || req_addr[15]);
  assign gnt        = req_v && !core_req_i && !(reqb_v && same_pair);
  assign slot_free  = !req_v || gnt;
  assign gntb       = reqb_v && !core_req_i;
  assign slotb_free = !reqb_v || gntb;
  assign mem_re_o     = gnt;
  assign mem_addr_o   = req_addr;
  assign memb_v_o     = reqb_v;
  assign memb_we_o    = reqb_we;
  assign memb_half_o  = reqb_half;
  assign memb_addr_o  = reqb_addr;
  assign memb_wdata_o = reqb_wdata;

  // ---- Sequencer -----------------------------------------------------
  typedef enum logic [3:0] {
    S_IDLE, S_DESC, S_DWAIT, S_START, S_MM_BUF, S_MAC,
    S_DW_W, S_DW_MAC, S_DW_GAP, S_DRAIN, S_DONE
  } state_t;
  state_t state;

  logic [15:3] dptr, iptr, sptr;
  logic [3:0]  k;
  logic [3:0]  kl;                      // last beat of a row (matmul) or kernel
  logic [2:0]  row;
  logic [7:0]  ncg;                     // channel group
  logic [2:0]  ch;                      // channel within the group (matmul)
  logic [15:0] px_left;
  logic [2:0]  nr;                      // pixels in this group - 1
  logic [7:0]  act;                     // matmul: rows with a pixel

  // Matmul without pauses (roll): while the last channel before row g's change of
  // pixel is computed, port B reads the row's next inputs over the old ones, each beat after
  // its last use. The first channel waits for each if it must.
  logic        roll, px_more;           // px_more: pixels not started
  logic        ld_busy, ld_want, ld_ok, take_ld;
  logic [2:0]  ld_row;
  logic [3:0]  ld_k, ld_got;            // beats requested, granted
  logic [7:0]  g_nxt;                   // the next channel group
  logic        g_turn;                  // a row changes pixel then
  assign px_more = px_left != 16'd1;
  assign g_nxt   = (ncg == c_ncgm1) ? 8'd0 : ncg + 8'd1;
  assign g_turn  = g_nxt[7:3] == 5'd0;
  // Beat ld_k may go once its last use has left the request register.
  assign ld_want = ld_busy && ld_k <= kl && (ch == 3'd7 ? ld_k + 4'd1 < k : ld_k < kl || k != 4'd0 || !req_v);
  assign ld_ok   = !ld_busy || ch != 3'd0 || ld_got > k;

  // Depthwise position: output columns ox and ox+1; input pixel (ix, iy); tap column kx as seen
  // from column ox (ox+1 sees kx-1). Addresses only ever step forward: tap,
  // start of the input row, start of the column pair.
  logic [7:0]  ox_left;                 // output columns after ox
  logic [7:0]  kx, ix, iy, ix0;
  logic [15:0] a_tap, a_krow, a_px, a_grp;
  logic        pad_l;                   // first column of a padded map
  // Output rows in progress, in slots taken in turn.
  logic [3:0]  da, fs;                  // in use; started with this input row
  logic [1:0]  ns, cs;                  // next slot to start; the oldest one
  logic [7:0]  ol, tc;                  // output rows not started; input rows until the oldest one is complete
  logic        rb, pb, fl;              // first beat of an input row, of a pair; one past the input's last row (padding)
  logic        comp, row_end, pair_end, pinit, two;
  logic [7:0]  kx_hi1;                  // last kx that output column ox + 1 uses
  logic        nd, ox_last;             // a second column; no more columns after these
  logic        kx_end;
  assign nd       = ox_left != 8'd0;
  assign ox_last  = ox_left[7:1] == 7'd0;
  assign kx_end   = kx == kx_hi1 || ix == c_wm1;     // likewise with one column
  assign row_end  = kx_end || fl;
  assign comp     = tc == 8'd0;
  assign pair_end = row_end && comp && ol == 8'd0 && da == 4'b1 << cs;
  assign two      = c_pad && c_nym1 != 8'd0;         // output rows 0 and 1 start with the first input row
  assign pinit    = take_rd && (state == S_DW_W ? k == kl : state == S_DW_MAC && pair_end && !ox_last);

  logic        mm_q;                    // S_MM_BUF, a cycle later: nr is this group's
  logic        px_le8;                  // last pixel group (matmul)
  always_ff @(posedge cclk) begin
    mm_q         <= state == S_MM_BUF;
    px_le8       <= px_left <= 16'd8;
    kx_hi1       <= c_kwm1 + 8'd1;
    kl           <= c_dw ? c_km1 : {1'b0, c_km1[3:1]};
    roll         <= !c_dw && c_ncgm1 >= 8'd7 && c_npx[15:6] != 10'd0;
    nr           <= roll ? 3'd0 : (px_left >= 16'd8) ? 3'd7 : 3'(px_left[2:0] - 3'd1);
  end

  logic [15:0] a_tap_x, a_krow_y, a_px_x;
  nn_add #(.W(16)) u_tap  (.a_i(a_tap),  .b_i(c_ipitch), .cin_i(1'b0), .sum_o(a_tap_x));
  nn_add #(.W(16)) u_krow (.a_i(a_krow), .b_i(c_irow),   .cin_i(1'b0), .sum_o(a_krow_y));
  nn_add #(.W(16)) u_px   (.a_i(a_px),   .b_i(pad_l ? c_ipitch : c_ipitch << 1), .cin_i(1'b0), .sum_o(a_px_x));

  // Output beats, one per row: opend from their first result entering a requantizer until
  // they leave for memory, oready once complete.
  logic [7:0] opend, oready;
  logic [2:0] wptr;
  logic       last_ok;                  // the next set of accumulators has a place to go
  logic       results_done;             // every result so far has left for memory

  logic        gen_v;
  logic [15:3] gen_addr;
  tag_t        gen_tag;
  logic        take_wr, take_rd, dn_wr;
  always_comb begin
    gen_v       = 1'b0;
    gen_addr    = sptr;
    gen_tag     = '0;
    gen_tag.idx = k;
    gen_tag.sel = ch;
    gen_tag.rv  = act;
    case (state)
      S_DESC:   begin gen_v = 1'b1; gen_addr = dptr; gen_tag.desc = 1'b1; end
      S_MM_BUF: begin gen_v = mm_q; gen_addr = iptr; gen_tag.bufw = 1'b1; gen_tag.sel = row; end
      S_MAC: begin
        gen_tag.mac   = 1'b1;
        gen_tag.fv    = {4{k == 0}};
        gen_tag.last  = k == kl;
        gen_v = (!gen_tag.last || last_ok) && (k != 0 || par_ok) && ld_ok;
      end
      S_DW_W:   begin gen_v = 1'b1; gen_tag.bufw = 1'b1; end
      S_DW_MAC: begin
        gen_addr      = a_tap[15:3];
        gen_tag.mac   = 1'b1;
        gen_tag.idx   = kx[3:0];
        gen_tag.sel   = {1'b0, cs};
        gen_tag.fv    = rb ? fs : 4'b0;
        gen_tag.last  = row_end && comp;
        gen_tag.nd    = nd;
        gen_tag.rb    = rb;
        gen_tag.pk    = pb && c_pad;
        gen_tag.rv    = {da & {4{nd && kx != 8'd0 && !fl}}, da & {4{kx != kx_hi1 && !fl}}};
        gen_v = (!gen_tag.last || last_ok) && par_ok;
      end
      default: ;
    endcase
  end
  assign take_rd  = slot_free && gen_v;
  assign take_ld  = slotb_free && ld_want;
  assign take_wr  = slotb_free && !ld_want && oready[wptr];
  assign dn_wr    = slotb_free && state == S_DONE;   // nothing else is pending then
  assign take_par = slotb_free && !ld_want && !oready[wptr] && par_want;

  // ---- Parameters ------------------------------------------------------
  // Read on port B, ahead of their use. Matmul: up to 3 channels ahead, so a set is never written
  // while the results of the channel 8 before still need it: the first beat of
  // a channel is issued at most 3 channels after the last one not requantized. After the last
  // channel it starts over for the next group of pixels. Depthwise: a
  // group's 8 sets, once the group before is requantized.
  logic [15:3] pptr;
  logic [2:0]  pch;
  logic [7:0]  pcg;
  logic [3:0]  p_out, p_have;           // requested, arrived; matmul: and not yet used
  logic        par_want, par_ok, take_par, par_use;
  assign par_use  = state == S_MAC && take_rd && k == 4'd0;
  assign par_want = c_dw ? (state == S_DW_W || state == S_DW_MAC) && !p_out[3] && dwp == 3'd0
                         : (state == S_MM_BUF || state == S_MAC) && p_out < 4'd3;
  assign par_ok   = c_dw ? p_have[3] : p_have != 4'd0;
  always_ff @(posedge cclk) begin
    if (!rst_ni || state == S_START || state == S_DW_GAP) begin
      p_out  <= 4'd0;
      p_have <= 4'd0;
    end else begin
      p_out  <= p_out  + 4'(take_par) - 4'(par_use);
      p_have <= p_have + 4'(reqb_t1)  - 4'(par_use);
    end
    if (state == S_START || (state == S_DW_GAP && c_rewind)) begin
      pptr <= c_par;
      pch  <= 3'd0;
      pcg  <= 8'd0;
    end else if (take_par) begin
      pch  <= pch + 3'd1;
      pptr <= pptr + 13'd1;
      if (pch == 3'd7) begin
        pcg <= pcg + 8'd1;
        if (!c_dw && pcg == c_ncgm1) begin
          pcg  <= 8'd0;
          pptr <= c_par;
        end
      end
    end
  end

  logic [7:0][63:0] obuf;
  logic [15:0] waddr;

  always_ff @(posedge cclk) begin
    if (!rst_ni) begin
      req_v   <= 1'b0;
      reqb_v  <= 1'b0;
      reqb_t1 <= 1'b0;
      bt1_v   <= 1'b0;
      bt2_v   <= 1'b0;
      t1      <= '0;
      t2      <= '0;
    end else begin
      if (slot_free)  req_v  <= take_rd;
      if (slotb_free) reqb_v <= take_wr || dn_wr || take_par || take_ld;
      reqb_t1 <= gntb && !reqb_we && !reqb_buf;
      bt1_v   <= gntb && reqb_buf;
      bt2_v   <= bt1_v;
      t1 <= mem_re_o ? req_tag : '0;
      t2 <= t1;
    end
    if (slot_free) begin
      req_addr <= gen_addr;
      req_tag  <= gen_tag;
    end
    reqb_s1 <= reqb_sel;
    {bt1_row, bt1_idx} <= {reqb_sel, reqb_idx};
    {bt2_row, bt2_idx} <= {bt1_row, bt1_idx};
    if (slotb_free) begin
      reqb_we   <= !take_par && !take_ld;
      reqb_buf  <= take_ld;
      reqb_idx  <= ld_k[2:0];
      reqb_half <= dn_wr ? {DOORBELL[2], !DOORBELL[2]} : 2'b11;
      reqb_addr <= dn_wr ? DOORBELL[15:3] : take_ld ? iptr : take_par ? pptr : waddr[15:3];
      reqb_sel  <= take_ld ? ld_row : pch;
    end
    if (slotb_free && !take_par && !take_ld) reqb_wdata <= dn_wr ? 64'b0 : obuf[wptr];
  end

  always_ff @(posedge cclk) begin
    if (!rst_ni) begin
      state   <= S_IDLE;
      ld_busy <= 1'b0;
    end else begin
      if (take_ld) begin
        ld_k <= ld_k + 4'd1;
        iptr <= iptr + 13'd1;
      end
      if (gntb && reqb_buf) begin
        ld_got <= ld_got + 4'd1;
        if (ld_got == kl) ld_busy <= 1'b0;
      end
      case (state)
        S_IDLE: if (go) begin
          dptr  <= snp_d[15:3];
          k     <= 4'd0;
          state <= S_DESC;
        end
        S_DESC: if (take_rd) begin
          dptr <= dptr + 13'd1;
          k    <= k + 4'd1;
          if (k == 4'd3) state <= S_DWAIT;
        end
        S_DWAIT: if (!req_v && !t1.desc && !t2.desc && !reqb_v && !reqb_t1) state <= S_START;
        S_START: begin
          k       <= 4'd0;
          row     <= 3'd0;
          ch      <= 3'd0;
          ncg     <= 8'd0;
          iptr    <= c_in;
          sptr    <= c_stream;
          px_left <= c_npx;
          a_grp   <= {c_in, 3'b0};
          act     <= 8'b0;
          ns      <= 2'd0;
          cs      <= 2'd0;
          state   <= c_dw ? S_DW_W : S_MM_BUF;
        end

        // ---- matmul ----
        S_MM_BUF: if (take_rd) begin
          iptr <= iptr + 13'd1;
          k    <= (k == kl) ? 4'd0 : k + 4'd1;
          if (k == kl) begin
            row      <= row + 3'd1;
            act[row] <= 1'b1;
            if (row == nr) begin
              row   <= 3'd0;
              sptr  <= c_stream;
              state <= S_MAC;
            end
          end
        end
        S_MAC: if (take_rd) begin
          sptr <= sptr + 13'd1;
          k    <= (k == kl) ? 4'd0 : k + 4'd1;
          if (k == kl) begin
            ch    <= ch + 3'd1;
            if (roll && ch == 3'd6 && g_turn && px_more) begin
              ld_busy <= 1'b1;
              ld_row  <= g_nxt[2:0];
              ld_k    <= 4'd0;
              ld_got  <= 4'd0;
            end
            if (ch == 3'd7) begin
              ncg <= g_nxt;
              if (ncg == c_ncgm1) sptr <= c_stream;
              if (roll) begin
                if (g_turn) begin
                  act[g_nxt[2:0]] <= px_more;
                  if (px_more) px_left <= px_left - 16'd1;
                  else if (act == 8'b1 << g_nxt[2:0]) state <= S_DRAIN;
                end
              end else if (ncg == c_ncgm1) begin
                act     <= 8'b0;
                px_left <= px_left - 16'd8;
                state   <= px_le8 ? S_DRAIN : S_MM_BUF;
              end
            end
          end
        end

        // ---- depthwise ----
        S_DW_W: if (take_rd) begin
          sptr <= sptr + 13'd1;
          k    <= (k == kl) ? 4'd0 : k + 4'd1;
          if (k == kl) state <= S_DW_MAC;
          // First columns of the group.
          ox_left <= c_nxm1; pad_l <= c_pad;
          ix0 <= 8'd0; ix <= 8'd0;
          a_tap <= a_grp; a_krow <= a_grp; a_px <= a_grp;
          kx <= {7'b0, c_pad};
        end
        S_DW_MAC: if (take_rd) begin
          rb <= row_end;
          pb <= 1'b0;
          if (!row_end) begin
            kx    <= kx + 8'd1;
            ix    <= ix + 8'd1;
            a_tap <= a_tap_x;
          end else begin
            if (comp) begin
              cs     <= cs + 2'd1;
              da[cs] <= 1'b0;
            end else tc <= tc - 8'd1;
            fs <= 4'b0;
            if (ol != 8'd0) begin
              ol     <= ol - 8'd1;
              ns     <= ns + 2'd1;
              da[ns] <= 1'b1;
              fs[ns] <= 1'b1;
            end
            if (iy == c_hm1) fl <= 1'b1;
            iy     <= iy + 8'd1;
            kx     <= {7'b0, pad_l};
            ix     <= ix0;
            a_tap  <= a_krow_y;
            a_krow <= a_krow_y;
            if (pair_end && !ox_last) begin
              // Next 2 columns. From a padded first column the input window
              // moves 1 column: it started at column 0, not -1.
              ox_left <= ox_left - 8'd2;
              pad_l  <= 1'b0;
              kx     <= 8'd0;
              ix0    <= ix0 + (pad_l ? 8'd1 : 8'd2);
              ix     <= ix0 + (pad_l ? 8'd1 : 8'd2);
              a_px   <= a_px_x;
              a_krow <= a_px_x;
              a_tap  <= a_px_x;
            end else if (pair_end) begin
              ncg   <= ncg + 8'd1;
              a_grp <= a_grp + 16'd8;
              state <= (ncg == c_ncgm1) ? S_DRAIN : S_DW_GAP;
            end
          end
        end
        // The next group's weights may follow at once (they come after these
        // beats on port A too), its parameters once this group is requantized.
        S_DW_GAP: begin
          if (c_rewind) sptr <= c_stream;
          state <= S_DW_W;
        end

        S_DRAIN: if (results_done) begin
          k     <= 4'd0;
          state <= c_last ? S_DONE : S_DESC;
        end
        S_DONE: if (slotb_free) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
      if (pinit) begin                       // a column pair starts, at input row 0
        rb <= 1'b1;
        pb <= 1'b1;
        fl <= 1'b0;
        iy <= 8'd0;
        tc <= c_khm1 - 8'(c_pad);
        ol <= c_nym1 - 8'(two);
        ns <= ns + (two ? 2'd2 : 2'd1);
        da <= 4'b1 << ns | (two ? 4'b1 << (ns + 2'd1) : 4'b0);
        fs <= 4'b1 << ns | (two ? 4'b1 << (ns + 2'd1) : 4'b0);
      end
    end
  end
  // Busy until the final write to the doorbell has reached the memory.
  assign busy_o = state != S_IDLE || reqb_v;

  /* verilator lint_off UNUSEDSIGNAL */
  logic [7:0][31:0] dw;                     // the descriptor's words
  /* verilator lint_on UNUSEDSIGNAL */
  for (genvar i = 0; i < 4; i++) begin : g_desc
    nn_slow #(.W(64), .COPY(i)) u_r (.clk_i(clk_i), .en_i(t2.desc && t2.idx[1:0] == 2'(i)), .d_i(mem_rdata_i), .q_o(dw[2*i +: 2]));
  end
  assign {c_rewind, c_last, c_single, c_dw} = dw[0][3:0];
  // c_dw steers most of the datapath: local copies, so that no path waits for a
  // chain of buffers. They follow a cycle later, long before the first use.
  logic [7:0] dw_b, dw_a, dw_p;             // rows: buffer, accumulators, products
  logic [7:0] dw_m;                         // lanes: multipliers
  logic       dw_q;                         // requantizer
  for (genvar i = 0; i < 8; i++) begin : g_dwc
    nn_slow #(.W(1), .COPY(2*i))     u_b (.clk_i(cclk), .en_i(1'b1), .d_i(c_dw), .q_o(dw_b[i]));
    nn_slow #(.W(1), .COPY(2*i + 1)) u_a (.clk_i(cclk), .en_i(1'b1), .d_i(c_dw), .q_o(dw_a[i]));
    nn_slow #(.W(1), .COPY(25 + i))  u_p (.clk_i(cclk), .en_i(1'b1), .d_i(c_dw), .q_o(dw_p[i]));
  end
  for (genvar i = 0; i < 8; i++) begin : g_dwm
    nn_slow #(.W(1), .COPY(16 + i))  u_m (.clk_i(cclk), .en_i(1'b1), .d_i(c_dw), .q_o(dw_m[i]));
  end
  nn_slow #(.W(1), .COPY(24)) u_dwq (.clk_i(cclk), .en_i(1'b1), .d_i(c_dw), .q_o(dw_q));
  assign c_km1    = dw[0][7:4];
  assign c_ncgm1  = dw[0][15:8];
  assign c_yzp    = dw[0][23:16];
  assign c_in     = dw[1][15:3];
  assign c_stream = dw[2][15:3];
  assign c_out    = dw[3][15:3];
  assign {c_irow, c_ipitch} = dw[4];
  assign {c_opitch, c_npx}  = dw[5];
  assign {c_nym1, c_nxm1, c_hm1, c_wm1} = dw[6];
  assign c_par  = dw[7][15:3];
  assign c_kwm1 = {3'b0, dw[7][20:16]};
  assign c_khm1 = {1'b0, dw[7][30:24]};
  assign c_pad  = dw[7][31];

  // ---- Operand buffer: 64 beats ----------------------------------------
  // Written from the memory beat (t2) and read in the same stage into bufq,
  // while the memory beat goes into memq: a beat is usable by the next read.
  // Rows r and r+4 share 16 beats. Matmul: 8 each. Depthwise: the weights, up
  // to 16, the same in all four pairs.
`ifndef NN_FPGA
  logic [3:0][15:0][63:0] obm;
`endif
  logic [7:0][63:0]       bufq;
  logic [7:0][7:0][8:0]   memq;          // the memory beat's bytes, 9 bits signed; a copy per row
  logic [7:0][8:0]        memq_d;
  logic [63:0]            mem_q;          // the memory beat a cycle later, for the latches
  logic                   bw_v;           // a beat for the buffer, from port A or (roll) B
  logic [2:0]             bw_row;
  logic [3:0]             bw_idx;
  logic [63:0]            bw_d;
  assign bw_v   = t2.bufw || bt2_v;
  assign bw_row = bt2_v ? bt2_row : t2.sel;
  assign bw_idx = bt2_v ? {1'b0, bt2_idx} : t2.idx;
  assign bw_d   = bt2_v ? memb_rdata_i : mem_rdata_i;
  nn_reg #(.W(64)) u_memq (.clk_i(clk_i), .en_i(bw_v), .d_i(bw_d), .q_o(mem_q));
  for (genvar l = 0; l < 8; l++) begin : g_mqd
    assign memq_d[l] = {!dw_m[l] && mem_rdata_i[8*l + 7], dw_m[l] ^ mem_rdata_i[8*l + 7], mem_rdata_i[8*l +: 7]};
  end
  for (genvar p = 0; p < 4; p++) begin : g_bufw
    logic [3:0] wdx;
    assign wdx = {dw_b[p] ? bw_idx[3] : bw_row[2], bw_idx[2:0]};
`ifdef NN_FPGA                               // distributed RAM, read by rows p and p + 4
    logic [63:0] ram [16];
    always_ff @(posedge clk_i) if (bw_v && (dw_b[p] || bw_row[1:0] == 2'(p))) ram[wdx] <= bw_d;
`else
    for (genvar w = 0; w < 16; w++) begin : g_beat
      nn_lat #(.W(64)) u_r (.clk_i(clk_i), .d_i(bw_d), .dq_i(mem_q), .q_o(obm[p][w]),
                            .en_i(bw_v && (dw_b[p] || bw_row[1:0] == 2'(p)) && wdx == 4'(w)));
    end
`endif
  end
  for (genvar r = 0; r < 8; r++) begin : g_buf
    // Matmul: row r's 8 beats. Depthwise: a row's weight is the tap column (one less for
    // the second column) plus the start of its slot's kernel row, which moves on with every input row;
    // 0 where its kernel does not reach.
    logic [3:0] rdx, off, offk;
    logic       slot0;
    assign slot0 = t1.pk && t1.sel[1:0] == 2'(r % 4);   // padded: starts at kernel row 1
    assign offk  = t1.fv[r % 4] ? 4'(r / 4) : off;
    always_ff @(posedge cclk)
      if (!dw_b[r])   off <= 4'(8 * (r / 4));
      else if (t1.rb) off <= (t1.fv[r % 4] && !slot0) ? offk : offk - 4'(c_kwm1[3:0] + 4'd1);
    assign rdx = t2.idx - off;
    logic [63:0] beat;
`ifdef NN_FPGA
    assign beat = g_bufw[r % 4].ram[rdx];
`else
    nn_mux16 #(.W(64)) u_mux (.d_i(obm[r % 4]), .sel_i(rdx), .q_o(beat));
`endif
    nn_reg #(.W(64)) u_q (.clk_i(clk_i), .en_i(t2.mac), .d_i(beat & {64{!dw_b[r] || t2.rv[r]}}), .q_o(bufq[r]));
    nn_keep #(.W(72), .COPY(r)) u_mq (.clk_i(clk_i), .en_i(t2.mac), .d_i(memq_d), .q_o(memq[r]));
  end

  // ---- Per-channel parameters: 8 sets ----------------------------------
  logic [7:0][23:0] p_bias;
  logic [7:0][3:0]  p_shr;           // right shift (0..15)
  logic [7:0][30:0] p_mul;
  for (genvar c = 0; c < 8; c++) begin : g_par
    logic [58:0] pq;
    nn_lat #(.W(59)) u_p (.clk_i(clk_i), .en_i(reqb_t1 && reqb_s1 == 3'(c)), .d_i({memb_rdata_d_i[62:32], memb_rdata_d_i[27:0]}),
                          .dq_i({memb_rdata_i[62:32], memb_rdata_i[27:0]}), .q_o(pq));
`ifdef NN_SLOW_CHECK                     // two-cycle paths, see nn_slow
    logic [58:0] junk;
    logic        fresh;
    always_ff @(posedge clk_i) begin
      fresh <= reqb_t1 && reqb_s1 == 3'(c);
      junk  <= 59'({$urandom, $urandom});
    end
    assign {p_mul[c], p_shr[c], p_bias[c]} = fresh ? junk : pq;
`else
    assign {p_mul[c], p_shr[c], p_bias[c]} = pq;
`endif
  end

  // ---- 8 x 8 multipliers, adder trees, accumulators --------------------
  // Memory byte times buffer byte, signed. Depthwise: the memory byte is the
  // input plus 128 (its zero point is -128), 0..255, and every lane has its own
  // accumulator. Matmul: a row's 8 products go to its accumulator 0.
  logic [7:0][7:0][16:0] prod, prod_d;             // signed; [row][lane]
  logic [7:0][7:0][23:0] acc, acc_d, hold;
  for (genvar r = 0; r < 8; r++) begin : g_mulr
    for (genvar l = 0; l < 8; l++) begin : g_mul
      nn_mul9x8 u_mul (.a_i(memq[r][l]), .b_i(bufq[r][8*l +: 8]), .p_o(prod_d[r][l]));
    end
  end

  typedef struct packed {
    logic       mac;
    logic [3:0] fv;
    logic       last, nd;
    logic [2:0] sel;
    logic [7:0] rv;
  } mtag_t;
  /* verilator lint_off UNUSEDSIGNAL */   // m1's fv: the copies below
  mtag_t m0;             // bufq, memq valid
  mtag_t m1;             // prod valid
  /* verilator lint_on UNUSEDSIGNAL */
  logic  m1_last;        // acc and hold get their final value at the end of this cycle
  assign m1_last = m1.mac && m1.last;
  always_ff @(posedge cclk) begin
    if (!rst_ni) begin
      m0      <= '0;
      m1      <= '0;
    end else begin
      m0      <= {t2.mac, t2.fv, t2.last, t2.nd, t2.sel, t2.rv};
      m1      <= m0;
    end
  end

  // Lane 0's bias: its channel's (matmul). Selected a cycle early, once for all rows.
  logic [23:0] bias0;
  nn_reg #(.W(24)) u_bias0 (.clk_i(clk_i), .en_i(m0.mac && m0.fv != 4'b0), .d_i(c_dw ? p_bias[0] : p_bias[m0.sel]), .q_o(bias0));
  // Copies of "start from the bias", per row: 7..1 the lanes, and
  // three for lane 0, by bit.
  logic [7:0][9:0] m1_f;
  for (genvar r = 0; r < 8; r++) begin : g_first
    for (genvar i = 0; i < 10; i++) begin : g_i
      nn_keep #(.W(1), .COPY(100 + 10*r + i)) u_f (.clk_i(cclk), .en_i(1'b1), .d_i(m0.fv[r % 4]), .q_o(m1_f[r][i]));
    end
  end
  logic [7:0][23:0][8:0] heap;             // lane 0's terms by bit; not in g_acc: Yosys can't read it there
  for (genvar r = 0; r < 8; r++) begin : g_acc
    logic m1_done;                         // depthwise: only the oldest slot is complete
    assign m1_done = m1_last && (!dw_a[r] || m1.sel[1:0] == 2'(r % 4));
    // One gate per row, and more for lanes 1..7 (depthwise only).
    nn_reg #(.W(136)) u_prod (.clk_i(clk_i), .en_i(m0.mac),  .d_i(prod_d[r]),   .q_o(prod[r]));
    nn_reg #(.W(24)) u_acc0  (.clk_i(clk_i), .en_i(m1.mac),  .d_i(acc_d[r][0]), .q_o(acc[r][0]));
    nn_lat #(.W(24)) u_hold0 (.clk_i(clk_i), .en_i(m1_done), .d_i(acc_d[r][0]), .dq_i(acc[r][0]), .q_o(hold[r][0]));
    nn_reg #(.W(72)) u_acc1  (.clk_i(clk_i), .en_i(m1.mac && dw_a[r]),  .d_i(acc_d[r][3:1]), .q_o(acc[r][3:1]));
    nn_reg #(.W(96)) u_acc4  (.clk_i(clk_i), .en_i(m1.mac && dw_a[r]),  .d_i(acc_d[r][7:4]), .q_o(acc[r][7:4]));
    nn_lat #(.W(72)) u_hold1 (.clk_i(clk_i), .en_i(m1_done && dw_a[r]), .d_i(acc_d[r][3:1]), .dq_i(acc[r][3:1]), .q_o(hold[r][3:1]));
    nn_lat #(.W(96)) u_hold4 (.clk_i(clk_i), .en_i(m1_done && dw_a[r]), .d_i(acc_d[r][7:4]), .dq_i(acc[r][7:4]), .q_o(hold[r][7:4]));
    // Lane 0 also adds the row's other seven products (matmul). Their sign bits
    // are inverted and a constant corrects for all eight: no sign extension.
`ifdef NN_FAST_SIM
    logic [23:0] sum;
    always_comb begin
      sum = (m1_f[r][0] ? bias0 : acc[r][0]) + 24'($signed(prod[r][0]));
      if (!dw_p[r]) for (int l = 1; l < 8; l++) sum = sum + 24'($signed(prod[r][l]));
    end
    assign acc_d[r][0] = sum;
`else
    logic [23:0] s0, c0;
    for (genvar b = 0; b < 24; b++) begin : g_col
      for (genvar l = 0; l < 8; l++) begin : g_t
        if (b < 16)       assign heap[r][b][l] = prod[r][l][b] && (l == 0 || !dw_p[r]);
        else if (b == 16) assign heap[r][b][l] = !(prod[r][l][b] && (l == 0 || !dw_p[r]));
        else if (l > 0)   assign heap[r][b][l] = 1'b0;
      end
      if (b < 17) assign heap[r][b][8] = m1_f[r][b < 8 ? 0 : b < 16 ? 8 : 9] ? bias0[b] : acc[r][0][b];
      else begin : g_hi
        assign heap[r][b][0] = m1_f[r][b < 8 ? 0 : b < 16 ? 8 : 9] ? bias0[b] : acc[r][0][b];
        assign heap[r][b][8] = 1'b0;
      end
    end
    nn_heap #(.W(24), .H(9), .N({{7{4'd1}}, {17{4'd9}}}), .C(24'hF80000)) u_heap (.in_i(heap[r]), .s_o(s0), .c_o(c0));
    nn_add #(.W(24)) u_add (.a_i(s0), .b_i(c0), .cin_i(1'b0), .sum_o(acc_d[r][0]));
`endif
    for (genvar l = 1; l < 8; l++) begin : g_lane
      nn_accadd u_add (.a_i(m1_f[r][l] ? p_bias[l] : acc[r][l]), .b_i(prod[r][l]), .sum_o(acc_d[r][l]));
    end
  end

  // ---- Requantize: four results per cycle ------------------------------
  // Results leave hold in steps of four, in order {row, lane}. Depthwise: a row's even
  // lanes, then its odd ones. Matmul (one channel per set): rows 0..3, then 4..7.
  // Output beats of a row alternate between two copies of lanes 0 and 1 (rpar, wpar), so matmul's channels
  // 0 and 1 can go ahead while the row's previous beat is still waiting to be written. The next one
  // (rq_first; depthwise: any) waits until that beat has left for memory.
  logic       rq_on, rq_go, rq_first, rq_l;
  logic [2:0] rq_r, rq_sel;
  logic [7:0] rq_act;                      // matmul: rows with a pixel
  logic [1:0] rq_rem;                      // matmul: steps still in hold
  // Depthwise: every slot has its own rows of hold, so sets queue there: dwp issued and not
  // requantized, rq_n of them in hold, each with one or two columns. They come and go in slot order.
  logic [2:0] dwp, rq_n;
  logic [3:0] rq_nd;
  logic       rq_dend;                     // a depthwise set's last step
  assign rq_dend = dw_q && rq_go && rq_l && (rq_r[2] || !rq_nd[rq_r[1:0]]);
  logic [7:0] rpar, wpar;
  logic [3:0] rq_v;                        // units in use
  assign rq_first = dw_q ? !rq_l : rq_sel == 3'd2;
  assign rq_on    = dw_q ? rq_n != 0 : rq_rem != 0;
  assign rq_go    = rq_on && !(rq_first && (dw_q ? opend[rq_r] : rq_r[2] ? opend[7:4] != 0 : opend[3:0] != 0));
  for (genvar u = 0; u < 4; u++) begin : g_rqv
    assign rq_v[u] = dw_q || rq_act[{rq_r[2], 2'(u)}];
  end

  // When the next set's last read may be issued. The set lands in hold 6 cycles
  // or more later, so: once the steps left cannot be held up, their output beats being
  // free. (Matmul. Depthwise: once the slot's last set is requantized.)
  logic [1:0] fly;                         // sets on their way to hold
  logic rows_free;
  always_comb begin
    rows_free = 1'b1;
    for (int r = 0; r < 8; r++)
      if (opend[r] && rq_act[r] && rq_first && 3'(r) >= rq_r)
        rows_free = 1'b0;
  end
  // From a cycle earlier; once true it stays true until the next set lands.
  logic set_ok;
  always_ff @(posedge cclk) set_ok <= rst_ni && !m1_last && (!rq_on || rows_free);
  // Matmul with 4 beats of weights or more: sets are at least 4 cycles apart and
  // take 2 steps. After one that cannot be held up (not channel 2, see above) the next follows without waiting for it to land.
  logic follow;
  always_ff @(posedge cclk)
    if (!rst_ni || state == S_START) follow <= 1'b0;
    else if (take_rd && gen_tag.last) follow <= !c_dw && c_km1[3:1] >= 3'd3 && ch != 3'd2;
  assign last_ok      = c_dw ? !dwp[2] : (fly == 2'd0 && set_ok) || follow;
  assign results_done = fly == 2'd0 && dwp == 3'd0 && !rq_on && opend == 0;

  logic [3:0]       q_v, q_par;            // finished bytes
  logic [3:0][2:0]  q_word, q_lane;
  logic [3:0][7:0]  q_byte;
  logic [3:0][7:0][23:0] hr;               // per unit: each row's lane; not in g_rq: Yosys
  logic [3:0][1:0][23:0] hh;
  logic [34:0] rq_pm;                      // matmul: the channel's {multiplier, shift}
  assign rq_pm = {p_mul[rq_sel], p_shr[rq_sel]};
  for (genvar u = 0; u < 4; u++) begin : g_rq
    logic [2:0]  word, lane;               // output beat, byte; lane: also the parameter set
    logic [23:0] h;
    logic [34:0] pm;
    assign word = dw_q ? rq_r : {rq_r[2], 2'(u)};
    assign lane = dw_q ? {2'(u), rq_l} : rq_sel;
    assign pm   = !dw_q ? rq_pm : rq_l ? {p_mul[2*u + 1], p_shr[2*u + 1]} : {p_mul[2*u], p_shr[2*u]};
    // Unit u only ever takes lanes 2u and 2u+1, and lane 0 of rows u and u+4.
    for (genvar r = 0; r < 8; r++) begin : g_row
      if (r % 4 == u && u != 0) assign hr[u][r] = !dw_q ? hold[r][0] : rq_l ? hold[r][2*u + 1] : hold[r][2*u];
      else if (u == 0)          assign hr[u][r] = (dw_q && rq_l) ? hold[r][1] : hold[r][0];
      else                      assign hr[u][r] = rq_l ? hold[r][2*u + 1] : hold[r][2*u];
    end
    nn_mux4 #(.W(24)) u_m0 (.d_i(hr[u][3:0]), .sel_i(word[1:0]), .q_o(hh[u][0]));
    nn_mux4 #(.W(24)) u_m1 (.d_i(hr[u][7:4]), .sel_i(word[1:0]), .q_o(hh[u][1]));
    assign h = hh[u][word[2]];
    nn_requant u_rq (
        .clk_i(clk_i), .cclk_i(cclk), .rst_ni(rst_ni), .single_i(c_single), .yzp_i(c_yzp),
        .v_i(rq_go && rq_v[u]), .x_i(h), .mul_i(pm[34:4]), .shr_i(pm[3:0]),
        .word_i({rpar[word], word}), .lane_i(lane),
        .v_o(q_v[u]), .word_o({q_par[u], q_word[u]}), .lane_o(q_lane[u]), .byte_o(q_byte[u]));
  end

  always_ff @(posedge cclk) begin
    if (!rst_ni) begin
      rq_rem <= 2'd0;
      fly    <= 2'd0;
      dwp    <= 3'd0;
      rq_n   <= 3'd0;
    end else begin
      if (dw_q)         rq_rem <= 2'd0;
      else if (m1_last) rq_rem <= (m1.rv[7:4] != 4'b0) ? 2'd2 : 2'd1;
      else if (rq_go)   rq_rem <= rq_rem - 2'd1;
      fly  <= fly + 2'(!c_dw && take_rd && gen_tag.last) - 2'(!dw_q && m1_last);
      dwp  <= dwp + 3'(c_dw && take_rd && gen_tag.last) - 3'(rq_dend);
      rq_n <= rq_n + 3'(dw_q && m1_last) - 3'(rq_dend);
    end
    if (m1_last) rq_nd[m1.sel[1:0]] <= m1.nd;
    if (state == S_START || (m1_last && !dw_q)) begin
      rq_r   <= 3'd0;
      rq_l   <= 1'b0;
      rq_act <= m1.rv;
      rq_sel <= m1.sel;
    end else if (rq_go) begin
      rq_l <= !rq_l;
      if (!dw_q)        rq_r <= rq_r + 3'd4;
      else if (rq_dend) rq_r <= {1'b0, rq_r[1:0] + 2'd1};
      else if (rq_l)    rq_r <= {1'b1, rq_r[1:0]};
    end
    if (state == S_START) rpar <= 8'b0;
    else if (rq_go && (dw_q ? rq_l : rq_sel == 3'd7))
      for (int u = 0; u < 4; u++)
        if (rq_v[u] && (!dw_q || u == 0)) rpar[dw_q ? rq_r : {rq_r[2], 2'(u)}] <= !rpar[dw_q ? rq_r : {rq_r[2], 2'(u)}];
  end

  logic [1:0][7:0][1:0][7:0] ob01;         // [copy][row][lane]
  for (genvar w = 0; w < 8; w++) begin : g_obuf
    for (genvar l = 0; l < 8; l++) begin : g_byte
      localparam int UD = l / 2, UM = w % 4;   // the units that may bring it: depthwise, matmul
      logic hd, hm, par;
      logic [7:0] d;
      assign hd  = q_v[UD] && q_word[UD] == 3'(w) && q_lane[UD] == 3'(l);
      assign hm  = q_v[UM] && q_word[UM] == 3'(w) && q_lane[UM] == 3'(l);
      assign d   = hd ? q_byte[UD] : q_byte[UM];
      assign par = hd ? q_par[UD] : q_par[UM];
      if (l < 2) begin : g_two
        for (genvar c = 0; c < 2; c++) begin : g_c
          nn_reg #(.W(8)) u_r (.clk_i(clk_i), .en_i((hd || hm) && par == 1'(c)), .d_i(d), .q_o(ob01[c][w][l]));
        end
        assign obuf[w][8*l +: 8] = ob01[wpar[w]][w][l];
      end else begin : g_one
        nn_reg #(.W(8)) u_r (.clk_i(clk_i), .en_i(hd || hm), .d_i(d), .q_o(obuf[w][8*l +: 8]));
      end
    end
  end

  // ---- Output beats and their addresses --------------------------------
  // The writer runs behind the sequencer, so it keeps its own counters.
  // Order: matmul: a group's rows, channel groups, pixel groups. Roll: likewise, but the rows
  // from the oldest pixel on, which is a pixel further with each of the first channel groups after the first
  // round. Depthwise: the slot's one or two columns, output rows, column pairs, channel groups.
  logic [15:0] wg, wl, wch;                // starts of the enclosing loops
  logic [15:0] w_left;                     // rows left, this group's included (roll: and the newest pixel started)
  logic [7:0]  w_cnt;                      // channel group or column pair
  logic [7:0]  wact, w_nxt;                // roll: rows with a pixel; next channel group
  logic        w_r1;                       // roll: after the first round
  logic        w_vend, w_cend;
  logic [15:0] w_step, w_line;             // group to group, line to line
  logic [15:0] waddr_p, wg_s, wl_d, wl_nxt;
  nn_add #(.W(16)) u_waddr (.a_i(waddr), .b_i(c_opitch), .cin_i(1'b0), .sum_o(waddr_p));
  nn_add #(.W(16)) u_wg    (.a_i(wg), .b_i(w_step), .cin_i(1'b0), .sum_o(wg_s));
  nn_add #(.W(16)) u_wl    (.a_i(wl), .b_i(w_line), .cin_i(1'b0), .sum_o(wl_d));
  always_ff @(posedge cclk) begin          // all used only cycles after they change
    w_step  <= c_dw ? c_npx : (w_r1 && w_cnt < 8'd7) ? c_opitch + 16'd8 : 16'd8;
    w_line  <= c_dw ? c_opitch << 1 : (roll && !w_r1) ? c_opitch : c_opitch << 3;
    wl_nxt  <= wl_d;
  end
  assign w_cend = w_cnt == (c_dw ? {1'b0, c_nxm1[7:1]} : c_ncgm1);
  assign w_nxt  = w_cend ? 8'd0 : w_cnt + 8'd1;
  // The last beat of the slot or group.
  assign w_vend = c_dw ? wptr[2] || (w_cend && !c_nxm1[0])
                : roll ? wptr == (w_cnt < 8'd7 ? w_cnt[2:0] : 3'd7) || !wact[wptr + 3'd1]
                       : wptr == 3'd7 || 16'(wptr) == w_left - 16'd1;
  always_ff @(posedge cclk) begin
    if (!rst_ni || state == S_START) begin
      opend  <= 8'b0;
      oready <= 8'b0;
      wpar   <= 8'b0;
      wptr   <= 3'd0;
      waddr  <= {c_out, 3'b0};
      wg     <= {c_out, 3'b0};             // this group of rows
      wl     <= {c_out, 3'b0};             // this line of groups, or column pair
      wch    <= {c_out, 3'b0};             // this channel group (depthwise)
      w_left <= c_dw ? 16'(c_nym1) + 16'd1 : c_npx;
      w_cnt  <= 8'd0;
      wact   <= 8'b1;
      w_r1   <= 1'b0;
    end else begin
      if (rq_go && rq_first) begin
        if (dw_q) opend[rq_r] <= 1'b1;
        else for (int u = 0; u < 4; u++) if (rq_v[u]) opend[{rq_r[2], 2'(u)}] <= 1'b1;
      end
      for (int u = 0; u < 4; u++)
        if (q_v[u] && q_lane[u] == 3'd7) oready[q_word[u]] <= 1'b1;
      if (take_wr) begin
        opend[wptr]  <= 1'b0;
        oready[wptr] <= 1'b0;
        wpar[wptr]   <= !wpar[wptr];
        if (!w_vend) begin
          wptr  <= c_dw ? {1'b1, wptr[1:0]} : wptr + 3'd1;
          waddr <= waddr_p;
        end else if (c_dw) begin
          wptr <= {1'b0, wptr[1:0] + 2'd1};
          if (w_left != 16'd1) begin
            w_left <= w_left - 16'd1;
            wg     <= wg_s;
            waddr  <= wg_s;
          end else begin
            w_left <= 16'(c_nym1) + 16'd1;
            w_cnt  <= w_nxt;
            if (w_cend) wch <= wch + 16'd8;
            wl     <= w_cend ? wch + 16'd8 : wl_nxt;
            wg     <= w_cend ? wch + 16'd8 : wl_nxt;
            waddr  <= w_cend ? wch + 16'd8 : wl_nxt;
          end
        end else begin
          w_cnt <= w_nxt;
          wptr  <= (roll && (w_r1 || w_cend) && w_nxt < 8'd7) ? w_nxt[2:0] + 3'd1 : 3'd0;
          if (!w_cend) begin
            wg    <= wg_s;
            waddr <= wg_s;
          end else begin
            w_r1  <= roll;
            wl    <= wl_nxt;
            wg    <= wl_nxt;
            waddr <= wl_nxt;
          end
          if (!roll) begin
            if (w_cend) w_left <= w_left - 16'd8;
          end else if (w_nxt[7:3] == 5'd0) begin
            wact[w_nxt[2:0]] <= w_left != 16'd1;
            if (w_left != 16'd1) w_left <= w_left - 16'd1;
          end
        end
      end
    end
  end

`ifndef SYNTHESIS
  always @(posedge clk_i) if (rst_ni) begin
    if (state == S_START && (c_km1 == 0 || (!c_dw && !c_km1[0]) || c_npx == 0))
      $error("nn_accel: descriptor with K < 2, K odd (matmul) or no pixels");
    if (state == S_START && c_dw && c_khm1 > 8'd3 && c_nym1 > 8'd3)
      $error("nn_accel: depthwise with more than 4 kernel rows and more than 4 output rows");
    if (m1_last && (dw_q ? rq_n == 3'd4 : !(rq_rem == 0 || (rq_rem == 2'd1 && rq_go))))
      $error("nn_accel: accumulators overwritten before requantization");
    for (int u = 0; u < 4; u++) if (q_v[u] && oready[q_word[u]] && (q_lane[u] > 3'd1 || q_par[u] == wpar[q_word[u]]))
      $error("nn_accel: output beat overwritten before it was written");
    if (go && state != S_IDLE)
      $error("nn_accel: doorbell while busy (ignored)");
  end
`endif

endmodule

// Requantize, one result per cycle; the byte is out 5 cycles after v_i.
// q = rdivpot(round(hold * mul / 2^31), shift) + zero point, clamped.
// round() is to nearest, ties up (= gemmlowp's doubling high multiply for a
// positive multiplier); rdivpot() to nearest, ties away from zero. With
// `single` (TFLite's fully-connected layer) one rounding: the first step
// truncates and the second rounds ties up, which is exact, since nested
// floors compose (with shift 0 there is no second step: the first rounds).
// The 24 x 31 multiply is four products with one byte of mul each, added in
// the next cycle. rdivpot() is the shift, plus 1 if what was shifted out is
// more than half, or exactly half and rounds up.
module nn_requant (
    input  logic              clk_i, cclk_i, rst_ni,
    input  logic              single_i,
    input  logic signed [7:0] yzp_i,
    input  logic              v_i,
    input  logic [23:0]       x_i,
    input  logic [30:0]       mul_i,
    input  logic [3:0]        shr_i,
    input  logic [3:0]        word_i,           // these two are passed along
    input  logic [2:0]        lane_i,
    output logic              v_o,
    output logic [3:0]        word_o,
    output logic [2:0]        lane_o,
    output logic [7:0]        byte_o
);
  typedef struct packed {
    logic       v;
    logic [3:0] word;
    logic [2:0] lane;
    logic [3:0] shr;
  } qtag_t;
  /* verilator lint_off UNUSEDSIGNAL */   // q3's and q4's shift
  qtag_t q0, q1, q2, q3, q4;
  /* verilator lint_on UNUSEDSIGNAL */
  always_ff @(posedge cclk_i) begin
    if (!rst_ni) begin
      q0 <= '0;
      q1 <= '0;
      q2 <= '0;
      q3 <= '0;
      q4 <= '0;
    end else begin
      q0 <= {v_i, word_i, lane_i, shr_i};
      q1 <= q0;
      q2 <= q1;
      q3 <= q2;
      q4 <= q3;
    end
  end
  assign {v_o, word_o, lane_o} = {q4.v, q4.word, q4.lane};

  logic [3:0][31:0] qp, qp_d;             // x * byte b of mul
  logic signed [23:0] qv, q_shd;
  logic               q_inc;
  logic [31:0] qm8_d;
  assign qm8_d = {1'b0, mul_i};
  for (genvar b = 0; b < 4; b++) begin : g_qmul
    // Operands: each multiplier has its own copy, the byte twice.
    logic [23:0] qa;
    logic [7:0]  qm0, qm1;
    nn_keep #(.W(24), .COPY(3*b)) u_qa (.clk_i(clk_i), .en_i(v_i), .d_i(x_i), .q_o(qa));
    nn_keep #(.W(8), .COPY(3*b + 1)) u_qm0 (.clk_i(clk_i), .en_i(v_i), .d_i(qm8_d[8*b +: 8]), .q_o(qm0));
    nn_keep #(.W(8), .COPY(3*b + 2)) u_qm1 (.clk_i(clk_i), .en_i(v_i), .d_i(qm8_d[8*b +: 8]), .q_o(qm1));
    nn_mul24x8u u_mul (.a_i(qa), .b0_i(qm0), .b1_i(qm1), .p_o(qp_d[b]));
    nn_reg #(.W(32)) u_q1 (.clk_i(clk_i), .en_i(q0.v), .d_i(qp_d[b]), .q_o(qp[b]));
  end

  logic q1_half;                           // the first step rounds
  assign q1_half = !single_i || q1.shr == 0;
  logic [54:0] q_s, q_c;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [54:0] q_full;
  logic [24:0] q_zp;
  /* verilator lint_on UNUSEDSIGNAL */
`ifdef NN_FAST_SIM
  assign {q_s, q_c} = '0;
  assign q_full = 55'($signed(qp[0])) + (55'($signed(qp[1])) << 8) + (55'($signed(qp[2])) << 16) + (55'($signed(qp[3])) << 24) + (55'(q1_half) << 30);
`else
  // By bit: the four products, their sign bits (31, 39, 47, 55) inverted with a
  // constant to correct for it, and the rounding bit.
  logic [54:0][4:0] q_heap;
  function automatic logic [219:0] q_n();
    for (int b = 0; b < 55; b++) q_n[4*b +: 4] = 4'(b < 32) + 4'(b >= 8 && b < 40) + 4'(b >= 16 && b < 48) + 4'(b >= 24) + 4'(b == 30);
  endfunction
  for (genvar b = 0; b < 55; b++) begin : g_qcol
    localparam int LO = (b >= 48) ? 3 : (b >= 40) ? 2 : (b >= 32) ? 1 : 0;   // products lo..
    localparam int HI = (b >= 24) ? 3 : (b >= 16) ? 2 : (b >= 8) ? 1 : 0;    // ..hi reach this bit
    for (genvar i = 0; i < 5; i++) begin : g_t
      if (i <= HI - LO) assign q_heap[b][i] = qp[LO + i][b - 8*(LO + i)] ^ (b - 8*(LO + i) == 31);
      else assign q_heap[b][i] = (b == 30 && i == 4) && q1_half;
    end
  end
  nn_heap #(.W(55), .H(5), .N(q_n()), .C(55'h7F7F7F80000000)) u_qheap (.in_i(q_heap), .s_o(q_s), .c_o(q_c));
  nn_add #(.W(55)) u_qadd (.a_i(q_s), .b_i(q_c), .cin_i(1'b0), .sum_o(q_full));
`endif

  logic signed [38:0] q_sh;                // qv >> shift, and what it shifts out
  assign q_sh = $signed({qv, 15'b0}) >>> q2.shr;

  nn_add #(.W(25)) u_qzp (.a_i(25'(q_shd)), .b_i(25'(yzp_i)), .cin_i(q_inc), .sum_o(q_zp));
  logic [7:0] q_sat;
  assign q_sat = (q_zp[24:7] == {18{q_zp[24]}}) ? q_zp[7:0] : {q_zp[24], {7{!q_zp[24]}}};

  nn_reg #(.W(24)) u_q2 (.clk_i(clk_i), .en_i(q1.v), .d_i(q_full[54:31]), .q_o(qv));
  nn_reg #(.W(25)) u_q3 (.clk_i(clk_i), .en_i(q2.v), .q_o({q_shd, q_inc}),
                         .d_i({q_sh[38:15], q_sh[14] && (single_i || !qv[23] || q_sh[13:0] != 0)}));
  nn_reg #(.W(8)) u_q4 (.clk_i(clk_i), .en_i(q3.v), .d_i(q_sat), .q_o(byte_o));

endmodule

// Clock gate: clk_o has a pulse in the cycles where en_i was high just before
// the edge. Without NN_CLKGATE the clock always runs.
module nn_clkgate (
    input  logic clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic en_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic clk_o
);
`ifdef NN_CLKGATE
  sky130_fd_sc_hd__dlclkp_2 u_gate (.CLK(clk_i), .GATE(en_i), .GCLK(clk_o));
`else
  assign clk_o = clk_i;
`endif
endmodule

// Register with enable; with NN_CLKGATE one clock gate for all its bits.
module nn_reg #(
    parameter int W = 32
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
`ifdef NN_CLKGATE
  if (W >= 4) begin : g_gated
    logic gclk;
    nn_clkgate u_cg (.clk_i(clk_i), .en_i(en_i), .clk_o(gclk));
    always_ff @(posedge gclk) q_o <= d_i;
  end else begin : g_plain               // a gate costs more than it saves
    always_ff @(posedge clk_i) if (en_i) q_o <= d_i;
  end
`else
  always_ff @(posedge clk_i) if (en_i) q_o <= d_i;
`endif
endmodule

// Two of nn_reg that keep their names.
// nn_slow: its value is first used two cycles after it changes, and the layout's
// constraints rely on it (asic/caravel_wrapper/user_project_wrapper.sdc, two-cycle paths).
// NN_SLOW_CHECK shows garbage in the first cycle: the tests must still pass.
// nn_keep: synthesis may not merge it with an equal one, for deliberate copies
// (see keep_dup.sv; COPY makes each one a module of its own).
`ifndef NN_FPGA
(* keep_hierarchy *)
`endif
module nn_slow #(                          // see below
    parameter int W = 1,
    /* verilator lint_off UNUSEDPARAM */
    parameter int COPY = 0
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
`ifdef NN_SLOW_CHECK
  logic [W-1:0] q, junk;
  logic         fresh;
  nn_reg #(.W(W)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(d_i), .q_o(q));
  always_ff @(posedge clk_i) begin
    fresh <= en_i && d_i != q;
    for (int i = 0; i < W; i++) junk[i] <= 1'($urandom);
  end
  assign q_o = fresh ? junk : q;
`else
  nn_reg #(.W(W)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(d_i), .q_o(q_o));
`endif
endmodule

`ifndef NN_FPGA                            // there: free to move into the DSP blocks
(* keep_hierarchy *)
`endif
module nn_keep #(
    parameter int W = 1,
    /* verilator lint_off UNUSEDPARAM */
    parameter int COPY = 0
    /* verilator lint_on UNUSEDPARAM */
) (
    input  logic         clk_i,
    input  logic         en_i,
    input  logic [W-1:0] d_i,
    output logic [W-1:0] q_o
);
  nn_reg #(.W(W)) u_r (.clk_i(clk_i), .en_i(en_i), .d_i(d_i), .q_o(q_o));
endmodule

// Sum of two numbers, no carry out. Han-Carlson parallel prefix: Kogge-Stone
// on the odd bits only, and one more level for the even ones, so about half of
// ks_adder's prefix cells. Yosys and ABC turn a plain `+` into a slow ripple
// chain (15ns for 24 bits at the slow corner); (* keep *) on every level stops
// them from restructuring this one (see ks_adder.sv).
module nn_add #(
    parameter int W = 16
) (
    input  logic [W-1:0] a_i, b_i,
    input  logic         cin_i,
    output logic [W-1:0] sum_o
);
`ifdef NN_BEHAV                              // the FPGA's carry chain is faster than any prefix tree
  assign sum_o = a_i + b_i + W'(cin_i);
`else
  localparam int L = $clog2(W);
  for (genvar l = 0; l <= L + 1; l++) begin : g_lv
    /* verilator lint_off UNUSEDSIGNAL */
    (* keep *) logic [W-1:0] g, p;         // carry out of the span ending here, if generated / passed on
    /* verilator lint_on UNUSEDSIGNAL */
    if (l == 0) begin : g_in
      assign p = a_i ^ b_i;
      assign g = {a_i[W-1:1] & b_i[W-1:1], (a_i[0] & b_i[0]) | (p[0] & cin_i)};
    end else begin : g_l
      localparam int D = (l == 1 || l == L + 1) ? 1 : 1 << (l - 1);
      for (genvar i = 0; i < W; i++) begin : g_bit
        if (i >= D && ((l <= L) ? i % 2 == 1 : i % 2 == 0)) begin : g_merge
          assign g[i] = g_lv[l-1].g[i] | (g_lv[l-1].p[i] & g_lv[l-1].g[i-D]);
          assign p[i] = g_lv[l-1].p[i] & g_lv[l-1].p[i-D];
        end else begin : g_pass
          assign g[i] = g_lv[l-1].g[i];
          assign p[i] = g_lv[l-1].p[i];
        end
      end
    end
  end
  assign sum_o = g_lv[0].p ^ {g_lv[L+1].g[W-2:0], cin_i};
`endif
endmodule

// N terms to a sum/carry pair (s_o + c_o = their sum, modulo 2^W), in layers
// of 3:2 compressors.
module nn_csa #(
    parameter int N = 5,
    parameter int W = 24
) (
    input  logic [N*W-1:0] in_i,
    output logic [W-1:0]   s_o, c_o
);
  function automatic int left(input int l);     // terms left after l layers
    left = N;
    for (int i = 0; i < l; i++) left = left - left / 3;
  endfunction
  localparam int LV = (N <= 3) ? 1 : (N <= 4) ? 2 : (N <= 6) ? 3 : 4;   // N <= 9
  for (genvar l = 0; l <= LV; l++) begin : g_lv
    /* verilator lint_off UNUSEDSIGNAL */   // the terms already used up
    logic [N*W-1:0] t;
    /* verilator lint_on UNUSEDSIGNAL */
    if (l == 0) begin : g_in
      assign t = in_i;
    end else begin : g_l
      localparam int P = left(l - 1);
      for (genvar g = 0; g < P / 3; g++) begin : g_fa
        logic [W-1:0] x, y, z;
        assign {z, y, x} = g_lv[l-1].t[3*g*W +: 3*W];
        assign t[2*g*W +: W]       = x ^ y ^ z;
        assign t[(2*g + 1)*W +: W] = {(x[W-2:0] & y[W-2:0]) | (x[W-2:0] & z[W-2:0]) | (y[W-2:0] & z[W-2:0]), 1'b0};
      end
      if (P % 3 != 0) begin : g_rest
        assign t[2*(P/3)*W +: (P%3)*W] = g_lv[l-1].t[3*(P/3)*W +: (P%3)*W];
      end
      assign t[N*W-1 : left(l)*W] = '0;
    end
  end
  assign {c_o, s_o} = g_lv[LV].t[2*W-1:0];
endmodule

// The same, as small as it gets: one inverting gate per bit in the carry chain,
// alternately AND-OR and OR-AND, so no inverters. (* keep *) as above.
module nn_rca #(
    parameter int W = 16
) (
    input  logic [W-1:0] a_i, b_i,
    output logic [W-1:0] sum_o,
    output logic         c_o                 // carry out (W even)
);
`ifdef NN_BEHAV
  assign {c_o, sum_o} = {1'b0, a_i} + {1'b0, b_i};
`else
  /* verilator lint_off UNUSEDSIGNAL */
  /* verilator lint_off UNOPTFLAT */
  (* keep *) logic [W:0] c;                  // carry into bit i; inverted for odd i
  /* verilator lint_on UNOPTFLAT */
  /* verilator lint_on UNUSEDSIGNAL */
  assign c[0] = 1'b0;
  assign c_o  = c[W];
  for (genvar i = 0; i < W; i++) begin : g_bit
    logic x;
    assign x = a_i[i] ^ b_i[i];
    if (i % 2 == 0) begin : g_even
      assign c[i+1]   = !((a_i[i] & b_i[i]) | ((a_i[i] | b_i[i]) & c[i]));
      assign sum_o[i] = x ^ c[i];
    end else begin : g_odd
      assign c[i+1]   = !(!(a_i[i] & b_i[i]) & (!(a_i[i] | b_i[i]) | c[i]));
      assign sum_o[i] = !(x ^ c[i]);
    end
  end
`endif
endmodule

// 24-bit a plus signed 17-bit b. The top 8 bits only go up or down by one, or
// stay: their carries are ready before the low half's carry arrives.
module nn_accadd (
    input  logic [23:0] a_i,
    input  logic [16:0] b_i,
    output logic [23:0] sum_o
);
`ifdef NN_FAST_SIM
  assign sum_o = a_i + 24'($signed(b_i));
`else
  logic       c, e;
  logic [7:0] f, up;                         // up[i]: a change reaches bit 16 + i
  nn_rca #(.W(16)) u_lo (.a_i(a_i[15:0]), .b_i(b_i[15:0]), .sum_o(sum_o[15:0]), .c_o(c));
  assign f = a_i[23:16] ^ {8{b_i[16]}};      // +1: all lower bits 1; -1: all 0
  always_comb begin
    up = '1;
    for (int i = 1; i < 8; i++) for (int j = 0; j < i; j++) up[i] &= f[j];
  end
  (* keep *) logic e_k;
  assign e   = c ^ b_i[16];
  assign e_k = e;
  assign sum_o[23:16] = a_i[23:16] ^ (up & {8{e_k}});
`endif
endmodule

// Full and half adder: the library's cells with NN_CLKGATE.
module nn_fa (
    input  logic a_i, b_i, c_i,
    output logic s_o, c_o
);
`ifdef NN_CLKGATE
  sky130_fd_sc_hd__fa_1 u_fa (.A(a_i), .B(b_i), .CIN(c_i), .SUM(s_o), .COUT(c_o));
`else
  assign {c_o, s_o} = 2'(a_i) + 2'(b_i) + 2'(c_i);
`endif
endmodule

// Adds bits of different weights: N bits (per column j) in_i[j][N-1:0] of weight 2^j and
// the constant C, into s_o + c_o (modulo 2^W). Dadda's scheme: each layer
// brings the highest column down to the next of 13, 9, 6, 4, 3, 2 with as few adders as
// possible. Late inputs belong at a column's high indices, they enter last.
module nn_heap #(
    parameter int W = 17,
    parameter int H = 9,                     // highest column, constant included
    parameter logic [4*W-1:0] N = '0,    // 4 bits per column
    parameter logic [W-1:0]      C = '0
) (
    /* verilator lint_off UNUSEDSIGNAL */    // bits above N
    input  logic [W-1:0][H-1:0] in_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [W-1:0]        s_o, c_o
);
`ifdef NN_BEHAV
  assign c_o = '0;
  always_comb begin
    s_o = C;
    for (int j = 0; j < W; j++)
      for (int i = 0; i < H; i++) if (i < int'(N[4*j +: 4])) s_o = s_o + (W'(in_i[j][i]) << j);
  end
`else
  function automatic int target(input int l);  // height after layer l counted from the last (0)
    target = (l == 0) ? 2 : (l == 1) ? 3 : (l == 2) ? 4 : (l == 3) ? 6 : 9;
  endfunction
  localparam int LV = (H <= 3) ? 1 : (H <= 4) ? 2 : (H <= 6) ? 3 : (H <= 9) ? 4 : 5;
  // For layer l and column j, 5 bits each at 20*(W*l + j): the column's height
  // before the layer, the half adders in it (0 or 1), the full adders, and the
  // carries that enter from column j-1. One table: Yosys is slow at functions.
  function automatic logic [20*W*LV-1:0] plan();
    logic [W*5-1:0] m;
    int ci, ex, h, f, a;
    m = '0;
    for (int i = 0; i < W; i++) m[5*i +: 5] = 5'(N[4*i +: 4]) + 5'(C[i]);
    for (int k = 0; k < LV; k++) begin
      ci = 0;
      for (int i = 0; i < W; i++) begin
        h  = int'({27'b0, m[5*i +: 5]});
        ex = h + ci - target(LV - 1 - k);
        f  = (ex > 0) ? ex / 2 : 0;
        a  = (ex > 0) ? ex % 2 : 0;
        plan[20*(W*k + i) +: 20] = {5'(ci), 5'(f), 5'(a), 5'(h)};
        m[5*i +: 5] = 5'(h + ci - 2*f - a);
        ci = f + a;
      end
    end
  endfunction
  localparam logic [20*W*LV-1:0] PLAN = plan();
  localparam int M = H + 1;
  for (genvar l = 0; l <= LV; l++) begin : g_lv
    /* verilator lint_off UNUSEDSIGNAL */
    /* verilator lint_off UNDRIVEN */
    logic [W*M-1:0] t;                       // the bits before layer l
    logic [W*M-1:0] n;                       // and after it
    logic [W*M-1:0] cy;                      // the carries out of layer l, by column of origin
    /* verilator lint_on UNDRIVEN */
    /* verilator lint_on UNUSEDSIGNAL */
    if (l > 0) begin : g_t
      assign t = g_lv[l-1].n;
    end
    for (genvar j = 0; j < W; j++) begin : g_col
      if (l == 0) begin : g_in               // the constant first
        for (genvar i = 0; i < M; i++) begin : g_b
          if (C[j] && i == 0) assign t[M*j] = 1'b1;
          else if (i - int'(C[j]) < int'(N[4*j +: 4])) assign t[M*j + i] = in_i[j][i - int'(C[j])];
          else assign t[M*j + i] = 1'b0;
        end
      end
      if (l < LV) begin : g_add
        localparam logic [19:0] PL = PLAN[20*(W*l + j) +: 20];
        localparam int NB = int'(PL[4:0]), HA = int'(PL[9:5]), FA = int'(PL[14:10]), CI = int'(PL[19:15]);
        localparam int NX = NB - 2*FA - HA;  // left in this column, without the carries
        for (genvar i = 0; i < FA; i++) begin : g_fa
          if (l == 0 && i == 0 && C[j]) begin : g_c
            assign n[M*j] = !(t[M*j + 1] ^ t[M*j + 2]);
            assign cy[M*j]          = t[M*j + 1] | t[M*j + 2];
          end else begin : g_f
            nn_fa u_fa (.a_i(t[M*j + 3*i]), .b_i(t[M*j + 3*i + 1]), .c_i(t[M*j + 3*i + 2]),
                        .s_o(n[M*j + i]), .c_o(cy[M*j + i]));
          end
        end
        if (HA == 1) begin : g_ha
          assign n[M*j + FA] = t[M*j + 3*FA] ^ t[M*j + 3*FA + 1];
          assign cy[M*j + FA]          = t[M*j + 3*FA] & t[M*j + 3*FA + 1];
        end
        for (genvar i = FA + HA; i < M; i++) begin : g_rest
          if (i < FA + HA + CI) assign n[M*j + i] = cy[M*(j - 1) + i - FA - HA];
          else if (i < NX + CI) assign n[M*j + i] = t[M*j + i - CI + 2*FA + HA];
          else assign n[M*j + i] = 1'b0;
        end
      end else begin : g_out
        assign s_o[j] = t[M*j];
        assign c_o[j] = t[M*j + 1];
      end
    end
  end
`endif
endmodule

// Signed 9 x 8. The partial products with a negative weight are inverted and
// the constant corrects for it (Baugh-Wooley), so no row is sign-extended.
module nn_mul9x8 (
    input  logic [8:0]  a_i,
    input  logic [7:0]  b_i,
    output logic [16:0] p_o
);
`ifdef NN_FAST_SIM // whole programs: the structure below slows Verilator down
  // 0 times an unknown value is 0, as in the gates (depthwise reads a row past its input, with
  // weight 0); in Icarus Verilog `*` alone makes it unknown.
  assign p_o = (b_i == 8'd0) ? 17'd0 : 17'($signed(a_i) * $signed(b_i));
`elsif NN_BEHAV
  assign p_o = 17'($signed(a_i) * $signed(b_i));
`else
  logic [16:0][8:0] pp;
  logic [16:0]      s, c;
  function automatic logic [67:0] cnt();
    for (int b = 0; b < 17; b++) cnt[4*b +: 4] = (b < 8) ? 4'(b + 1) : (b < 16) ? 4'(16 - b) : 4'd0;
  endfunction
  for (genvar b = 0; b < 17; b++) begin : g_col
    localparam int J0 = (b > 8) ? b - 8 : 0;   // first row that reaches bit b
    for (genvar i = 0; i < 9; i++) begin : g_t
      localparam int J = J0 + i;
      if (J < 8 && b >= J && b - J < 9) begin : g_and
        if ((b - J == 8) != (J == 7)) assign pp[b][i] = !(a_i[b - J] & b_i[J]);
        else                          assign pp[b][i] = a_i[b - J] & b_i[J];
      end else begin : g_no
        assign pp[b][i] = 1'b0;
      end
    end
  end
  nn_heap #(.W(17), .H(9), .N(cnt()), .C(17'h10180)) u_heap (.in_i(pp), .s_o(s), .c_o(c));
  /* verilator lint_off PINCONNECTEMPTY */
  nn_rca #(.W(17)) u_add (.a_i(s), .b_i(c), .sum_o(p_o), .c_o());
  /* verilator lint_on PINCONNECTEMPTY */
`endif
endmodule

// Signed 24 times unsigned 8, same method.
module nn_mul24x8u (
    input  logic [23:0] a_i,
    input  logic [7:0]  b0_i, b1_i,        // the same value: two copies
    output logic [31:0] p_o
);
`ifdef NN_BEHAV
  assign p_o = 32'($signed(a_i) * $signed({1'b0, b1_i}));
`else
  logic [31:0][8:0] pp;
  logic [31:0]      s, c;
  function automatic logic [127:0] cnt();
    for (int b = 0; b < 32; b++) cnt[4*b +: 4] = (b < 8) ? 4'(b + 1) : (b < 24) ? 4'd8 : 4'(31 - b);
  endfunction
  for (genvar b = 0; b < 32; b++) begin : g_col
    localparam int J0 = (b > 23) ? b - 23 : 0;
    for (genvar i = 0; i < 9; i++) begin : g_t
      localparam int J = J0 + i;
      if (J < 8 && b >= J && b - J < 24) begin : g_and
        assign pp[b][i] = (a_i[b - J] & ((b - J < 12) ? b0_i[J] : b1_i[J])) ^ (b - J == 23);
      end else begin : g_no
        assign pp[b][i] = 1'b0;
      end
    end
  end
  // -2^23 for each row: -(255 << 23)
  nn_heap #(.W(32), .H(9), .N(cnt()), .C(32'h80800000)) u_heap (.in_i(pp), .s_o(s), .c_o(c));
  nn_add #(.W(32)) u_add (.a_i(s), .b_i(c), .cin_i(1'b0), .sum_o(p_o));
`endif
endmodule

// A word of storage that is written rarely. With NN_CLKGATE it is latches, a
// quarter smaller than flip-flops: open in the first half of the cycle after
// en_i, when dq_i, d_i a cycle later from a register, holds still. Without, a
// register that takes d_i. The same to the outside: q_o has the value from the
// cycle after en_i.
module nn_lat #(
    parameter int W = 32
) (
    input  logic         clk_i,
    input  logic         en_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [W-1:0] d_i, dq_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [W-1:0] q_o
);
`ifdef NN_CLKGATE
  logic gclk;
  nn_clkgate u_cg (.clk_i(clk_i), .en_i(en_i), .clk_o(gclk));
  for (genvar i = 0; i < W; i++) begin : g_b
    sky130_fd_sc_hd__dlxtp_1 u_l (.D(dq_i[i]), .GATE(gclk), .Q(q_o[i]));
  end
`else
  always_ff @(posedge clk_i) if (en_i) q_o <= d_i;
`endif
endmodule

// Multiplexers out of the library's 4-to-1 cell (NN_CLKGATE).
module nn_mux4 #(
    parameter int W = 32
) (
    input  logic [3:0][W-1:0] d_i,
    input  logic [1:0]        sel_i,
    output logic [W-1:0]      q_o
);
`ifdef NN_CLKGATE
  for (genvar i = 0; i < W; i++) begin : g_b
    sky130_fd_sc_hd__mux4_1 u_m (.A0(d_i[0][i]), .A1(d_i[1][i]), .A2(d_i[2][i]), .A3(d_i[3][i]),
                                 .S0(sel_i[0]), .S1(sel_i[1]), .X(q_o[i]));
  end
`else
  assign q_o = d_i[sel_i];
`endif
endmodule

module nn_mux16 #(
    parameter int W = 32
) (
    input  logic [15:0][W-1:0] d_i,
    input  logic [3:0]         sel_i,
    output logic [W-1:0]       q_o
);
  logic [3:0][W-1:0] m;
  for (genvar i = 0; i < 4; i++) begin : g_m
    nn_mux4 #(.W(W)) u_m (.d_i(d_i[4*i +: 4]), .sel_i(sel_i[1:0]), .q_o(m[i]));
  end
  nn_mux4 #(.W(W)) u_o (.d_i(m), .sel_i(sel_i[3:2]), .q_o(q_o));
endmodule
