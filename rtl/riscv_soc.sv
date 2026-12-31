`timescale 1ns / 1ps

// The chip's user design inside Caravel: the pipelined RV32IM core with
// 16KB instruction and 48KB data memory (64KB without ACCEL; other sizes: the parameters; 4KB SRAM macros), loaded and
// started by Caravel's management core over Wishbone.
//
// Clocks: the bus side runs on wb_clk_i (the management clock), the core
// and its memories on core_clk_i (Caravel's user_clock2). The two are
// unrelated: single bits cross through two-flop synchronizers, and every
// memory access from the bus goes through one toggle handshake into the
// core's clock domain (docs/caravel_soc.md).
// The core's clock stops while there is nothing to do: run = 0 or the halt word stored, no memory access
// from the bus pending, no reset. Only the synchronizers and the switch's control keep
// running (clk_free). Firmware sees no difference, except the power (docs/nn_accel.md).
//
// Wishbone map (offsets from 0x3000_0000):
//   0x0_0000  CTRL    rw  bit 0 run: 0 holds the core in reset (memory
//                         access allowed), 1 releases it.
//   0x0_0004  STATUS  r   bit 0 run, bit 1 done (halt word stored), bit 2
//                         fail (the halt word was 0xBAADC0DE), bit 3 misaligned
//                         (a load or store crossed a word boundary, which the
//                         core does not perform: its results are wrong). They
//                         stay set until the next run starts.
//   0x0_0008  CYCLES  r   core cycles from run to done, low word
//   0x0_000C  CYCLES  r   high word (read once done or stopped: the counter
//                         is then frozen, so no crossing hazard)
//   0x1_0000..0x1_3FFF  instruction memory (16KB; it repeats through 0x1_FFFF)
//   0x2_0000..0x2_FFFF  data memory (64KB; or 48KB, whose last 16KB
//                       appear a second time at 0x2_C000, see sram_banks.sv)
// Memory reads and writes are performed only while run = 0 (the firmware
// stops the core before reading results); otherwise writes are acked and
// ignored and reads return 0, as do unmapped reads.
module riscv_soc #(
    parameter bit ACCEL = 1'b0,  // the neural-network accelerator (docs/nn_accel.md)
    // Memory in 4KB banks: 1, 2 or 4 for programs; for data 16, or with ACCEL also 12.
    parameter int IMEM_BANKS = 4,
    parameter int DMEM_BANKS = ACCEL ? 12 : 16
) (
    // Wishbone slave (wb_clk_i)
    input  logic         wb_clk_i,
    input  logic         wb_rst_i,
    input  logic         wbs_stb_i,
    input  logic         wbs_cyc_i,
    input  logic         wbs_we_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [3:0]   wbs_sel_i,   // whole-word accesses only
    input  logic [31:0]  wbs_adr_i,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic [31:0]  wbs_dat_i,
    output logic         wbs_ack_o,
    output logic [31:0]  wbs_dat_o,
    // Core clock (Caravel user_clock2)
    input  logic         core_clk_i,
    // Debug: logic analyzer, and a done flag for a GPIO pad
    output logic [127:0] la_data_out,
    output logic         done_o
);

  // ======================= wb_clk_i domain ===========================
  logic valid;
  assign valid = wbs_cyc_i && wbs_stb_i && !wbs_ack_o;

  logic is_reg, is_imem, is_dmem;
  assign is_reg  = wbs_adr_i[17:16] == 2'b00;
  assign is_imem = wbs_adr_i[17:16] == 2'b01;
  assign is_dmem = wbs_adr_i[17:16] == 2'b10;

  logic run;                 // CTRL.run
  logic mis_w;
  logic done_w, fail_w;      // synchronized from the core domain
  // The core side has seen run, and cleared the last run's done and fail in the same cycle. A cycle later
  // than their synchronizers, so STATUS never shows the last run's flags after a start.
  logic started_w, started_q, flags_ok;
  always_ff @(posedge wb_clk_i) started_q <= started_w;
  assign flags_ok = !run || started_q;
  logic [63:0] cycles_c;     // core domain, frozen at done

  // Memory access handshake (toggle request / toggle acknowledge). The
  // request's fields are held stable from before the toggle until the
  // acknowledge returns; so is the read data on the way back.
  logic        ld_req_t, ld_ack_t_s, ld_busy;
  logic [16:0] ld_addr_q;
  logic        ld_imem_q, ld_rd_q;
  logic [31:0] ld_data_q, ld_rdata_q;

  always_ff @(posedge wb_clk_i) begin
    if (wb_rst_i) begin
      run       <= 1'b0;
      wbs_ack_o <= 1'b0;
      wbs_dat_o <= 32'b0;
      ld_req_t  <= 1'b0;
      ld_busy   <= 1'b0;
    end else begin
      wbs_ack_o <= 1'b0;
      if (ld_busy) begin
        if (ld_ack_t_s == ld_req_t) begin
          ld_busy   <= 1'b0;
          wbs_ack_o <= 1'b1;
          wbs_dat_o <= ld_rd_q ? ld_rdata_q : 32'b0;
        end
      end else if (valid) begin
        if ((is_imem || is_dmem) && !run) begin
          ld_req_t  <= !ld_req_t;
          ld_busy   <= 1'b1;
        end else begin
          wbs_ack_o <= 1'b1;
          wbs_dat_o <= 32'b0;
          if (is_reg) begin
            if (wbs_we_i) begin
              if (wbs_adr_i[4:2] == 3'd0) run <= wbs_dat_i[0];
            end else begin
              case (wbs_adr_i[4:2])
                3'd0:    wbs_dat_o <= {31'b0, run};
                3'd1:    wbs_dat_o <= {28'b0, mis_w && flags_ok, fail_w && flags_ok, done_w && flags_ok, run};
                3'd2:    wbs_dat_o <= cycles_c[31:0];
                3'd3:    wbs_dat_o <= cycles_c[63:32];
                default: wbs_dat_o <= 32'b0;
              endcase
            end
          end
        end
      end
    end
  end

  logic ld_take;
  assign ld_take = !ld_busy && valid && (is_imem || is_dmem) && !run;
  nn_regw #(.W(51)) u_ld (.clk_i(wb_clk_i), .en_i(ld_take),
      .d_i({wbs_dat_i, wbs_adr_i[16:0], is_imem, !wbs_we_i}), .q_o({ld_data_q, ld_addr_q, ld_imem_q, ld_rd_q}));

  // ======================= crossings =================================
  // Two flops per single-bit crossing: the first may go metastable, the
  // second samples a settled value.
  logic clk_free, clk_c;     // core_clk_i, and behind the clock switch
  assign clk_free = core_clk_i;
  logic run_c, ld_req_c, ld_ack_t, rst_c;
  logic done_c, fail_c, mis_c, run_d1;
  // The core domain's own reset: Caravel's wb_rst_i, synchronized. Without
  // it the handshake flops could power up mismatched and perform a
  // spurious access before the firmware does anything.
  sync2 u_s_rst  (.clk_i(clk_free), .d_i(wb_rst_i), .q_o(rst_c));
  sync2 u_s_run  (.clk_i(clk_free), .d_i(run),      .q_o(run_c));
  sync2 u_s_req  (.clk_i(clk_free), .d_i(ld_req_t), .q_o(ld_req_c));
  sync2 u_s_ack  (.clk_i(wb_clk_i),   .d_i(ld_ack_t), .q_o(ld_ack_t_s));
  sync2 u_s_strt (.clk_i(wb_clk_i),   .d_i(run_d1),   .q_o(started_w));
  sync2 u_s_done (.clk_i(wb_clk_i),   .d_i(done_c),   .q_o(done_w));
  sync2 u_s_fail (.clk_i(wb_clk_i),   .d_i(fail_c),   .q_o(fail_w));
  sync2 u_s_mis  (.clk_i(wb_clk_i),   .d_i(mis_c),    .q_o(mis_w));

  // ======================= clock switch ==============================
  // On from a cycle after a reason to run until 16 cycles after the last one: time for the core and
  // the accelerator to take their reset and for an access to finish. The enable comes straight from a flop.
  logic       clk_want, clk_on;
  logic [3:0] clk_tail;
  // After the halt word there is nothing left to do either, until run changes (run_d1: run as the core has seen it).
  assign clk_want = rst_c || (run_c && !done_c) || run_c != run_d1 || ld_req_c != ld_ack_t;
  always_ff @(posedge clk_free) begin
    clk_on   <= clk_want || clk_tail != 4'd0;
    clk_tail <= clk_want ? 4'd15 : clk_tail - 4'(clk_tail != 4'd0);
  end
  soc_clkgate u_clk (.clk_i(clk_free), .en_i(clk_on), .clk_o(clk_c));

  // ======================= core clock domain (clk_c) =================
  // Memory access while run_c = 0. The core leaves reset two cycles after
  // the loader lets go of the memories, so the instruction SRAM can read
  // address 0 before the first fetch (as after any reset).
  logic ld_en, core_rst_n, run_start;
  assign ld_en = !run_c;
  always_ff @(posedge clk_c) begin
    run_d1 <= run_c;
    core_rst_n <= run_c && run_d1;   // straight from a flop: it reaches every corner
  end
  assign run_start  = run_c && !run_d1;

  // A new request (its toggle differs from the last one seen) becomes a
  // one-cycle write (ld_we) or read (ld_re). A read's word is on the
  // memories' output two cycles later (ld_rd_wait), captured into
  // ld_rdata_q; then the acknowledge toggles.
  logic       ld_seen, ld_we, ld_re;
  logic [1:0] ld_rd_wait;
  logic [31:0] ld_rdata;
  always_ff @(posedge clk_c) begin
    if (rst_c) begin
      ld_seen    <= 1'b0;
      ld_we      <= 1'b0;
      ld_re      <= 1'b0;
      ld_rd_wait <= 2'd0;
      ld_ack_t   <= 1'b0;
    end else begin
      ld_we <= 1'b0;
      ld_re <= 1'b0;
      if (ld_req_c != ld_seen) begin
        ld_seen <= ld_req_c;
        ld_we   <= ld_en && !ld_rd_q;
        ld_re   <= ld_en && ld_rd_q;
      end
      if (ld_re) ld_rd_wait <= 2'd2;
      else if (ld_rd_wait != 2'd0) ld_rd_wait <= ld_rd_wait - 2'd1;
      // Acknowledge once the access is complete (a read: its data captured).
      if (ld_ack_t != ld_seen && ld_req_c == ld_seen && !ld_re && ld_rd_wait == 2'd0)
        ld_ack_t <= ld_seen;
    end
  end

  nn_reg #(.W(32)) u_rdata (.clk_i(clk_c), .en_i(ld_rd_wait == 2'd1), .d_i(ld_rdata), .q_o(ld_rdata_q));

  // Done/fail: the core's halt flags, held until the next run starts (the
  // core's own clear when the firmware stops it to read results).
  logic halt, halt_fail, misalign;
  always_ff @(posedge clk_c) begin
    if (rst_c || run_start) begin
      done_c <= 1'b0;
      fail_c <= 1'b0;
      mis_c  <= 1'b0;
    end else begin
      if (halt)      done_c <= 1'b1;
      if (halt_fail) fail_c <= 1'b1;
      if (misalign)  mis_c  <= 1'b1;
    end
  end

  // Enabled a cycle late at both ends: the reset release is slow to arrive.
  logic count_q;
  always_ff @(posedge clk_c) count_q <= core_rst_n && !done_c && !rst_c;
  cycle_counter #(.W(8), .N(8)) u_cycles (
      .clk_i  (clk_c),
      .clear_i(rst_c || run_start),
      .en_i   (count_q),
      .q_o    (cycles_c)
  );

  logic        retired;
  logic [31:0] pc;
  core_pipelined #(
      .INIT_FILE    (""),
      .LOAD_FMT_WB  (1'b1),
      .USE_SRAM_IMEM(1'b1),
      .USE_SRAM_DMEM(1),
      .IMEM_BANKS   (IMEM_BANKS),
      .DMEM_BANKS   (DMEM_BANKS),
      .ACCEL        (ACCEL)
  ) u_core (
      .clk_i      (clk_c),
      .rst_ni     (core_rst_n),
      .retired_o  (retired),
      .pc_o       (pc),
      .ld_en_i    (ld_en),
      .ld_imem_i  (ld_imem_q),
      .ld_we_i    (ld_we),
      .ld_re_i    (ld_re),
      .ld_addr_i  ({15'b0, ld_addr_q}),
      .ld_data_i  (ld_data_q),
      .ld_rdata_o (ld_rdata),
      .halt_o     (halt),
      .halt_fail_o(halt_fail),
      .misalign_o (misalign)
  );

  // Debug: the logic analyzer samples these asynchronously.
  assign la_data_out = {28'b0, cycles_c, run_c, fail_c, done_c, retired, pc};
  assign done_o      = done_c;

endmodule

// Two-flop synchronizer for a single bit crossing clock domains.
module sync2 (
    input  logic clk_i,
    input  logic d_i,
    output logic q_o
);
  logic meta;
  always_ff @(posedge clk_i) begin
    meta <= d_i;
    q_o  <= meta;
  end
endmodule

// The core clock's switch: the library's clock gate on the ASIC, a model of it in simulation.
module soc_clkgate (
    input  logic clk_i,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic en_i,
    /* verilator lint_on UNUSEDSIGNAL */
    output logic clk_o
);
`ifndef SYNTHESIS
  `define SOC_GATE_MODEL
`elsif SIM_CLKGATE                         // whole-Caravel simulation: SYNTHESIS is defined there too
  `define SOC_GATE_MODEL
`endif
`ifdef NN_CLKGATE
  sky130_fd_sc_hd__dlclkp_4 u_gate (.CLK(clk_i), .GATE(en_i), .GCLK(clk_o));
`elsif SOC_GATE_MODEL
  logic q;                                 // open while the clock is low
  /* verilator lint_off LATCH */
  always_latch if (!clk_i) q = en_i;
  /* verilator lint_on LATCH */
  assign clk_o = clk_i && q;
`else
  assign clk_o = clk_i;
`endif
endmodule
