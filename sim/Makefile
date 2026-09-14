# Usage: make TB=tb_and_gate
TB ?= tb_and_gate

.PHONY: run wave clean

run:
	verilator --binary --timing --trace -Wall -Wno-DECLFILENAME \
		-I../rtl ../rtl/*.sv $(TB).sv --top-module $(TB)
	./obj_dir/V$(TB)

wave:
	gtkwave $(TB).vcd &

clean:
	rm -rf obj_dir *.vcd
