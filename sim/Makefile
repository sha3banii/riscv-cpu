# Usage: make TB=tb_alu
TB ?= tb_alu
# Extra Verilator flags, e.g. VFLAGS=-GFPGA_CFG=1 for the core testbenches.
VFLAGS ?=

.PHONY: run wave clean

# -Wno-PINMISSING: core_pipelined.sv's debug-only retired_o/pc_o ports (added for
# fpga_top_pipelined.sv's synthesis-visibility wiring) are legitimately
# unconnected in every testbench that doesn't care about them --
# harmless for an output port, but -Wall flags it as suspicious by
# default. Real issues (e.g. BLKSEQ, SYNCASYNCNET) stay enabled.
run:
	verilator --binary --timing --trace -Wno-fatal -Wall -Wno-DECLFILENAME -Wno-PINMISSING \
		$(VFLAGS) -I../rtl ../rtl/*.sv models/CF_SRAM_1024x32.v $(TB).sv --top-module $(TB)
	./obj_dir/V$(TB)

wave:
	gtkwave $(TB).vcd &

clean:
	rm -rf obj_dir *.vcd
