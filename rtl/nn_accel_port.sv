`timescale 1ns / 1ps

// Puts the neural-network accelerator (nn_accel) on the chip data memory's
// port, in front of dmem_banked's loader inputs.
//
// dmem_banked already has a second leg on its port, for the loader, which is
// idle while the core runs. The accelerator uses that leg in every cycle the
// core makes no access. So the core's address, data and mask paths gain no
// logic: only the multiplexer's select changes, from the static ld_en_i to
// "or the core has no load or store in EX", which comes off the ID/EX register.
// The accelerator's port B goes to dmem_banked on its own: it uses other banks
// than port A in the same cycle.
module nn_accel_port #(
    parameter int NBANKS = 12
) (
    input  logic          clk_i,
    input  logic          rst_ni,
    // The core's side of dmem_banked (EX stage), observed
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0]   addr_i,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic          re_i,
    input  logic          we_i,
    input  logic [31:0]   wdata_i,
    input  logic [1:0]    size_i,
    input  logic [63:0]   rdata_wb_i,
    // Loader (core held in reset)
    input  logic          ld_en_i,
    input  logic          ld_we_i,
    input  logic          ld_re_i,
    input  logic [15:2]   ld_addr_i,
    input  logic [31:0]   ld_data_i,
    // To dmem_banked's loader inputs
    output logic          p_en_o,
    output logic          p_we_o,
    output logic          p_re_o,
    output logic [15:2]   p_addr_o,
    output logic [1:0]    p_half_o,   // even word, odd word
    output logic [63:0]   p_data_o,   // the loader's, or port B's
    output logic          pb_v_o,     // port B: takes effect in cycles with p_en_o
    output logic          pb_we_o,
    output logic [1:0]    pb_half_o,
    output logic [15:3]   pb_addr_o,
    input  logic [63:0]   pb_rdata_d_i,
    input  logic [63:0]   pb_rdata_i,
    output logic          snp_v_o,    // the core's last word store, registered
    output logic [15:0]   snp_a_o,
    output logic [31:0]   snp_d_o,
    output logic          busy_o     // working, registered (the core's WFI)
);

  logic        a_re, core_req, busy;
  logic [15:3] a_addr;
  logic [63:0] b_wdata;
  assign core_req = re_i || we_i;

  nn_accel #(.NBANKS(NBANKS)) u_accel (
      .clk_i         (clk_i),
      .rst_ni        (rst_ni),
      .core_req_i    (core_req),
      .core_we_word_i(we_i && size_i == 2'b10),
      .core_addr_i   (addr_i[15:0]),
      .core_wdata_i  (wdata_i),
      .mem_re_o      (a_re),
      .mem_addr_o    (a_addr),
      .mem_rdata_i   (rdata_wb_i),
      .memb_v_o      (pb_v_o),
      .memb_we_o     (pb_we_o),
      .memb_half_o   (pb_half_o),
      .memb_addr_o   (pb_addr_o),
      .memb_wdata_o  (b_wdata),
      .memb_rdata_d_i(pb_rdata_d_i),
      .memb_rdata_i  (pb_rdata_i),
      .snp_v_o       (snp_v_o),
      .snp_a_o       (snp_a_o),
      .snp_d_o       (snp_d_o),
      .busy_o        (busy)
  );
  always_ff @(posedge clk_i) busy_o <= busy && rst_ni;

  assign p_en_o   = ld_en_i || !core_req;
  assign p_we_o   = ld_en_i && ld_we_i;
  assign p_re_o   = ld_en_i ? ld_re_i   : a_re;
  assign p_addr_o = ld_en_i ? ld_addr_i : {a_addr, 1'b0};
  assign p_half_o = ld_en_i ? {ld_addr_i[2], !ld_addr_i[2]} : 2'b11;
  assign p_data_o = ld_en_i ? {2{ld_data_i}} : b_wdata;

endmodule
