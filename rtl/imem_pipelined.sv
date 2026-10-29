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
    // 1 (with DUP_RS): rs1_oh_o/rs2_oh_o come from their own pre-decoded
    // register. 0: decoded combinationally from instr_o.
    parameter bit OH_RS       = 1'b0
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
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0] instr_o,
    output logic [9:0]  rs_hz_o,   // {rs2, rs1} of instr_o, same timing
    output logic [31:0] rs1_oh_o,  // one-hot of instr_o[19:15], same timing
    output logic [31:0] rs2_oh_o   // one-hot of instr_o[24:20], same timing
);

  localparam int ADDR_BITS = $clog2(DEPTH_WORDS);

  // ram_style="block": hints (Yosys) / forces (Vivado) BRAM mapping
  // for this array instead of discrete flip-flops+LUT-mux logic.
  // Trying this because a registered read alone wasn't sufficient --
  // "Number of memories: 0" in the synth log either way, same dual-
  // sided dead-code-elimination/LUT-mux-explosion problem core.sv's
  // own imem.sv had -- see docs/design-notes.md's 2026-10-17 entries.
  (* ram_style = "block" *)
  logic [31:0] mem [0:DEPTH_WORDS-1];

  initial begin
    $readmemh(INIT_FILE, mem);
  end

  // With DUP_RS (the ASIC build), the instruction register is itself a
  // keep_hierarchy boundary (stage 3q). The ASIC's imem is a ROM holding
  // one fixed program; through a plain register, synthesis propagated
  // that program's constants into the core and deleted everything it
  // never uses -- 15 of the 31 registers in the 2026-10-27 netlists, plus
  // unused decode. Behind the boundary the core is synthesized complete,
  // as a real chip with a writable instruction memory needs. On FPGA the
  // register stays a plain always_ff so Vivado keeps it inside the BRAM.
  if (DUP_RS) begin : g_instr_keep
    logic [31:0] rdata_instr;
    assign rdata_instr = mem[addr_i[ADDR_BITS+1:2]];
    keep_reg #(.W(32), .COPY(2)) u_instr (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(rdata_instr), .q_o(instr_o)
    );
  end else begin : g_instr_plain
    always_ff @(posedge clk_i) begin
      if (!hold_i) instr_o <= mem[addr_i[ADDR_BITS+1:2]];
    end
  end

  // The copy reads the same address through a second read port; for
  // the ASIC's constant ROM both ports share one decode, since they are
  // the same logic.
  if (DUP_RS) begin : g_rs_dup
    logic [31:0] rdata_dup;
    assign rdata_dup = mem[addr_i[ADDR_BITS+1:2]];
    logic [21:0] unused_dup;
    assign unused_dup = {rdata_dup[31:25], rdata_dup[14:0]};
    keep_reg #(.W(10), .COPY(0)) u_rs_hz (
        .clk_i(clk_i), .en_i(!hold_i), .d_i(rdata_dup[24:15]), .q_o(rs_hz_o)
    );
    if (OH_RS) begin : g_rs_oh
      // Register addresses pre-decoded one-hot before the register, for
      // regfile_oh.sv's flat read (stage 3q). The decode sits on the ROM
      // read path, which has the whole fetch cycle.
      keep_reg #(.W(64), .COPY(1)) u_rs_oh (
          .clk_i(clk_i), .en_i(!hold_i),
          .d_i({32'b1 << rdata_dup[24:20], 32'b1 << rdata_dup[19:15]}),
          .q_o({rs2_oh_o, rs1_oh_o})
      );
    end else begin : g_rs_oh_comb
      assign rs1_oh_o = 32'b1 << instr_o[19:15];
      assign rs2_oh_o = 32'b1 << instr_o[24:20];
    end
  end else begin : g_rs_shared
    assign rs_hz_o  = instr_o[24:15];
    assign rs1_oh_o = 32'b1 << instr_o[19:15];
    assign rs2_oh_o = 32'b1 << instr_o[24:20];
  end

endmodule
