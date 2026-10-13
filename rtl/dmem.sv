`timescale 1ns / 1ps

// Data memory: byte-addressable, combinational read (same simplification
// as imem.sv — real BRAM needs a clock to read, revisit both together
// later) and synchronous write (same timing as regfile's own flip-flops).
//
// Unlike regfile or the PC, there is no architectural requirement for
// memory contents to reset to anything in particular — real RAM is
// simply undefined until written. So, deliberately, there is no rst_ni
// here at all.
//
// size_i matches funct3[1:0] from decoder.sv directly (00=byte,
// 01=halfword, 10=word) — no translation needed, LB/LH/LW's funct3
// already happens to encode size in exactly this way.
module dmem #(
    parameter int DEPTH_BYTES = 1024  // 1KB, same scale as imem's 1KB
) (
    input  logic        clk_i,
    input  logic [31:0] addr_i,   // byte address; see imem.sv for why
    input  logic        we_i,
    input  logic [31:0] wdata_i,
    input  logic [1:0]  size_i,   // 00=byte, 01=halfword, 10=word
    output logic [31:0] rdata_o   // raw bits, zero-filled upper bits;
                                   // sign-extension (if needed) is an
                                   // ISA-level decision made in core.sv,
                                   // not something memory should know
);

  localparam int ADDR_BITS = $clog2(DEPTH_BYTES);

  logic [7:0] mem [0:DEPTH_BYTES-1];

  // Computed at full 32-bit width first (so the +1/+2/+3 below can't
  // silently wrap at the wrong width), then truncated to the memory's
  // actual index range only when used as an array index — same pattern
  // as imem.sv's addr_i[ADDR_BITS+1:2]. Only the low ADDR_BITS bits of
  // each ever get used; the rest exist purely so the +1/+2/+3 additions
  // happen at the right width, same situation as imem.sv's addr_i.
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] addr0, addr1, addr2, addr3;
  /* verilator lint_on UNUSEDSIGNAL */
  assign addr0 = addr_i;
  assign addr1 = addr_i + 32'd1;
  assign addr2 = addr_i + 32'd2;
  assign addr3 = addr_i + 32'd3;

  // Little-endian: byte 0 (addr0) is the least-significant byte, same
  // byte order RISC-V uses everywhere else.
  always_comb begin
    case (size_i)
      2'b00: rdata_o = {24'b0, mem[addr0[ADDR_BITS-1:0]]};
      2'b01: rdata_o = {16'b0, mem[addr1[ADDR_BITS-1:0]], mem[addr0[ADDR_BITS-1:0]]};
      2'b10: rdata_o = {mem[addr3[ADDR_BITS-1:0]], mem[addr2[ADDR_BITS-1:0]],
                        mem[addr1[ADDR_BITS-1:0]], mem[addr0[ADDR_BITS-1:0]]};
      default: rdata_o = 32'b0;
    endcase
  end

  // Only the bytes the access actually touches get written — a byte
  // store must not disturb its neighbors.
  always_ff @(posedge clk_i) begin
    if (we_i) begin
      case (size_i)
        2'b00: begin
          mem[addr0[ADDR_BITS-1:0]] <= wdata_i[7:0];
        end
        2'b01: begin
          mem[addr0[ADDR_BITS-1:0]] <= wdata_i[7:0];
          mem[addr1[ADDR_BITS-1:0]] <= wdata_i[15:8];
        end
        2'b10: begin
          mem[addr0[ADDR_BITS-1:0]] <= wdata_i[7:0];
          mem[addr1[ADDR_BITS-1:0]] <= wdata_i[15:8];
          mem[addr2[ADDR_BITS-1:0]] <= wdata_i[23:16];
          mem[addr3[ADDR_BITS-1:0]] <= wdata_i[31:24];
        end
        default: ; // invalid size; no write
      endcase
    end
  end

endmodule
