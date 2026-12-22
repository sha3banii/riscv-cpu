`timescale 1ns / 1ps

// Pipeline-target instruction memory: registered read, same transition
// dmem.sv already made (see its own header) -- addr_i presented THIS
// cycle, instr_o valid the NEXT cycle, matching real BRAM/SRAM timing.
// Separate module from imem.sv (not a parameter on it) so core.sv's
// existing single-cycle design and every testbench that relies on its
// combinational read keeps working completely unchanged; only
// core_pipelined.sv uses this one. Read-only (no write path needed --
// imem is never written at runtime in this design, now or in the
// single-cycle core).
module imem_pipelined #(
    parameter int DEPTH_WORDS = 256,
    parameter     INIT_FILE   = "progs/basic_test.hex",
    // 1: rs_hz_o comes from its own dedicated register (a keep_reg copy
    // of instr_o[24:15]), so the core's load-use hazard compare isn't
    // behind the buffer tree that instr_o's rs fields need for the
    // regfile read mux (ASIC). 0: rs_hz_o is just instr_o[24:15] --
    // on FPGA the instruction register lives inside the BRAM, which has
    // no second copy to give.
    parameter bit DUP_RS      = 1'b0,
    // 1 (FPGA, stage 3v): use the BRAM's output register. The array is
    // read one cycle EARLY, from addr_next_i -- the value addr_i will
    // hold next cycle -- into the BRAM's internal read latch, and the
    // output register then delivers it exactly when instr_o did before:
    // lat(t) = mem[addr_next(t-1)] = mem[addr(t)], so instr_o <= lat is
    // instr_o <= mem[addr] as always, hold included. What changes is
    // timing: instr_o now comes off the output register (~0.9ns clock-
    // to-out on Artix-7 -1) instead of the array (~2.45ns), at the cost
    // of addr_next_i having to meet the BRAM's address setup.
    parameter bit REG_OUT     = 1'b0,
    // 1 (ASIC with a loadable instruction memory): NBANKS 2KB SRAM macros
    // (sram_banks), read from addr_next_i like REG_OUT -- the macros
    // capture the address at the edge the PC takes it -- and registered
    // raw at the next edge, so instr_o has REG_OUT's cycle timing exactly.
    // The bank multiplexer sits after the registers (the macro's data
    // arrives too late in the cycle for any logic in front of them), and
    // predecode after the multiplexer. The program comes from the loader
    // (ld_*) or, in simulation, INIT_FILE.
    parameter bit USE_SRAM    = 1'b0,
    parameter int NBANKS      = 16,
    localparam int SAW        = 9 + ((NBANKS > 1) ? $clog2(NBANKS) : 0)
) (
    input  logic        clk_i,
    // When held, instr_o keeps its current value instead of re-latching
    // mem[addr_i] -- needed because a data-hazard stall freezes the PC
    // (so the SAME address keeps getting presented), but a frozen PC
    // alone doesn't stop THIS register from re-capturing whatever that
    // address holds every cycle regardless; without hold_i, the
    // instruction already fetched into IF the cycle a stall is first
    // detected overwrites the stalled instruction sitting in ID one
    // cycle later. core_pipelined.sv drives this from its own
    // stall_data_hazard.
    input  logic        hold_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0] addr_i,
    input  logic [31:0] addr_next_i,   // REG_OUT only: next cycle's addr_i
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0] instr_o,
    output logic [9:0]  rs_hz_o,   // {rs2, rs1} of instr_o, same timing
    // Fetch-redirect predecode of instr_o, same timing (stage 3s):
    // {any of the three, ret, jal} -- the third, a predicted-taken
    // branch, is what's left when "any" holds without ret or jal. See
    // predecode.
    output logic [2:0]  pd_o,
    // USE_SRAM: the loader (core held in reset): word writes, and reads
    // (ld_re_i; the word appears on instr_o two edges later).
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic           ld_en_i,
    input  logic           ld_we_i,
    input  logic           ld_re_i,
    input  logic [SAW-1:0] ld_addr_i,   // word address
    input  logic [31:0]    ld_data_i
    /* verilator lint_on UNUSEDSIGNAL */
);

  // The ID stage's speculative-redirect conditions, exactly as
  // decoder.sv + core_pipelined.sv define them: JAL; a valid branch
  // (funct3 not 010/011) whose B-immediate is negative (static
  // backward-taken prediction, imm sign = instr[31]); and a RAS-
  // predictable return, JALR (funct3 000) with rd=x0, rs1=x1, imm=0.
  function automatic logic [2:0] predecode(input logic [31:0] w);
    logic jal, br_taken, ret;
    jal      = w[6:0] == 7'b1101111;
    br_taken = w[6:0] == 7'b1100011 && w[14:13] != 2'b01 && w[31];
    ret      = w[6:0] == 7'b1100111 && w[14:12] == 3'b000 && w[11:7] == 5'd0 &&
               w[19:15] == 5'd1 && w[31:20] == 12'd0;
    predecode = {jal || br_taken || ret, ret, jal};
  endfunction

  localparam int ADDR_BITS = $clog2(DEPTH_WORDS);

  // ram_style="block": hints (Yosys) / forces (Vivado) BRAM mapping
  // for this array instead of discrete flip-flops+LUT-mux logic.
  // Trying this because a registered read alone wasn't sufficient --
  // "Number of memories: 0" in the synth log either way, same dual-
  // sided dead-code-elimination/LUT-mux-explosion problem core.sv's
  // own imem.sv had -- see docs/design-notes.md's 2026-10-17 entries.
  (* ram_style = "block" *)
  /* verilator lint_off UNUSEDSIGNAL */   // unused with USE_SRAM
  logic [31:0] mem [0:DEPTH_WORDS-1];
  /* verilator lint_on UNUSEDSIGNAL */

  initial begin
    if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
  end

  // With DUP_RS (the ASIC build), the instruction register is itself a
  // keep_hierarchy boundary (stage 3q). The ASIC's imem is a ROM holding
  // one fixed program; through a plain register, synthesis propagated
  // that program's constants into the core and deleted everything it
  // never uses -- 15 of the 31 registers in the 2026-10-27 netlists, plus
  // unused decode. Behind the boundary the core is synthesized complete,
  // as a real chip with a writable instruction memory needs. On FPGA the
  // register stays a plain always_ff so Vivado keeps it inside the BRAM.
  /* verilator lint_off UNUSEDSIGNAL */
  logic [NBANKS*32-1:0] sram_raw;     // USE_SRAM: the banks' raw registers
  logic [NBANKS-1:0]    sram_sel_d;   // and their select's next state
  /* verilator lint_on UNUSEDSIGNAL */
  if (USE_SRAM) begin : g_instr_sram
    sram_banks #(.NBANKS(NBANKS), .INIT_FILE(INIT_FILE)) u_banks (
        .clk_a    (clk_i),
        .en_a     (ld_en_i ? (ld_we_i || ld_re_i) : 1'b1),
        .we_a     (ld_en_i && ld_we_i),
        .wmask_a  (4'b1111),
        .addr_a   (ld_en_i ? ld_addr_i : addr_next_i[SAW+1:2]),
        .din_a    (ld_data_i),
        .hold_a   (hold_i),
        .rdata_a_o(instr_o),
        .raw_a_o  (sram_raw),
        .sel_d_a_o(sram_sel_d)
    );
  end else if (DUP_RS) begin : g_instr_keep
    assign sram_raw   = '0;
    assign sram_sel_d = '0;
    logic [31:0] rdata_instr;
    assign rdata_instr = mem[addr_i[ADDR_BITS+1:2]];
    keep_reg #(.W(32), .COPY(2)) u_instr (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(rdata_instr), .q_o(instr_o)
    );
  end else if (REG_OUT) begin : g_instr_reg_out
    assign sram_raw   = '0;
    assign sram_sel_d = '0;
    logic [31:0] rd_lat;
    always_ff @(posedge clk_i) begin
      rd_lat <= mem[addr_next_i[ADDR_BITS+1:2]];
    end
    always_ff @(posedge clk_i) begin
      if (!hold_i) instr_o <= rd_lat;
    end
  end else begin : g_instr_plain
    assign sram_raw   = '0;
    assign sram_sel_d = '0;
    always_ff @(posedge clk_i) begin
      if (!hold_i) instr_o <= mem[addr_i[ADDR_BITS+1:2]];
    end
  end

  // The copy reads the same address through a second read port; for
  // the ASIC's constant ROM both ports share one decode, since they are
  // the same logic.
  if (USE_SRAM) begin : g_rs_sram
    // The macros' data arrives too late in the cycle to predecode before
    // the raw registers (as g_rs_dup does), so predecode every bank's raw
    // word and select the bank after it, in parallel with the instruction
    // multiplexer instead of behind it: predecode was on the fetch loop's
    // worst path (runs/fl1, 2026-12-21). The hazard compare and the
    // predecode each get their own select registers.
    logic [NBANKS-1:0] sel_rs, sel_pd;
    keep_reg #(.W(NBANKS), .COPY(28)) u_sel_rs (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(sram_sel_d), .q_o(sel_rs)
    );
    keep_reg #(.W(NBANKS), .COPY(29)) u_sel_pd (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(sram_sel_d), .q_o(sel_pd)
    );
    // The only predictable `ret` is one fixed word, 0x00008067 (see
    // predecode), so match it a byte at a time in parallel: as part of
    // predecode it was a 2.1ns chain of or4 cells (runs/fl2).
    logic [NBANKS-1:0] ret_b, jb_b, jal_b;
    for (genvar b = 0; b < NBANKS; b++) begin : g_pd_bank
      logic [31:0] w;
      logic [3:0]  hit;
      assign w = sram_raw[32*b +: 32];
      keep_match #(.VAL(8'h67)) u_m0 (.d_i(w[7:0]),   .hit_o(hit[0]));
      keep_match #(.VAL(8'h80)) u_m1 (.d_i(w[15:8]),  .hit_o(hit[1]));
      keep_match #(.VAL(8'h00)) u_m2 (.d_i(w[23:16]), .hit_o(hit[2]));
      keep_match #(.VAL(8'h00)) u_m3 (.d_i(w[31:24]), .hit_o(hit[3]));
      assign ret_b[b] = &hit;
      assign jal_b[b] = w[6:0] == 7'b1101111;
      assign jb_b[b]  = jal_b[b] || (w[6:0] == 7'b1100011 && w[14:13] != 2'b01 && w[31]);
`ifndef SYNTHESIS
      always_ff @(posedge clk_i)
        if (sel_pd[b] && {jb_b[b] || ret_b[b], ret_b[b], jal_b[b]} != predecode(w))
          $error("imem_pipelined: SRAM predecode differs from predecode() on %h", w);
