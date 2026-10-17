# Usage: make TB=tb_and_gate
TB ?= tb_and_gate

.PHONY: run wave clean

# -Wno-PINMISSING: core.sv's debug-only retired_o/pc_o ports (added for
# fpga_top.sv's synthesis-visibility wiring) are legitimately
# unconnected in every testbench that doesn't care about them --
# harmless for an output port, but -Wall flags it as suspicious by
# default. Real issues (e.g. BLKSEQ, SYNCASYNCNET) stay enabled.
run:
	verilator --binary --timing --trace -Wall -Wno-DECLFILENAME -Wno-PINMISSING \
		-I../rtl ../rtl/*.sv $(TB).sv --top-module $(TB)
	./obj_dir/V$(TB)

wave:
	gtkwave $(TB).vcd &

clean:
	rm -rf obj_dir *.vcd
