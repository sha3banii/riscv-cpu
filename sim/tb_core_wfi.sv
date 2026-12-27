`timescale 1ns / 1ps

// WFI (the core's sleep while the accelerator works, ACCEL=1) in random
// programs: sim/run_core_wfi.sh. The same program runs on two cores of the
// chip's configuration: one without the accelerator, where WFI is a no-op, and
// one with it, whose "accelerator busy" the testbench forces to a random
// pattern. Both must write the same registers in the same order with the same
// values, make the same stores, and end with the same data memory. While asleep
// the core may not read or write any memory, nor retire anything.
module tb_core_wfi;
  logic clk = 0, rst_n = 0, busy = 0;
  /* verilator lint_off BLKSEQ */
  always #5 clk = ~clk;
  /* verilator lint_on BLKSEQ */
  `define CORE(NAME, ACC) \
    core_pipelined #(.INIT_FILE(""), .IMEM_DEPTH_WORDS(4096), .DMEM_DEPTH_BYTES('h10000), .LOAD_FMT_WB(1'b1), \
        .USE_SRAM_IMEM(1'b1), .USE_SRAM_DMEM(1), .IMEM_BANKS(4), .DMEM_BANKS(16), .ACCEL(ACC)) \
      NAME (.clk_i(clk), .rst_ni(rst_n), .ld_en_i(1'b0), .ld_imem_i(1'b0), .ld_we_i(1'b0), \
            .ld_re_i(1'b0), .ld_addr_i(32'b0), .ld_data_i(32'b0));
  `CORE(REF, 1'b0)
  `CORE(DUT, 1'b1)
  always @(negedge clk) force DUT.acc_busy = busy;

  logic [31:0] im [4096], dm [16384];
  for (genvar b = 0; b < 4; b++) begin : g_im
    initial begin #1; for (int w = 0; w < 1024; w++) begin
      REF.u_imem.g_instr_sram.u_banks.g_bank[b].u_macro.mem[w] = im[1024*b + w];
      DUT.u_imem.g_instr_sram.u_banks.g_bank[b].u_macro.mem[w] = im[1024*b + w];
    end end
  end
  logic [31:0] got_r [16384], got_d [16384];
  logic        check = 0;
  for (genvar b = 0; b < 16; b++) begin : g_dm
    initial begin #1; for (int w = 0; w < 1024; w++) begin
      REF.gen_dmem_sram.u_dmem.u_banks.g_bank[b].u_macro.mem[w] = dm[1024*b + w];
      DUT.gen_dmem_sram.u_dmem.u_banks.g_bank[b].u_macro.mem[w] = dm[2048*(b/2) + 2*w + b%2];
    end end
    // The accelerator's memory alternates words between the banks of a pair.
    always @(posedge check) for (int w = 0; w < 1024; w++) begin
      got_r[1024*b + w] = REF.gen_dmem_sram.u_dmem.u_banks.g_bank[b].u_macro.mem[w];
      got_d[2048*(b/2) + 2*w + b%2] = DUT.gen_dmem_sram.u_dmem.u_banks.g_bank[b].u_macro.mem[w];
    end
  end

  // {store, address or register, size, data}
  logic [69:0] tr_r [$], tr_d [$];
  logic [63:0] sum = 0;      // of REF's events and its cycles: gated and plain builds must agree
  int ref_cyc = 0, sleeps = 0, slept = 0, errors = 0, cyc = 0, quiet = 0;
  logic asleep_q = 0, ihalt = 0;
  `define LOG(C, Q) \
    if (rst_n && C.reg_we_wb && C.rd_wb != 0) Q.push_back({6'b0, 27'b0, C.rd_wb, C.wdata_wb}); \
    if (rst_n && C.mem_write_ex) Q.push_back({4'h8, C.mem_size_ex, C.agu_sum_ex, C.rdata2_ex_fwd});
  always @(negedge clk) begin
    if (!REF.halt_o) begin `LOG(REF, tr_r) ref_cyc <= cyc; end
    if (!DUT.halt_o) begin `LOG(DUT, tr_d) end
    cyc <= cyc + 1;
    asleep_q <= DUT.asleep;
    if (DUT.asleep) begin
      slept <= slept + 1; quiet <= quiet + 1;
      if (!asleep_q) sleeps <= sleeps + 1;
      if (DUT.u_imem.g_instr_sram.u_banks.en_i || DUT.mem_read_ex || DUT.mem_write_ex || (quiet > 2 && DUT.reg_we_wb)) begin
        errors <= errors + 1; if (errors < 5) $display("FAIL: activity while asleep at %0d", cyc);
      end
    end else quiet <= 0;
  end

  string d; int seed = 1, mode;
  initial begin
    void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("dir=%s", d));
    void'($urandom(seed)); mode = seed % 4;
    for (int i = 0; i < 4096; i++) im[i] = 32'h13;
    for (int i = 0; i < 16384; i++) dm[i] = 0;
    $readmemh({d, "/i.hex"}, im); $readmemh({d, "/d.hex"}, dm);
    repeat (4) @(posedge clk); #1 rst_n = 1;
    while (!(REF.halt_o && DUT.halt_o) && cyc < 40000) begin
      @(posedge clk); #1;
      // Busy: rare, half, mostly, or long stretches.
      case (mode)
        0: busy = $urandom_range(9) == 0;
        1: busy = $urandom_range(1) == 0;
        2: busy = $urandom_range(9) != 0;
        default: if ($urandom_range(19) == 0) busy = !busy;
      endcase
    end
    repeat (6) @(posedge clk); check = 1; #1;
    if (!(REF.halt_o && DUT.halt_o)) begin errors++; $display("FAIL: no halt (%b %b)", REF.halt_o, DUT.halt_o); end
    if (tr_r.size() != tr_d.size()) begin errors++; $display("FAIL: %0d events against %0d", tr_d.size(), tr_r.size()); end
    for (int i = 0; i < tr_r.size() && i < tr_d.size(); i++) if (tr_r[i] !== tr_d[i]) begin
      errors++; $display("FAIL: event %0d: %h, expected %h", i, tr_d[i], tr_r[i]); break;
    end
    for (int i = 0; i < tr_r.size(); i++) sum = {sum[62:0], sum[63] ^ sum[4]} ^ {tr_r[i][69:64], 26'b0, 32'b0} ^ tr_r[i][63:0];
    $display("reference: %0d cycles, events %h", ref_cyc, sum);
    for (int i = 0; i < 16384; i++) if (got_r[i] !== got_d[i]) begin
      errors++; if (errors < 5) $display("FAIL: data memory differs at word %h: %h, %h", i, got_r[i], got_d[i]);
    end
    $display("seed %0d: %0d events, %0d sleeps, %0d of %0d cycles asleep", seed, tr_r.size(), sleeps, slept, cyc);
    if (errors == 0 && sleeps > 0) $display("ALL TESTS PASSED"); else $display("FAILED");
    $finish;
  end
endmodule
