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
    // 1 (ASIC with a loadable instruction memory): NBANKS 4KB SRAM macros
    // (sram_banks), read from addr_next_i like REG_OUT -- the macros
    // capture the address at the edge the PC takes it -- with the bank
    // multiplexer and predecode in front of the instruction register, so
    // instr_o has REG_OUT's cycle timing exactly. The program comes from
    // the loader (ld_*) or, in simulation, INIT_FILE.
    parameter bit USE_SRAM    = 1'b0,
    parameter int NBANKS      = 4,
    localparam int SAW        = 10 + ((NBANKS > 1) ? $clog2(NBANKS) : 0)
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
    input  logic        sleep_i,       // USE_SRAM: skip this cycle's read
    input  logic [31:0] addr_i,
    input  logic [31:0] addr_next_i,   // REG_OUT only: next cycle's addr_i
    /* verilator lint_on UNUSEDSIGNAL */
    // USE_SRAM: addr_next_i's bank, one-hot, in two parts, as the branch
    // predictor's hit comes last: hit && use ? bank_bp : bank_base.
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [NBANKS-1:0] bank_base_i,
    input  logic [NBANKS-1:0] bank_bp_i,
    input  logic              bank_use_i,
    input  logic              bank_hit_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0] instr_o,
    output logic [9:0]  rs_hz_o,   // {rs2, rs1} of instr_o, same timing
    // Fetch-redirect predecode of instr_o, same timing (stage 3s):
    // {a valid branch, either direction (cp_bpred),
    // any of the three, ret, jal} -- the third, a predicted-taken
    // branch, is what's left when "any" holds without ret or jal. See
    // predecode.
    output logic [3:0]  pd_o,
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
  function automatic logic [3:0] predecode(input logic [31:0] w);
    logic jal, br, br_taken, ret;
    jal      = w[6:0] == 7'b1101111;
    br       = w[6:0] == 7'b1100011 && w[14:13] != 2'b01;
    br_taken = br && w[31];
    ret      = w[6:0] == 7'b1100111 && w[14:12] == 3'b000 && w[11:7] == 5'd0 &&
               w[19:15] == 5'd1 && w[31:20] == 12'd0;
    predecode = {br, jal || br_taken || ret, ret, jal};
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
    if (INIT_FILE != "" && !USE_SRAM) $readmemh(INIT_FILE, mem);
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
  logic [31:0] sram_d;   // USE_SRAM: instr_o's next state
  /* verilator lint_on UNUSEDSIGNAL */
  if (USE_SRAM) begin : g_instr_sram
    logic [NBANKS-1:0] cs;
    for (genvar b = 0; b < NBANKS; b++) begin : g_cs
      logic base;
      assign base = ld_en_i ? (ld_we_i || ld_re_i) && (32'(ld_addr_i) >> 10) == 32'(b) : !sleep_i && bank_base_i[b];
      keep_sel u_sel (.hit_i(bank_hit_i), .use_i(bank_use_i && !ld_en_i), .a_i(bank_bp_i[b] && !sleep_i), .b_i(base), .y_o(cs[b]));
    end
`ifndef SYNTHESIS
    // The bank enabled is the address's own.
    logic [31:0] addr_ref;
    assign addr_ref = ld_en_i ? 32'(ld_addr_i) >> 10 : 32'(addr_next_i[SAW+1:2]) >> 10;
    always_ff @(posedge clk_i)
      if ((ld_en_i ? (ld_we_i || ld_re_i) : !sleep_i) && !$isunknown(addr_next_i))
        assert (cs == NBANKS'(1) << addr_ref) else $fatal(1, "imem bank select: %b, address %h", cs, addr_next_i);
      else if (!ld_en_i && sleep_i) assert (cs == '0) else $fatal(1, "imem bank select while asleep");
`endif
    sram_banks #(.NBANKS(NBANKS), .INIT_FILE(INIT_FILE), .COPY(2), .EXT_CS(1'b1)) u_banks (
        .half_i   (2'b0),
        .pair_ad_i('0),
        .pair_we_i('0),
        .b_cs_i   ('0),
        .b_we_i   (1'b0),
        /* verilator lint_off PINCONNECTEMPTY */
        .rdatab_d_o(),
        .rdatab_o (),
        /* verilator lint_on PINCONNECTEMPTY */
        .din_hi_i (32'b0),
        .clk_i    (clk_i),
        .cs_i     (cs),
        .en2_i    (1'b0),
        /* verilator lint_off PINCONNECTEMPTY */
        .rdata2_o (),
        /* verilator lint_on PINCONNECTEMPTY */
        .en_i     (ld_en_i ? (ld_we_i || ld_re_i) : !sleep_i),
        .we_i     (ld_en_i && ld_we_i),
        .wmask_i  (4'b1111),
        .addr_i   (ld_en_i ? ld_addr_i : addr_next_i[SAW+1:2]),
        .din_i    (ld_data_i),
        .hold_i   (hold_i),
        .rdata_d_o(sram_d),
        .rdata_o  (instr_o)
    );
  end else if (DUP_RS) begin : g_instr_keep
    assign sram_d = '0;
    logic [31:0] rdata_instr;
    assign rdata_instr = mem[addr_i[ADDR_BITS+1:2]];
    keep_reg #(.W(32), .COPY(2)) u_instr (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(rdata_instr), .q_o(instr_o)
    );
  end else if (REG_OUT) begin : g_instr_reg_out
    assign sram_d = '0;
    logic [31:0] rd_lat;
    always_ff @(posedge clk_i) begin
      rd_lat <= mem[addr_next_i[ADDR_BITS+1:2]];
    end
    always_ff @(posedge clk_i) begin
      if (!hold_i) instr_o <= rd_lat;
    end
  end else begin : g_instr_plain
    assign sram_d = '0;
    always_ff @(posedge clk_i) begin
      if (!hold_i) instr_o <= mem[addr_i[ADDR_BITS+1:2]];
    end
  end

  // The copy reads the same address through a second read port; for
  // the ASIC's constant ROM both ports share one decode, since they are
  // the same logic.
  if (USE_SRAM) begin : g_rs_sram
    // As g_rs_dup: from the same word, before the register.
    keep_reg #(.W(10), .COPY(0)) u_rs_hz (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(sram_d[24:15]), .q_o(rs_hz_o)
    );
    // predecode(), with `ret` -- the one fixed word 0x00008067 -- matched a
    // byte at a time in parallel: synthesis maps the 32-bit compare as a
    // chain of or4 cells, 5.6ns at SS behind the SRAM (runs/c1).
    logic [3:0] ret_b;
    logic       ret_d, jal_d, brv_d, br_d;
    keep_match #(.VAL(8'h67)) u_m0 (.d_i(sram_d[7:0]),   .hit_o(ret_b[0]));
    keep_match #(.VAL(8'h80)) u_m1 (.d_i(sram_d[15:8]),  .hit_o(ret_b[1]));
    keep_match #(.VAL(8'h00)) u_m2 (.d_i(sram_d[23:16]), .hit_o(ret_b[2]));
    keep_match #(.VAL(8'h00)) u_m3 (.d_i(sram_d[31:24]), .hit_o(ret_b[3]));
    assign ret_d = &ret_b;
    assign jal_d = sram_d[6:0] == 7'b1101111;
    assign brv_d = sram_d[6:0] == 7'b1100011 && sram_d[14:13] != 2'b01;
    assign br_d  = brv_d && sram_d[31];
    keep_reg #(.W(4), .COPY(3)) u_pd (
        .clk_i(clk_i), .en_i(!hold_i), .d_i({brv_d, jal_d || br_d || ret_d, ret_d, jal_d}), .q_o(pd_o)
    );
`ifndef SYNTHESIS
    always_ff @(posedge clk_i)
      if (!$isunknown(sram_d) && {brv_d, jal_d || br_d || ret_d, ret_d, jal_d} != predecode(sram_d))
        $error("imem_pipelined: SRAM predecode differs from predecode() on %h", sram_d);
`endif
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
    keep_reg #(.W(4), .COPY(3)) u_pd (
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