`endif
    end
    always_comb begin
      rs_hz_o = 10'b0;
      pd_o    = 3'b0;
      for (int b = 0; b < NBANKS; b++) begin
        rs_hz_o = rs_hz_o | ({10{sel_rs[b]}} & sram_raw[32*b + 15 +: 10]);
        pd_o    = pd_o    | ({3{sel_pd[b]}}  & {jb_b[b] || ret_b[b], ret_b[b], jal_b[b]});
      end
    end
  end else if (DUP_RS) begin : g_rs_dup
    logic [31:0] rdata_dup;
    assign rdata_dup = mem[addr_i[ADDR_BITS+1:2]];
    keep_reg #(.W(10), .COPY(0)) u_rs_hz (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(rdata_dup[24:15]), .q_o(rs_hz_o)
    );
    // Predecoded from the same read, before the register (stage 3s), so
    // pc_next's selects start from flops instead of an opcode/12-bit-
    // zero decode tree on the instruction register (the complete core's
    // worst path, 2026-10-29).
    keep_reg #(.W(3), .COPY(3)) u_pd (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(predecode(rdata_dup)), .q_o(pd_o)
    );
  end else begin : g_rs_shared
    assign rs_hz_o  = instr_o[24:15];
    if (REG_OUT) begin : g_pd_reg
      // FPGA, REG_OUT (2026-11-07): predecode into fabric flops from the
      // BRAM's second read port at the same early address, so pc_d's
      // selects start from flops here too (combinationally from instr_o
      // they were three LUT levels on the FPGA's pc_d -> BRAM-address
      // path). The second port has no output register, so its data has
      // the whole cycle to get through predecode. pd_lat(t) holds
      // mem[addr(t)], exactly what instr_o loads at the same edge, and
      // the flop shares instr_o's hold.
      logic [31:0] pd_lat;
      always_ff @(posedge clk_i) begin
        pd_lat <= mem[addr_next_i[ADDR_BITS+1:2]];
      end
      always_ff @(posedge clk_i) begin
        if (!hold_i) pd_o <= predecode(pd_lat);
      end
    end else begin : g_pd_comb
      assign pd_o = predecode(instr_o);
    end
  end

endmodule
