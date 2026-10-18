# Vivado batch-mode synthesis + full implementation (place & route) for
# this project's FPGA top levels, run headless (no GUI) -- the whole
# reason for doing this at all is to get a real, trustworthy LUT/FF/
# BRAM count and Fmax for the Arty A7-35T, which the F4PGA/Yosys flow
# couldn't produce (see docs/design-notes.md's 2026-10-17 entries: it
# never maps either core's instruction memory to a real BRAM
# primitive, forcing a choice between a collapsed, meaningless LUT
# count or an exploded one). Vivado is Xilinx's own tool, built for
# its own BRAM primitives -- CLAUDE.md already names it the reference/
# sign-off tool for exactly these numbers.
#
# Usage: vivado -mode batch -source fpga/vivado_synth.tcl -tclargs <top>
#   <top> is fpga_top or fpga_top_pipelined -- the file lists below
#   mirror the Makefile's own SRC_fpga_top/SRC_fpga_top_pipelined
#   exactly, kept as an explicit mapping (not a glob over rtl/*.sv) for
#   the same reason the Makefile's own comment gives: blindly including
#   every file would pull in core.sv's/core_pipelined.sv's co-existing
#   variants and other modules with no business in this build.
#
# Runs the FULL implementation flow (synth -> opt -> place -> route),
# not just synthesis -- post-route timing is what's actually credible
# to report, not a pre-placement estimate.

set top [lindex $argv 0]
set part "xc7a35tcsg324-1"
set root [file dirname [file dirname [file normalize [info script]]]]
set rtl "$root/rtl"
set xdc "$root/fpga/arty_a7_35t.xdc"
set outdir "$root/fpga/vivado_runs/$top"

if {$top eq "fpga_top"} {
    set srcs [list "$rtl/d_ff.sv" "$rtl/alu.sv" "$rtl/decoder.sv" \
                    "$rtl/regfile.sv" "$rtl/imem.sv" "$rtl/dmem.sv" \
                    "$rtl/core.sv" "$rtl/fpga_top.sv"]
} elseif {$top eq "fpga_top_pipelined"} {
    set srcs [list "$rtl/d_ff.sv" "$rtl/alu.sv" "$rtl/decoder.sv" \
                    "$rtl/regfile.sv" "$rtl/imem_pipelined.sv" "$rtl/dmem.sv" \
                    "$rtl/core_pipelined.sv" "$rtl/fpga_top_pipelined.sv"]
} else {
    puts "ERROR: unknown top '$top'. Expected fpga_top or fpga_top_pipelined."
    exit 1
}

file mkdir $outdir

read_verilog -sv $srcs
read_xdc $xdc

synth_design -top $top -part $part

write_checkpoint -force "$outdir/post_synth.dcp"
report_utilization -file "$outdir/post_synth_utilization.rpt"

opt_design
place_design
route_design

write_checkpoint -force "$outdir/post_route.dcp"
report_utilization -file "$outdir/post_route_utilization.rpt"
report_timing_summary -file "$outdir/post_route_timing.rpt"
report_timing -delay_type max -max_paths 5 -file "$outdir/post_route_critical_paths.rpt"

puts "=== DONE: $top ==="
puts "Utilization: $outdir/post_route_utilization.rpt"
puts "Timing:      $outdir/post_route_timing.rpt"
