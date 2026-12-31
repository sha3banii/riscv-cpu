`timescale 1ns / 1ps

// nn_accel on the chip's data memory (nn_accel_port + dmem_banked), against a
// reference model written from TFLite's arithmetic, not from the RTL.
//
// Each test is a random chain of 1-4 descriptors (shapes, strides through
// memory, weights, biases, multipliers, shifts, zero points), run while a
// random "core" uses the port at a random rate: loads whose data is checked,
// and stores to its own region. Afterwards all 64KB must equal the model's,
// so a stray write anywhere is an error too.
// Build and run: sim/run_nn_accel.sh
module tb_nn_accel #(parameter int NTESTS = 1200, parameter int NBANKS = 12);  // NBANKS: what the accelerator assumes; the memory has 16
  logic clk = 0, rst_n = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */

  logic [31:0] addr = 0, wdata = 0, rdata;
  logic [63:0] p_rdata;
  logic        re = 0, we = 0;
  logic [1:0]  size = 2'b10;
  logic        p_en, p_we, p_re;
  logic [15:2] p_addr;
  logic [1:0]  p_half;
  logic [63:0] p_data;
  logic        pb_v, pb_we;
  logic [1:0]  pb_half;
  logic [15:3] pb_addr;
  logic [63:0] pb_rdata_d, pb_rdata;
  nn_accel_port #(.NBANKS(NBANKS)) u_port (
      .clk_i(clk), .rst_ni(rst_n), .addr_i(addr), .re_i(re), .we_i(we), .wdata_i(wdata),
      .size_i(size), .rdata_wb_i(p_rdata), .ld_en_i(1'b0), .ld_we_i(1'b0), .ld_re_i(1'b0),
      .ld_addr_i(14'b0), .ld_data_i(32'b0), .p_en_o(p_en), .p_we_o(p_we), .p_re_o(p_re),
      .p_addr_o(p_addr), .p_half_o(p_half), .p_data_o(p_data),
      .pb_v_o(pb_v), .pb_we_o(pb_we), .pb_half_o(pb_half), .pb_addr_o(pb_addr), .pb_rdata_d_i(pb_rdata_d), .pb_rdata_i(pb_rdata));
  dmem_banked #(.NBANKS(16), .WIDE(1'b1)) u_dmem (
      .clk_i(clk), .addr_i(addr), .re_i(re), .we_i(we), .wdata_i(wdata), .size_i(size),
      .rdata_wb_o(rdata), .ld_en_i(p_en), .ld_we_i(p_we), .ld_re_i(p_re), .ld_addr_i(p_addr),
      .ld_half_i(p_half), .ld_data_i(p_data), .ld_rdata_o(p_rdata),
      .pb_v_i(pb_v), .pb_we_i(pb_we), .pb_half_i(pb_half), .pb_addr_i(pb_addr), .pb_rdata_d_o(pb_rdata_d), .pb_rdata_o(pb_rdata));

  // Backdoor. Words alternate between the banks of a pair.
  logic [31:0] img [16384];
  logic        poke = 0;
  for (genvar b = 0; b < 16; b++) begin : g_bd
    always @(posedge poke) for (int w = 0; w < 1024; w++) u_dmem.u_banks.g_bank[b].u_macro.mem[w] = img[2048*(b/2) + 2*w + b%2];
  end
  logic [31:0] got [16384];
  logic        peek = 0;
  for (genvar b = 0; b < 16; b++) begin : g_pk
    always @(posedge peek) for (int w = 0; w < 1024; w++) got[2048*(b/2) + 2*w + b%2] = u_dmem.u_banks.g_bank[b].u_macro.mem[w];
  end

  // ---- Reference: TFLite's rounding, written the way gemmlowp defines it ----
  function automatic int rb(int a);   // signed byte
    logic signed [7:0] v;
    v = img[a >> 2][8*(a & 3) +: 8];
    return int'(v);
  endfunction
  function automatic void wb(int a, int v);
    img[a >> 2][8*(a & 3) +: 8] = v[7:0];
  endfunction
  function automatic int srdhm(int a, int b);
    longint ab, v;
    ab = longint'(a) * longint'(b);
    v = ab + (ab >= 0 ? 64'sd1073741824 : -64'sd1073741823);
    return int'(v / 64'sd2147483648);   // truncates toward zero
  endfunction
  function automatic int rdbypot(int x, int e);
    int mask, rem, thr;
    mask = int'((64'd1 << e) - 1);
    rem = x & mask;
    thr = (mask >> 1) + (x < 0 ? 1 : 0);
    return (x >>> e) + (rem > thr ? 1 : 0);
  endfunction
  function automatic int requant(int x, int m, int e, bit single, int zp);
    int q;
    if (single) q = int'((longint'(x) * longint'(m) + (64'sd1 <<< (30 + e))) >>> (31 + e));
    else        q = rdbypot(srdhm(x, m), e);
    q += zp;
    return q < -128 ? -128 : q > 127 ? 127 : q;
  endfunction

  int unsigned seed;
  function automatic int rnd(int lo, int hi);   // inclusive
    return lo + int'($urandom_range(32'(hi - lo), 0));
  endfunction

  int brk;                               // next free byte
  function automatic int alloc(int bytes);
    int a;
    a = brk + 8*rnd(0, 3);
    brk = (a + bytes + 7) & ~7;
    return a;
  endfunction
  function automatic int pick_mul();
    return rnd(0, 9) == 0 ? (rnd(0, 1) == 1 ? 32'h7FFFFFFF : 32'h40000000)
                          : int'(32'h40000000 | ($urandom & 32'h3FFFFFFF));
  endfunction

  bit big;                               // at most one such operation per test
  int errors = 0, nroll = 0, nops = 0, ntie = 0, nsw = 0, nps [4] = '{default: 0}, prev_out, prev_len;
  int prev_ps, prev_pskey;               // sums saved by the operation before, and their shape
  logic        fresh [16384];            // sums that no operation saved: the memory starts with them
  logic [31:0] any [16384];              // bits that may be anything: saved sums of rows without a pixel

  // Write one random operation: its descriptor at d, data, and, on the model's
  // image, its result (the image before that is what goes into the memory, so
  // results are collected and applied afterwards).
  int res_a [$], res_v [$];
  task automatic make_op(int d, bit last);
    bit dw, single, rew, pad;
    int k, ncg, oc, npx, yzp, in, st, pr, out, opitch, ipitch, irow, w, h, nx, ny, kw, kh, sz, p, e, m, b, acc, q, sp, orow, ps, sa;
    bit psl, pss, sw; int pp;
    psl = 0; pss = 0; ps = 0; sw = 0;
    dw = rnd(0, 1) == 1; single = rnd(0, 3) == 0; rew = 0; pad = 0;
    yzp = rnd(0, 2) == 0 ? -128 : rnd(-128, 127);
    ncg = rnd(1, dw ? 3 : 5); oc = 8*ncg;
    ipitch = 0; irow = 0; w = 1; h = 1; nx = 1; ny = 1; kw = 1; kh = 1;
    if (!dw) begin
      k = 2*rnd(1, 8); npx = rnd(1, 20);
      if (rnd(0, 5) == 0 && !big) begin      // large enough for "roll"
        big = 1; ncg = rnd(8, 10); oc = 8*ncg; npx = rnd(64, 81); nroll++;
        if (rnd(0, 1) == 1) k = 2*rnd(1, 3);   // short rows: the next inputs arrive only just in time
      end
      in = (prev_len >= npx*k*4 && rnd(0, 1) == 1) ? prev_out : alloc(npx*k*4);
    end else begin
      if (rnd(0, 3) == 0) begin        // pooling-like: whole map, constant weights
        w = rnd(1, 6); h = rnd(1, 26); kw = w; kh = h; k = 16; rew = 1;
        if (w*h < 2) h = 2;
        kh = h;
      end else begin
        pad = rnd(0, 1) == 1;
        kw = pad ? 3 : rnd(1, 4); kh = pad ? 3 : rnd(kw == 1 ? 2 : 1, 4);
        w = rnd(pad ? 2 : kw, 8); h = rnd(pad ? 2 : kh, 12);
        nx = pad ? w : w - kw + 1; ny = pad ? h : h - kh + 1;
        k = kw*kh; rew = rnd(0, 3) == 0;
      end
      npx = nx*ny;
      ipitch = oc + 8*rnd(0, 2); irow = w*ipitch + 8*rnd(0, 2);
      in = (prev_len >= h*irow && rnd(0, 1) == 1) ? prev_out : alloc(h*irow);
    end
    // Saved sums: load, save, both (often what the operation before saved).
    if (!dw && k >= 4 && brk < 30000 && (rnd(0, 1) == 1 || (prev_pskey >= 0 && rnd(0, 3) != 0))) begin
      if (prev_pskey >= 0 && rnd(0, 3) != 0) begin
        psl = 1; pss = rnd(0, 1) == 1; ps = prev_ps;
        npx = prev_pskey / 1000; ncg = prev_pskey % 1000; oc = 8*ncg;
        in = alloc(npx*k*4);
      end else begin
        {psl, pss} = 2'(rnd(1, 3));
        ps = alloc((npx + 7)/8*24*oc);
        if (psl) for (int i = 0; i < (npx + 7)/8*6*oc; i++) fresh[ps/4 + i] = 1;
      end
    end
    pp = 4*k;
    if (!dw && rnd(0, 1) == 1) begin
      pp = rnd(0, 1) == 1 ? 4*k + 8*rnd(1, 3) : 8*rnd(0, k/2);
      in = alloc(npx*(pp > 4*k ? pp : 4*k));
    end
    if (!dw && !psl && !pss) sw = rnd(0, 2) == 0;     // swapped: only the order of the work differs
    if (sw) nsw++;
    nps[{pss, psl}]++;
    prev_pskey = pss ? npx*1000 + ncg : -1; prev_ps = ps;
    opitch = oc + 8*rnd(0, 2);
    st = alloc(dw ? (rew ? 1 : ncg)*k*8 : oc*k*4);
    pr = alloc(dw && rew ? 64 : oc*8);
    orow = nx*opitch + 8*rnd(0, 2);     // depthwise: output rows may have gaps
    out = alloc(dw ? ny*orow : npx*opitch);
    img[d/4]   = {5'($urandom), dw ? 1'($urandom) : sw, pss, psl, 8'(yzp), 8'(ncg - 1), 4'(k - 1), rew, last, single, dw};
    img[d/4+1] = {16'($urandom), 16'(in)};      // upper halves are ignored
    img[d/4+2] = {16'($urandom), 16'(st)};
    img[d/4+3] = {16'($urandom), 16'(out)};
    img[d/4+4] = {16'(irow), 16'(dw ? ipitch : ps)};
    img[d/4+5] = {16'(opitch), dw ? 16'(orow) : 16'(npx)};
    img[d/4+6] = dw ? {8'(ny - 1), 8'(nx - 1), 8'(h - 1), 8'(w - 1)} : {16'($urandom), 16'(pp - 4*k)};
    img[d/4+7] = {pad, 7'(kh - 1), 8'(kw - 1), 16'(pr)};
    // Parameters (weights are the image's random bytes already).
    for (int s = 0; s < (dw ? (rew ? 1 : ncg)*8 : oc); s++) begin
      sp = pr + s*8;
      sz = rnd(0, 5) == 0 ? rnd(0, 15) : rnd(4, 10);
      b = rnd(0, 7) == 0 ? rnd(-2000000, 2000000) : rnd(-60000, 60000);
      if (dw) b -= 128*64*rnd(0, 2);
      img[sp/4] = {4'b0, 4'(sz), 24'(b)};
      img[sp/4+1] = pick_mul();
    end
    if (dw && rew && k == 16) begin        // one weight for all positions
      e = rnd(-128, 127);
      for (int t = 0; t < 32; t++) img[st/4 + t] = {4{8'(e)}};
    end
    // Model.
    for (p = 0; p < npx; p++) for (int c = 0; c < oc; c++) begin
      if (!dw) begin
        sp = st + c*k*4;
        acc = 0;
        for (int i = 0; i < 4*k; i++) acc += rb(in + p*pp + i) * rb(sp + i);
      end else begin
        sp = st + (rew ? 0 : c/8)*k*8;
        acc = 0;
        for (int y = 0; y < kh; y++) for (int x = 0; x < kw; x++) begin
          automatic int iy = p/nx + y - int'(pad), ix = p%nx + x - int'(pad);
          if (iy >= 0 && iy < h && ix >= 0 && ix < w)
            acc += (rb(in + iy*irow + ix*ipitch + c) + 128) * rb(sp + 8*((y*kw + x) % 16) + c%8);
        end
      end
      sp = pr + (dw && rew ? c%8 : c)*8;
      b = int'(signed'(img[sp/4][23:0])); e = int'(img[sp/4][27:24]); m = int'(img[sp/4+1]);
      sa = ps + (p/8)*24*oc + 24*c + 3*(p%8);
      if (psl) acc += int'(signed'({8'(rb(sa + 2)), 8'(rb(sa + 1)), 8'(rb(sa))}));
      else     acc += b;
      acc = int'(signed'(24'(acc)));
      if (pss) begin
        for (int i = 0; i < 3; i++) begin res_a.push_back(sa + i); res_v.push_back(acc >>> (8*i)); end
        if (p == npx - 1) for (int i = 3; i < 3*(8 - p%8); i++) for (int j = 0; j < oc; j++)
          any[(sa + i - 24*(c - j)) >> 2][8*((sa + i) & 3) +: 8] = 8'hFF;
        continue;
      end
      q = requant(acc, m, e, single, yzp);
      if (!single && e != 0 && (srdhm(acc, m) & ((1 << e) - 1)) == (1 << (e-1))) ntie++;
      res_a.push_back(dw ? out + (p/nx)*orow + (p%nx)*opitch + c : out + p*opitch + c); res_v.push_back(q);
    end
    prev_out = out; prev_len = dw ? ny*orow : pss ? 0 : npx*opitch;
    nops++;
  endtask

  // ---- The random core ----
  localparam int CORE_LO = 'hF000, CORE_WORDS = 256;
  logic [31:0] cshadow [CORE_WORDS];
  int   rate;                            // % of cycles with an access
  logic chk1 = 0, chk2 = 0;
  logic [31:0] exp1, exp2;
  int   cload = 0;
  logic traffic = 0;
  task automatic core_cycle();
    automatic int w = rnd(0, CORE_WORDS - 1);
    // Bursts, so that the accelerator sees long stretches without the port.
    if (traffic && (rnd(0, 99) < rate)) begin
      addr = CORE_LO + 4*w; size = 2'b10;
      if (rnd(0, 1) == 1) begin re = 1; we = 0; end
      else begin re = 0; we = 1; wdata = $urandom; end
    end else begin re = 0; we = 0; addr = $urandom; wdata = $urandom; end
  endtask
  always @(posedge clk) begin
    chk1 <= re; exp1 <= cshadow[(addr - CORE_LO)/4 % CORE_WORDS];
    chk2 <= chk1; exp2 <= exp1;
    if (chk2) begin
      cload++;
      if (rdata !== exp2) begin errors++; $display("FAIL core load: %h, want %h", rdata, exp2); end
    end
    if (we && size == 2'b10 && addr >= CORE_LO && addr < CORE_LO + 4*CORE_WORDS)
      cshadow[(addr - CORE_LO)/4] <= wdata;
  end

  initial begin
    int nd, d, cyc, burst;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    void'($urandom(seed));
    repeat (3) @(posedge clk);
    #1 rst_n = 1;
    for (int t = 0; t < NTESTS && errors < 10; t++) begin
      logic [31:0] start_img [16384], orig [16384];
      for (int i = 0; i < 16384; i++) img[i] = $urandom;
      for (int i = 0; i < 16384; i++) begin any[i] = 0; fresh[i] = 0; end
      prev_pskey = -1;
      brk = 256; prev_len = 0; big = 0; nd = rnd(1, 4); d = 8*rnd(0, 8);
      start_img = img; orig = img;
      res_a.delete(); res_v.delete();
      // Build ops one at a time; results go into the model image as they are
      // made, while start_img gets everything except the results.
      for (int o = 0; o < nd; o++) begin
        make_op(d + 32*o, o == nd - 1);
        // make_op wrote only descriptor and parameters; mirror those.
        for (int i = 0; i < 16384; i++) start_img[i] = img[i];
        for (int i = 0; i < res_a.size(); i++) wb(res_a[i], res_v[i]);
        // The memory starts with garbage where results belong.
        for (int i = 0; i < res_a.size(); i++)
          start_img[res_a[i] >> 2][8*(res_a[i] & 3) +: 8] =
              fresh[res_a[i] >> 2] ? orig[res_a[i] >> 2][8*(res_a[i] & 3) +: 8] : 8'($urandom);
      end
      for (int i = 0; i < CORE_WORDS; i++) begin
        start_img[CORE_LO/4 + i] = $urandom; cshadow[i] = start_img[CORE_LO/4 + i];
      end
      begin
        automatic logic [31:0] model [16384];
        model = img;
        img = start_img;
        #1 poke = 1; #1 poke = 0;
        // Doorbell.
        @(posedge clk); #1;
        addr = 32'h0008_FFBC; wdata = {16'hACCE, 16'(d)}; we = 1; re = 0; size = 2'b10;
        @(posedge clk); #1;
        we = 0;
        traffic = 1; cyc = 0;
        rate = (t % 4 == 0) ? 0 : (t % 4 == 1) ? 100 : rnd(5, 95);
        burst = 0;
        do begin
          // rate 100 would starve it: alternate long bursts and gaps.
          if (t % 4 == 1) begin
            if (burst == 0) begin burst = rnd(1, 40); traffic = !traffic; end
            burst--;
          end
          core_cycle();
          @(posedge clk); #1;
          cyc++;
        end while (u_port.u_accel.busy_o && cyc < 400000);
        traffic = 0; re = 0; we = 0;
        repeat (4) @(posedge clk);
        if (cyc >= 400000) begin errors++; $display("FAIL test %0d: no completion", t); end
        #1 peek = 1; #1 peek = 0;
        model[16'hFFBC/4] = 32'b0;
        for (int i = 0; i < CORE_WORDS; i++) model[CORE_LO/4 + i] = cshadow[i];
        for (int i = 0; i < 16384; i++)
          if ((got[i] & ~any[i]) !== (model[i] & ~any[i])) begin
            errors++;
            if (errors < 12) $display("FAIL test %0d word %h: %h, want %h", t, 4*i, got[i], model[i]);
          end
      end
      if (brk > CORE_LO) begin errors++; $display("TB: test %0d used too much memory", t); end
    end
    $display("%0d operations (%0d roll), %0d core loads checked, %0d rounding ties", nops, nroll, cload, ntie);
    $display("%0d swapped; saved sums: %0d loads, %0d saves, %0d both", nsw, nps[1], nps[2], nps[3]);
    if (errors == 0) $display("ALL TESTS PASSED"); else $display("%0d ERROR(S)", errors);
    $finish;
  end
endmodule
