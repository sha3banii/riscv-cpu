`timescale 1ns / 1ps

// The chip's user design inside Caravel: the pipelined RV32IM core with
// 32KB instruction and 64KB data memory (2KB SRAM macros), loaded and
// started by Caravel's management core over Wishbone.
//
// Clocks: the bus side runs on wb_clk_i (the management clock), the core
// and its memories on core_clk_i (Caravel's user_clock2). The two are
// unrelated, so everything that crosses goes through a synchronizer or
// through an SRAM's two independently clocked ports (docs/caravel_soc.md).
//
// Wishbone map (offsets from 0x3000_0000):
//   0x0_0000  CTRL    rw  bit 0 run: 0 holds the core in reset (loading
//                         allowed), 1 releases it.
//   0x0_0004  STATUS  r   bit 0 run, bit 1 done (halt word stored),
//                         bit 2 fail (the halt word was 0xBAADC0DE).
//   0x0_0008  CYCLES  r   core cycles from reset release to done, low word
//   0x0_000C  CYCLES  r   high word (read after done: the counter is then
//                         frozen, so no crossing hazard)
//   0x1_0000..0x1_7FFF  instruction memory (32KB): writes only while run=0
//   0x2_0000..0x2_FFFF  data memory (64KB): writes only while run=0; reads
//                       any time (the SRAMs' second port, on wb_clk_i)
// Writes to memory while running, and to unmapped addresses, are acked and
// ignored; unmapped reads return 0.
module riscv_soc (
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
  logic valid, rd_mem_pending;
  assign valid = wbs_cyc_i && wbs_stb_i && !wbs_ack_o;

  logic is_reg, is_imem, is_dmem;
  assign is_reg  = wbs_adr_i[17:16] == 2'b00;
  assign is_imem = wbs_adr_i[17:16] == 2'b01;
  assign is_dmem = wbs_adr_i[17:16] == 2'b10;

  logic run;                 // CTRL.run
  logic done_w, fail_w;      // synchronized from the core domain
  logic [63:0] cycles_c;     // core domain, frozen at done

  // Loader handshake (toggle request / toggle acknowledge).
  logic        ld_req_t, ld_ack_t_s, ld_busy;
  logic [16:0] ld_addr_q;
  logic        ld_imem_q;
  logic [31:0] ld_data_q;

  // Port B read: request at one edge, data captured at the next.
  logic        m_en;
  logic [31:0] m_rdata;

  assign m_en = valid && !wbs_we_i && (is_imem || is_dmem) && !rd_mem_pending;

  always_ff @(posedge wb_clk_i) begin
    if (wb_rst_i) begin
      run            <= 1'b0;
      wbs_ack_o      <= 1'b0;
      wbs_dat_o      <= 32'b0;
      ld_req_t       <= 1'b0;
      ld_busy        <= 1'b0;
      rd_mem_pending <= 1'b0;
    end else begin
      wbs_ack_o <= 1'b0;
      if (ld_busy) begin
        // Wait for the core domain to perform the write.
        if (ld_ack_t_s == ld_req_t) begin
          ld_busy   <= 1'b0;
          wbs_ack_o <= 1'b1;
        end
      end else if (rd_mem_pending) begin
        rd_mem_pending <= 1'b0;
        wbs_dat_o      <= m_rdata;
        wbs_ack_o      <= 1'b1;
      end else if (valid) begin
        if (wbs_we_i) begin
          if (is_reg && wbs_adr_i[4:2] == 3'd0) begin
            run       <= wbs_dat_i[0];
            wbs_ack_o <= 1'b1;
          end else if ((is_imem || is_dmem) && !run) begin
            ld_addr_q <= wbs_adr_i[16:0];
            ld_imem_q <= is_imem;
            ld_data_q <= wbs_dat_i;
            ld_req_t  <= !ld_req_t;
            ld_busy   <= 1'b1;
          end else begin
            wbs_ack_o <= 1'b1;            // ignored
          end
        end else if (is_imem || is_dmem) begin
          rd_mem_pending <= 1'b1;         // m_en is high this cycle
        end else begin
          wbs_ack_o <= 1'b1;
          case (wbs_adr_i[4:2])
            3'd0:    wbs_dat_o <= {31'b0, run};
            3'd1:    wbs_dat_o <= {29'b0, fail_w, done_w, run};
            3'd2:    wbs_dat_o <= cycles_c[31:0];
            3'd3:    wbs_dat_o <= cycles_c[63:32];
            default: wbs_dat_o <= 32'b0;
          endcase
        end
      end
    end
  end

  // ======================= crossings =================================
  // run -> core domain; ld_req_t -> core domain; ld_ack_t, done, fail ->
  // wb domain: two flops each (the first may go metastable, the second
  // samples a settled value). The loader's address/data are held stable
  // by ld_busy from before the request toggles until the ack returns, so
  // the core domain reads them without a synchronizer.
  logic run_c, ld_req_c, ld_ack_t, rst_c;
  logic halt, halt_fail;
  // The core domain's own reset: Caravel's wb_rst_i, synchronized. Without
  // it the loader's handshake flops could power up mismatched and perform
  // a spurious write before the firmware loads anything.
  sync2 u_s_rst  (.clk_i(core_clk_i), .d_i(wb_rst_i), .q_o(rst_c));
  sync2 u_s_run  (.clk_i(core_clk_i), .d_i(run),      .q_o(run_c));
  sync2 u_s_req  (.clk_i(core_clk_i), .d_i(ld_req_t), .q_o(ld_req_c));
  sync2 u_s_ack  (.clk_i(wb_clk_i),   .d_i(ld_ack_t), .q_o(ld_ack_t_s));
  sync2 u_s_done (.clk_i(wb_clk_i),   .d_i(halt),     .q_o(done_w));
  sync2 u_s_fail (.clk_i(wb_clk_i),   .d_i(halt_fail),.q_o(fail_w));

  // ======================= core_clk_i domain =========================
  // Loading while run_c = 0; the core leaves reset two cycles after the
  // loader lets go of the memories, so the instruction SRAM can read
  // address 0 before the first fetch (as after any reset).
  logic ld_en, run_d1, run_d2, core_rst_n;
  assign ld_en = !run_c;
  always_ff @(posedge core_clk_i) begin
    run_d1 <= run_c;
    run_d2 <= run_d1;
  end
  assign core_rst_n = run_c && run_d2;

  // A new request (the toggle differs from the last one seen) becomes a
  // one-cycle write; the acknowledge toggles after it. Requests only come
  // while loading (the bus side refuses memory writes while running).
  logic ld_seen, ld_we;
  always_ff @(posedge core_clk_i) begin
    if (rst_c) begin
      ld_seen  <= 1'b0;
      ld_we    <= 1'b0;
      ld_ack_t <= 1'b0;
    end else begin
      ld_we <= 1'b0;
      if (ld_req_c != ld_seen) begin
        ld_seen <= ld_req_c;
        ld_we   <= ld_en;
      end
      if (ld_ack_t != ld_seen && ld_req_c == ld_seen) ld_ack_t <= ld_seen;
    end
  end

  always_ff @(posedge core_clk_i) begin
    if (!core_rst_n)         cycles_c <= 64'b0;
    else if (!halt)          cycles_c <= cycles_c + 64'd1;
  end

  logic        retired;
  logic [31:0] pc;
  core_pipelined #(
      .INIT_FILE    (""),
      .LOAD_FMT_WB  (1'b1),
      .USE_SRAM_IMEM(1'b1),
      .USE_SRAM_DMEM(1),
      .IMEM_BANKS   (16),
      .DMEM_BANKS   (32)
  ) u_core (
      .clk_i      (core_clk_i),
      .rst_ni     (core_rst_n),
      .retired_o  (retired),
      .pc_o       (pc),
      .ld_en_i    (ld_en),
      .ld_imem_i  (ld_imem_q),
      .ld_we_i    (ld_we),
      .ld_addr_i  ({15'b0, ld_addr_q}),
      .ld_data_i  (ld_data_q),
      .mclk_i     (wb_clk_i),
      .m_en_i     (m_en),
      .m_imem_i   (is_imem),
      .m_addr_i   ({15'b0, wbs_adr_i[16:0]}),
      .m_rdata_o  (m_rdata),
      .halt_o     (halt),
      .halt_fail_o(halt_fail)
  );

  // Debug: the logic analyzer samples these asynchronously.
  assign la_data_out = {28'b0, cycles_c, run_c, halt_fail, halt, retired, pc};
  assign done_o      = halt;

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
