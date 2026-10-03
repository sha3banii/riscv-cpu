`timescale 1ns / 1ps

// Instruction memory: a simulation stand-in for real memory, loaded from a
// hex file at elaboration time. Purely combinational (asynchronous read)
// for now — real FPGA block RAM needs a clock to read, so this is a known
// simplification to revisit once timing (not just correct wiring) matters.
module imem #(
    parameter int DEPTH_WORDS = 256,                  // 256 words = 1KB
    parameter     INIT_FILE   = "progs/basic_test.hex"  // untyped: Yosys's
                                                         // built-in SV parser
                                                         // doesn't support
                                                         // `parameter string`
) (
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0] addr_i,   // byte address; bits [1:0] are ignored
    /* verilator lint_on UNUSEDSIGNAL */
    output logic [31:0] instr_o
);

  localparam int ADDR_BITS = $clog2(DEPTH_WORDS);

  logic [31:0] mem [0:DEPTH_WORDS-1];

  initial begin
    $readmemh(INIT_FILE, mem);
  end

  // addr_i is a full 32-bit address so callers can treat it like any real
  // address, but only bits [9:2] are wired up: bits [31:10] would matter
  // once there's a real memory map (data memory, MMIO) to decode between,
  // and bits [1:0] are dropped because RV32 instructions are always
  // 4-byte aligned (no misaligned-fetch exception exists yet to check it).
  assign instr_o = mem[addr_i[ADDR_BITS+1:2]];

endmodule
