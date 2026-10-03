`timescale 1ns / 1ps

module alu (
    input logic  [31:0] a_i,      // input
    input logic  [31:0] b_i,      // input
    input logic  [3:0]  op_i,     // input
    output logic [31:0] result_o  // output
);

    always_comb begin
        case (op_i)
			4'b0001: result_o = a_i + b_i;                            // ADD:  wraps on overflow, no exception
			4'b0010: result_o = a_i - b_i;                            // SUB:  wraps on overflow, no exception
			4'b0011: result_o = a_i & b_i;                            // AND:  bitwise and
			4'b0100: result_o = a_i | b_i;                            //  OR:  bitwise or
			4'b0101: result_o = a_i ^ b_i;                            // XOR:  bitwise xor
			4'b0110: result_o = a_i << b_i[4:0];                      // SLL:  shift left logical
			4'b0111: result_o = a_i >> b_i[4:0];                      // SRL:  zero-fill
			4'b1000: result_o = $signed(a_i) >>> b_i[4:0];            // SRA:  sign-fill (arithmetic)
			4'b1001: result_o = ($signed(a_i)<$signed(b_i)) ? 1 : 0;  // SLT:  result is 0 or 1, zero-extended to 32 bits
			4'b1010: result_o = (a_i)<b_i ? 1 : 0;                    // SLTU: result is 0 or 1, zero-extended to 32 bits
			default: result_o = 0;                                    // default 0
		endcase
	end

endmodule
