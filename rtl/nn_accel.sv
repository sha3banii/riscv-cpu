`timescale 1ns / 1ps

// INT8 neural-network accelerator: 16 multipliers in a 4 x 4 array, a
// requantize unit, and a sequencer that runs a whole network from a list of
// descriptors in data memory. docs/nn_accel.md is the full description.
//
// It has no memory of its own except a 256-byte operand buffer: it reads and
// writes the core's data memory, one 32-bit word per cycle, in the cycles the
// core does not use (the core always wins, so it never waits).
//
// Two operations, both bit-exact with TFLite's INT8 reference kernels:
//   MATMUL     out[p][c] = rq(bias[c] + sum_k in[p][k] * w[c][k])
//              Pointwise convolution, fully connected, and any convolution
//              whose input patches have been laid out in rows (im2col).
//              4 rows p at a time: each holds its inputs in the operand
//              buffer, and every weight word (4 weights) goes to all 4 rows:
//              16 MACs per cycle.
//   DEPTHWISE  out[p][c] = rq(bias[c] + sum_t (in[p+t][c] + 128) * w[t][c])
//              Depthwise convolution (stride 1) and average pooling. The
//              weights sit in the buffer (a copy per row) and the inputs
//              stream. Row r computes output pixel (ox, oy + r), lane l
//              channel l, so an input word (4 channels) serves up to 4
//              output pixels, each with its own weight: up to 16 MACs per
//              cycle, 12 for a 3-high kernel.
//
// Start: the core stores {16'hACCE, descriptor address} to DOORBELL; end: the
// accelerator writes 0 there. The store is observed, not decoded, so it also
// lands in memory, and the core polls the same word with ordinary loads.
//
// Descriptor (8 words; the next one follows it directly):
//   0  [0] depthwise  [1] single rounding  [2] last descriptor
//      [3] rewind the stream for every channel group (depthwise)
//      [7:4] K-1: words per row (matmul) or weight words (depthwise), K >= 2
//      [15:8] output channels/4 - 1   [23:16] output zero point (signed)
//   1  input address     2  stream address     3  output address
//   4  [15:0] bytes per input pixel, [31:16] per input row   (depthwise)
//   5  [15:0] output pixels (matmul) or bytes per output row (depthwise),
//      [31:16] bytes per output pixel
//   6  [7:0] input width-1, [15:8] input height-1,
//      [23:16] output width-1, [31:24] output height-1       (depthwise)
//   7  [7:0] kernel width-1, [15:8] kernel height-1, [16] pad by 1 (depthwise)
// All addresses are word-aligned.
//
// Stream: matmul, per output channel: {shift[7:0], bias[23:0]}, multiplier,
// K weight words. Depthwise, per 4 channels: 4 x {shift/bias, multiplier},
// then K words of 4 weights (one per channel), one word per kernel position.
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
    output logic        mem_we_o,
    output logic [15:2] mem_addr_o,
    output logic [31:0] mem_wdata_o,
    input  logic [31:0] mem_rdata_i,
    output logic        busy_o
);

  // ---- Doorbell ------------------------------------------------------
  // Compared on registered copies, so it adds nothing to the store path.
  logic        snp_v;
  logic [15:0] snp_a;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] snp_d;
  /* verilator lint_on UNUSEDSIGNAL */
  always_ff @(posedge clk_i) begin
    snp_v <= rst_ni && core_we_word_i;
    snp_a <= core_addr_i;
    snp_d <= core_wdata_i;
  end
  logic go;
  assign go = snp_v && snp_a == DOORBELL && snp_d[31:16] == 16'hACCE;

  // ---- Descriptor registers ------------------------------------------
  logic        c_dw, c_single, c_last, c_rewind;
  logic [3:0]  c_km1;
  logic [7:0]  c_ncgm1;
  logic signed [7:0] c_yzp;
  logic [15:2] c_in, c_stream, c_out;
  logic [15:0] c_ipitch, c_irow, c_npx, c_opitch;   // c_npx: also the output row pitch
  logic [7:0]  c_wm1, c_hm1, c_nxm1, c_nym1, c_kwm1, c_khm1;
  logic        c_pad;

  // ---- Request register and read tags --------------------------------
  typedef struct packed {
    logic       desc;    // descriptor word idx
    logic       bufw;    // operand buffer: word idx of row sel (all: depthwise)
    logic       para;    // {shift, bias} of parameter set sel
    logic       parm;    // multiplier of parameter set sel
    logic       mac;     // operand word: multiply with buffer word idx
    logic       first;   // start from the bias
    logic       last;    // the accumulators are complete after this one
    logic [1:0] nr;      // active rows - 1 (with last)
    logic [1:0] sel;
    logic [3:0] idx;
    logic [3:0] rv;      // rows that use this word (depthwise)
  } tag_t;

  logic        req_v, req_we;
  logic [15:2] req_addr;
  logic [31:0] req_wdata;
  tag_t        req_tag;
  /* verilator lint_off UNUSEDSIGNAL */
  tag_t        t1, t2;       // t2: the word is on mem_rdata_i
  /* verilator lint_on UNUSEDSIGNAL */

  logic gnt, slot_free;
  assign gnt       = req_v && !core_req_i;
  assign slot_free = !req_v || gnt;
  assign mem_re_o    = gnt && !req_we;
  assign mem_we_o    = gnt && req_we;
  assign mem_addr_o  = req_addr;
  assign mem_wdata_o = req_wdata;

  // ---- Sequencer -----------------------------------------------------
  typedef enum logic [3:0] {
    S_IDLE, S_DESC, S_DWAIT, S_START, S_MM_BUF, S_PA, S_PM, S_MAC,
    S_DW_PAR, S_DW_W, S_DW_MAC, S_DW_GAP, S_DRAIN, S_DONE
  } state_t;
  state_t state;

  logic [15:2] dptr, iptr, sptr;
  logic [3:0]  k;
  logic [1:0]  row;
  logic [7:0]  ncg;                     // channel group
  logic [1:0]  ch;                      // channel within the group (matmul)
  logic [15:0] px_left;
  logic [1:0]  nr;                      // rows in this pixel group - 1

  // Depthwise position: output pixels (ox, oy..oy+nr), tap (kx, ky) as seen
  // from pixel oy (row r sees ky - r), and the input pixel (ix, iy) under it. Addresses only ever step forward: tap, start of
  // the kernel row, start of the pixel, start of the output row.
  logic [7:0]  ox, oy, kx, ky, ix, iy, ix0, iy0;
  logic [15:0] a_tap, a_krow, a_px, a_line, a_grp;
  logic [3:0]  w_tap, w_krow;           // weight word (modulo 16)
  logic [7:0]  oy_left;                 // output rows after this one
  logic        pad_l, pad_t;            // first column / row of a padded map
  assign pad_l = c_pad && ox == 0;
  assign pad_t = c_pad && oy == 0;
  logic [15:0] a_line_nxt;
  assign a_line_nxt = a_line + (c_irow << 2) - (pad_t ? c_irow : 16'd0);

  assign oy_left = c_nym1 - oy;
  assign nr = c_dw ? ((oy_left >= 8'd3)  ? 2'd3 : oy_left[1:0])
                   : ((px_left >= 16'd4) ? 2'd3 : 2'(px_left[1:0] - 2'd1));

  // Output words: opend from their first result entering the requantizer until
  // they leave for memory, oready once complete.
  logic [3:0] opend, oready;
  logic [1:0] wptr;
  logic       last_ok;                  // the next set of accumulators has a place to go
  logic       results_done;             // every result so far has left for memory

  logic        gen_v;
  logic [15:2] gen_addr;
  tag_t        gen_tag;
  logic        take_wr, take_rd, dn_wr;
  logic        kx_end, ky_end, px_end;
  assign kx_end = kx == c_kwm1 || ix == c_wm1;
  assign ky_end = ky == c_khm1 + 8'(nr) || iy == c_hm1;
  assign px_end = ox == c_nxm1 && oy_left <= 8'd3;

  always_comb begin
    gen_v       = 1'b0;
    gen_addr    = sptr;
    gen_tag     = '0;
    gen_tag.idx = k;
    gen_tag.sel = ch;
    gen_tag.nr  = nr;
    case (state)
      S_DESC:   begin gen_v = 1'b1; gen_addr = dptr; gen_tag.desc = 1'b1; end
      S_MM_BUF: begin gen_v = 1'b1; gen_addr = iptr; gen_tag.bufw = 1'b1; gen_tag.sel = row; end
      S_PA:     begin gen_v = 1'b1; gen_tag.para = 1'b1; end
      S_PM:     begin gen_v = 1'b1; gen_tag.parm = 1'b1; end
      S_MAC: begin
        gen_tag.mac   = 1'b1;
        gen_tag.first = k == 0;
        gen_tag.last  = k == c_km1;
        gen_v = !gen_tag.last || last_ok;
      end
      S_DW_PAR: begin
        gen_v = 1'b1; gen_tag.para = !k[0]; gen_tag.parm = k[0]; gen_tag.sel = k[2:1];
      end
      S_DW_W:   begin gen_v = 1'b1; gen_tag.bufw = 1'b1; end
      S_DW_MAC: begin
        gen_addr      = a_tap[15:2];
        gen_tag.mac   = 1'b1;
        gen_tag.idx   = w_tap;
        gen_tag.first = a_tap == a_px;
        gen_tag.last  = kx_end && ky_end;
        for (int r = 0; r < 4; r++)
          gen_tag.rv[r] = 2'(r) <= nr && ky >= 8'(r) && ky - 8'(r) <= c_khm1;
        gen_v = !gen_tag.last || last_ok;
      end
      default: ;
    endcase
  end
  assign take_wr = slot_free && oready[wptr];
  assign take_rd = slot_free && !oready[wptr] && gen_v;
  assign dn_wr   = slot_free && state == S_DONE;   // nothing else is pending then

  logic [31:0] obuf [4];
  logic [15:0] waddr;

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      req_v <= 1'b0;
      t1    <= '0;
      t2    <= '0;
    end else begin
      if (slot_free) req_v <= take_wr || take_rd || dn_wr;
      t1 <= mem_re_o ? req_tag : '0;
      t2 <= t1;
    end
    if (slot_free) begin
      req_we    <= take_wr || dn_wr;
      req_addr  <= dn_wr ? DOORBELL[15:2] : take_wr ? waddr[15:2] : gen_addr;
      req_wdata <= dn_wr ? 32'b0 : obuf[wptr];
      req_tag   <= (take_wr || dn_wr) ? '0 : gen_tag;
    end
  end

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      state <= S_IDLE;
    end else begin
      case (state)
        S_IDLE: if (go) begin
          dptr  <= snp_d[15:2];
          k     <= 4'd0;
          state <= S_DESC;
        end
        S_DESC: if (take_rd) begin
          dptr <= dptr + 14'd1;
          k    <= k + 4'd1;
          if (k == 4'd7) state <= S_DWAIT;
        end
        S_DWAIT: if (!req_v && !t1.desc && !t2.desc) state <= S_START;
        S_START: begin
          k       <= 4'd0;
          row     <= 2'd0;
          ch      <= 2'd0;
          ncg     <= 8'd0;
          iptr    <= c_in;
          sptr    <= c_stream;
          px_left <= c_npx;
          a_grp   <= {c_in, 2'b0};
          state   <= c_dw ? S_DW_PAR : S_MM_BUF;
        end

        // ---- matmul ----
        S_MM_BUF: if (take_rd) begin
          iptr <= iptr + 14'd1;
          k    <= (k == c_km1) ? 4'd0 : k + 4'd1;
          if (k == c_km1) begin
            row <= row + 2'd1;
            if (row == nr) begin
              row   <= 2'd0;
              sptr  <= c_stream;
              state <= S_PA;
            end
          end
        end
        S_PA: if (take_rd) begin sptr <= sptr + 14'd1; state <= S_PM; end
        S_PM: if (take_rd) begin sptr <= sptr + 14'd1; state <= S_MAC; end
        S_MAC: if (take_rd) begin
          sptr <= sptr + 14'd1;
          k    <= (k == c_km1) ? 4'd0 : k + 4'd1;
          if (k == c_km1) begin
            ch    <= ch + 2'd1;
            state <= S_PA;
            if (ch == 2'd3) begin
              ncg <= ncg + 8'd1;
              if (ncg == c_ncgm1) begin
                ncg     <= 8'd0;
                px_left <= px_left - 16'd4;
                state   <= (px_left <= 16'd4) ? S_DRAIN : S_MM_BUF;
              end
            end
          end
        end

        // ---- depthwise ----
        S_DW_PAR: if (take_rd) begin
          sptr <= sptr + 14'd1;
          k    <= (k == 4'd7) ? 4'd0 : k + 4'd1;
          if (k == 4'd7) state <= S_DW_W;
        end
        S_DW_W: if (take_rd) begin
          sptr <= sptr + 14'd1;
          k    <= (k == c_km1) ? 4'd0 : k + 4'd1;
          if (k == c_km1) state <= S_DW_MAC;
          // First pixel of the group.
          ox <= 8'd0; oy <= 8'd0;
          kx <= {7'b0, c_pad}; ky <= {7'b0, c_pad};
          ix <= 8'd0; iy <= 8'd0; ix0 <= 8'd0; iy0 <= 8'd0;
          a_tap <= a_grp; a_krow <= a_grp; a_px <= a_grp; a_line <= a_grp;
          w_tap  <= c_pad ? 4'(c_kwm1 + 8'd2) : 4'd0;
          w_krow <= c_pad ? 4'(c_kwm1 + 8'd2) : 4'd0;
        end
        S_DW_MAC: if (take_rd) begin
          if (!kx_end) begin
            kx    <= kx + 8'd1;
            ix    <= ix + 8'd1;
            a_tap <= a_tap + c_ipitch;
            w_tap <= w_tap + 4'd1;
          end else if (!ky_end) begin
            kx     <= {7'b0, pad_l};
            ix     <= ix0;
            ky     <= ky + 8'd1;
            iy     <= iy + 8'd1;
            a_tap  <= a_krow + c_irow;
            a_krow <= a_krow + c_irow;
            w_tap  <= w_krow + 4'(c_kwm1 + 8'd1);
            w_krow <= w_krow + 4'(c_kwm1 + 8'd1);
          end else begin
            if (ox != c_nxm1) begin
              // Next column. From a padded first column, the kernel still
              // starts at input column 0 (now with all its columns).
              ox     <= ox + 8'd1;
              kx     <= 8'd0;
              ky     <= {7'b0, pad_t};
              ix0    <= pad_l ? ix0 : ix0 + 8'd1;
              ix     <= pad_l ? ix0 : ix0 + 8'd1;
              iy     <= iy0;
              a_px   <= pad_l ? a_px : a_px + c_ipitch;
              a_krow <= pad_l ? a_px : a_px + c_ipitch;
              a_tap  <= pad_l ? a_px : a_px + c_ipitch;
              w_tap  <= pad_t ? 4'(c_kwm1 + 8'd1) : 4'd0;
              w_krow <= pad_t ? 4'(c_kwm1 + 8'd1) : 4'd0;
            end else if (!px_end) begin
              // Next 4 output rows, first column. From a padded first row the
              // input window moves 3 rows: it started at row 0, not -1.
              ox     <= 8'd0;
              oy     <= oy + 8'd4;
              kx     <= {7'b0, c_pad};
              ky     <= 8'd0;
              ix0    <= 8'd0;
              ix     <= 8'd0;
              iy0    <= iy0 + (pad_t ? 8'd3 : 8'd4);
              iy     <= iy0 + (pad_t ? 8'd3 : 8'd4);
              a_line <= a_line_nxt;
              a_px   <= a_line_nxt;
              a_krow <= a_line_nxt;
              a_tap  <= a_line_nxt;
              w_tap  <= {3'b0, c_pad};
              w_krow <= {3'b0, c_pad};
            end else begin
              ncg   <= ncg + 8'd1;
              a_grp <= a_grp + 16'd4;
              state <= (ncg == c_ncgm1) ? S_DRAIN : S_DW_GAP;
            end
          end
        end
        // The parameter registers are in use until the group is finished.
        S_DW_GAP: if (results_done) begin
          if (c_rewind) sptr <= c_stream;
          state <= S_DW_PAR;
        end

        S_DRAIN: if (results_done) begin
          k     <= 4'd0;
          state <= c_last ? S_DONE : S_DESC;
        end
        S_DONE: if (slot_free) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
    end
  end
  // Busy until the final write to the doorbell has reached the memory.
  assign busy_o = state != S_IDLE || req_v;

  always_ff @(posedge clk_i) if (t2.desc) begin
    case (t2.idx[2:0])
      3'd0: begin
        {c_rewind, c_last, c_single, c_dw} <= mem_rdata_i[3:0];
        c_km1   <= mem_rdata_i[7:4];
        c_ncgm1 <= mem_rdata_i[15:8];
        c_yzp   <= mem_rdata_i[23:16];
      end
      3'd1: c_in     <= mem_rdata_i[15:2];
      3'd2: c_stream <= mem_rdata_i[15:2];
      3'd3: c_out    <= mem_rdata_i[15:2];
      3'd4: {c_irow, c_ipitch} <= mem_rdata_i;
      3'd5: {c_opitch, c_npx}  <= mem_rdata_i;
      3'd6: {c_nym1, c_nxm1, c_hm1, c_wm1} <= mem_rdata_i;
      default: {c_pad, c_khm1, c_kwm1} <= mem_rdata_i[16:0];
    endcase
  end

  // ---- Operand buffer: 4 rows of 16 words ------------------------------
  // Written from the memory word (t2), read one cycle earlier (t1) into
  // bufq, so a word is usable by any read issued two or more after its own.
  logic [31:0] obm  [4][16];
  logic [31:0] bufq [4];
  for (genvar r = 0; r < 4; r++) begin : g_buf
    logic [3:0] rdx;
    assign rdx = c_dw ? t1.idx - 4'(r * (32'(c_kwm1[3:0]) + 1)) : t1.idx;
    always_ff @(posedge clk_i) begin
      if (t2.bufw && (c_dw || t2.sel == 2'(r))) obm[r][t2.idx] <= mem_rdata_i;
      // Depthwise: row r is r output pixels further down, so its weight is r
      // kernel rows further up; 0 where its kernel does not reach.
      if (t1.mac) bufq[r] <= (c_dw && !t1.rv[r]) ? 32'b0 : obm[r][rdx];
    end
  end

  // ---- Per-channel parameters: 4 sets ----------------------------------
  logic signed [23:0] p_bias [4];
  logic        [3:0]  p_shr  [4];    // right shift (0..15)
  logic        [30:0] p_mul  [4];
  always_ff @(posedge clk_i) begin
    if (t2.para) begin
      p_bias[t2.sel] <= mem_rdata_i[23:0];
      p_shr[t2.sel]  <= mem_rdata_i[27:24];
    end
    if (t2.parm) p_mul[t2.sel] <= mem_rdata_i[30:0];
  end

  // ---- 4 x 4 multipliers, adder trees, accumulators --------------------
  // Memory byte times buffer byte, signed. Depthwise: the memory byte is the
  // input plus 128 (its zero point is -128), 0..255, and every lane has its own
  // accumulator. Matmul: a row's 4 products go to its accumulator 0.
  // Accumulators and hold are indexed {row, lane}.
  logic signed [17:0] psum_d [16], psum [16];
  logic signed [23:0] acc [16], hold [16];
  for (genvar r = 0; r < 4; r++) begin : g_row
    logic signed [16:0] p [4];
    for (genvar l = 0; l < 4; l++) begin : g_lane
      logic signed [8:0] a;
      logic signed [7:0] b;
      assign a = {!c_dw && mem_rdata_i[8*l + 7], c_dw ^ mem_rdata_i[8*l + 7], mem_rdata_i[8*l +: 7]};
      assign b = bufq[r][8*l +: 8];
      assign p[l] = 17'(a * b);
      if (l != 0) begin : g_own
        assign psum_d[4*r + l] = 18'(p[l]);
      end
    end
    assign psum_d[4*r] = c_dw ? 18'(p[0]) : 18'(p[0]) + 18'(p[1]) + 18'(p[2]) + 18'(p[3]);
  end

  typedef struct packed {
    logic       mac, first, last;
    logic [1:0] nr, sel;
  } mtag_t;
  mtag_t m1;             // psum valid
  logic  m2_last;        // acc complete
  logic [1:0] m2_nr, m2_sel;
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      m1      <= '0;
      m2_last <= 1'b0;
    end else begin
      m1      <= {t2.mac, t2.first, t2.last, t2.nr, t2.sel};
      m2_last <= m1.mac && m1.last;
    end
    m2_nr  <= m1.nr;
    m2_sel <= m1.sel;
    for (int i = 0; i < 16; i++) if (c_dw || i % 4 == 0) begin
      if (t2.mac) psum[i] <= psum_d[i];
      if (m1.mac)
        acc[i] <= (m1.first ? p_bias[c_dw ? 2'(i % 4) : m1.sel] : acc[i]) + 24'(psum[i]);
      if (m2_last) hold[i] <= acc[i];
    end
  end

  // ---- Requantize: one result per cycle --------------------------------
  // q = rdivpot(round(hold * mul / 2^31), shift) + zero point, clamped.
  // round() is to nearest, ties up (= gemmlowp's doubling high multiply for a
  // positive multiplier); rdivpot() to nearest, ties away from zero. With
  // `single` (TFLite's fully-connected layer) one rounding: the first step
  // truncates and the second rounds ties up, which is exact, since nested
  // floors compose (with shift 0 there is no second step: the first rounds).
  // The 24 x 31 multiply is two half products, added in the next cycle.
  //
  // Results leave hold in order {row, lane}: all of a row's 4 channels
  // (depthwise), or one channel per set (matmul). A row's first result waits
  // until the row's previous output word has left for memory.
  logic       rq_on, rq_go;
  logic [1:0] rq_r, rq_l, rq_nr, rq_sel, rq_ln;
  logic [4:0] rq_rem;                      // results still in hold
  assign rq_ln = c_dw ? rq_l : rq_sel;     // channel: parameter set, output byte
  assign rq_on = rq_rem != 0;
  assign rq_go = rq_on && !(rq_ln == 2'd0 && opend[rq_r]);

  // A new set lands in hold 6 cycles or more after its last read is issued,
  // so it may be issued once at most 6 results are left that cannot be held
  // up: those of rows whose output words are free.
  logic last_fly;                          // a set is on its way to hold
  logic rows_free;
  always_comb begin
    rows_free = 1'b1;
    for (int r = 0; r < 4; r++)
      if (opend[r] && 2'(r) <= rq_nr && (2'(r) > rq_r || (2'(r) == rq_r && rq_ln == 2'd0)))
        rows_free = 1'b0;
  end
  assign last_ok      = !last_fly && (!rq_on || (rq_rem <= 5'd6 && rows_free));
  assign results_done = !last_fly && !rq_on && opend == 0;

  typedef struct packed {
    logic       v;
    logic [1:0] word, lane;                // output word buffer position
    logic [3:0] shr;
  } qtag_t;
  /* verilator lint_off UNUSEDSIGNAL */   // q3's shift
  qtag_t q0, q1, q2, q3;
  /* verilator lint_on UNUSEDSIGNAL */
  logic signed [23:0] qa;
  logic        [30:0] qm;
  logic signed [40:0] qlo, qhi;
  logic signed [23:0] qv;

  /* verilator lint_off UNUSEDSIGNAL */
  logic signed [57:0] q_full;
  /* verilator lint_on UNUSEDSIGNAL */
  logic q1_half;                           // the first step rounds
  assign q1_half = !c_single || q1.shr == 0;
  assign q_full = 58'(qlo) + (58'(qhi) <<< 16) + (q1_half ? 58'sd1 <<< 30 : 58'sd0);

  logic signed [24:0] q_rnd, q_shd, q_zp;   // q_shd: registered
  logic [7:0] q_byte;
  always_comb begin
    q_rnd = 25'(qv) + signed'((25'd1 << q2.shr) >> 1)
            - signed'({24'b0, !c_single && qv[23] && q2.shr != 0});
    q_zp  = q_shd + 25'(c_yzp);
    q_byte = (q_zp < -25'sd128) ? 8'h80 : (q_zp > 25'sd127) ? 8'h7F : q_zp[7:0];
  end

  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      rq_rem   <= 5'd0;
      last_fly <= 1'b0;
      q0 <= '0;
      q1 <= '0;
      q2 <= '0;
      q3 <= '0;
    end else begin
      if (m2_last)    rq_rem <= c_dw ? {1'b0, m2_nr, 2'b0} + 5'd4 : 5'(m2_nr) + 5'd1;
      else if (rq_go) rq_rem <= rq_rem - 5'd1;
      if (take_rd && gen_tag.last) last_fly <= 1'b1;
      else if (m2_last)            last_fly <= 1'b0;
      q0 <= {rq_go, rq_r, rq_ln, p_shr[rq_ln]};
      q1 <= q0;
      q2 <= q1;
      q3 <= q2;
    end
    if (m2_last) begin
      rq_r   <= 2'd0;
      rq_l   <= 2'd0;
      rq_nr  <= m2_nr;
      rq_sel <= m2_sel;
    end else if (rq_go) begin
      rq_l <= rq_l + 2'd1;
      if (!c_dw || rq_l == 2'd3) rq_r <= rq_r + 2'd1;
    end
    qa    <= hold[{rq_r, c_dw ? rq_l : 2'd0}];
    qm    <= p_mul[rq_ln];
    qlo   <= 41'(qa * $signed({1'b0, qm[15:0]}));
    qhi   <= 41'(qa * $signed({2'b0, qm[30:16]}));
    qv    <= q_full[54:31];
    q_shd <= q_rnd >>> q2.shr;
    if (q3.v) obuf[q3.word][8*q3.lane +: 8] <= q_byte;
  end

  // ---- Output words and their addresses --------------------------------
  // The writer runs behind the sequencer, so it keeps its own counters.
  // Order: a group's rows; then matmul: channel groups, pixel groups;
  // depthwise: columns, groups of 4 output rows, channel groups.
  logic [15:0] wg, wl, wch;                // starts of the enclosing loops
  logic [15:0] w_left;                     // rows left, this group's included
  logic [7:0]  w_cnt;                      // channel group or column
  logic        w_gend, w_cend;
  logic [15:0] w_pitch;
  assign w_pitch = c_dw ? c_npx : c_opitch;
  assign w_gend  = wptr == 2'd3 || 16'(wptr) == w_left - 16'd1;
  assign w_cend  = w_cnt == (c_dw ? c_nxm1 : c_ncgm1);
  always_ff @(posedge clk_i) begin
    if (!rst_ni || state == S_START) begin
      opend  <= 4'b0;
      oready <= 4'b0;
      wptr   <= 2'd0;
      waddr  <= {c_out, 2'b0};
      wg     <= {c_out, 2'b0};             // this group of rows
      wl     <= {c_out, 2'b0};             // this line of groups
      wch    <= {c_out, 2'b0};             // this channel group (depthwise)
      w_left <= c_dw ? 16'(c_nym1) + 16'd1 : c_npx;
      w_cnt  <= 8'd0;
    end else begin
      if (rq_go && rq_ln == 2'd0) opend[rq_r] <= 1'b1;
      if (q3.v && q3.lane == 2'd3) oready[q3.word] <= 1'b1;
      if (take_wr) begin
        opend[wptr]  <= 1'b0;
        oready[wptr] <= 1'b0;
        if (!w_gend) begin
          wptr  <= wptr + 2'd1;
          waddr <= waddr + w_pitch;
        end else begin
          wptr <= 2'd0;
          if (!w_cend) begin
            w_cnt <= w_cnt + 8'd1;
            wg    <= wg + (c_dw ? c_opitch : 16'd4);
            waddr <= wg + (c_dw ? c_opitch : 16'd4);
          end else begin
            w_cnt <= 8'd0;
            if (c_dw && w_left <= 16'd4) begin
              w_left <= 16'(c_nym1) + 16'd1;
              wch    <= wch + 16'd4;
              wl     <= wch + 16'd4;
              wg     <= wch + 16'd4;
              waddr  <= wch + 16'd4;
            end else begin
              w_left <= w_left - 16'd4;
              wl     <= wl + (w_pitch << 2);
              wg     <= wl + (w_pitch << 2);
              waddr  <= wl + (w_pitch << 2);
            end
          end
        end
      end
    end
  end

`ifndef SYNTHESIS
  always @(posedge clk_i) if (rst_ni) begin
    if (state == S_START && (c_km1 == 0 || c_npx == 0))
      $error("nn_accel: descriptor with K < 2 or no pixels");
    if (m2_last && !(rq_rem == 0 || (rq_rem == 5'd1 && rq_go)))
      $error("nn_accel: accumulators overwritten before requantization");
    if (q3.v && oready[q3.word])
      $error("nn_accel: output word overwritten before it was written");
    if (go && state != S_IDLE)
      $error("nn_accel: doorbell while busy (ignored)");
  end
`endif

endmodule
