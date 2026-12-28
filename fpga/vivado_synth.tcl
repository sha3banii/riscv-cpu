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
# Usage: vivado -mode batch -source fpga/vivado_synth.tcl -tclargs <top> [period_ns] [strategy]
#   [strategy], optional: "retime" adds synth_design -retiming. It was
#   the default until 2026-11-07, when it measured neutral on the 3v
#   netlist (179.8MHz either way at 5ns) and -35MHz on a one-change
#   variant of it (148.8 vs 183.8MHz, 802 vs 557 FFs): its register
#   moves swing badly on small RTL changes.
#   [period_ns], optional: overrides the board's 10ns (100MHz) clock
#   constraint, for Fmax exploration -- Vivado stops optimizing once a
#   constraint is met, so the true limit only shows under a constraint
#   tighter than the design achieves. Results then go to
#   fpga/vivado_runs/<top>_p<period_ns>. Running the board above 100MHz
#   additionally needs a clock synthesizer (MMCM) in the top level.
#   <top> is fpga_top, fpga_top_pipelined or fpga_top_kws -- the file lists below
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
set period [lindex $argv 1]
set strategy [lindex $argv 2]
set outdir "$root/fpga/vivado_runs/$top"
if {$period ne ""} { set outdir "${outdir}_p$period" }
if {$strategy ne ""} { set outdir "${outdir}_$strategy" }

if {$top eq "fpga_top"} {
    set srcs [list "$rtl/d_ff.sv" "$rtl/alu.sv" "$rtl/decoder.sv" \
                    "$rtl/regfile.sv" "$rtl/imem.sv" "$rtl/dmem.sv" \
                    "$rtl/core.sv" "$rtl/fpga_top.sv"]
} elseif {$top eq "fpga_top_pipelined" || $top eq "fpga_top_kws"} {
    # Every module of the design, but for other tops and the older core: as fpga/synth.sh.
    set srcs {}
    foreach f [lsort [glob "$rtl/*.sv"]] {
        set m [file rootname [file tail $f]]
        if {[string match "fpga_top*" $m] ? $m ne $top : [regexp {^(asic_.*|riscv_soc|user_project.*|core|dmem_sram|imem)$} $m]} continue
        lappend srcs $f
    }
} elseif {$top eq "fpga_top_picorv32" || $top eq "fpga_top_picorv32_bs"} {
    # Same-flow reference build (bench/refcores): PicoRV32 from
    # ~/tools/refcores with the same 16KB+16KB BRAM memories.
    set pico [file normalize "~/tools/refcores/picorv32/picorv32.v"]
    set srcs [list $pico "$root/bench/refcores/picorv32_bram_sys.sv" \
                   "$rtl/rst_sync.sv" "$root/bench/refcores/fpga_top_picorv32.sv"]
} elseif {$top eq "fpga_top_vexriscv_sp" || $top eq "fpga_top_vexriscv_mp"} {
    # Same-flow reference build (bench/refcores): a generated VexRiscv
    # configuration from ~/tools/refcores/VexRiscv with the same BRAMs.
    set vexcfg [expr {$top eq "fpga_top_vexriscv_sp" ? "SmallAndProductive" : "NoCacheNoMmuMaxPerf"}]
    set vex [file normalize "~/tools/refcores/VexRiscv/VexRiscv_$vexcfg.v"]
    set srcs [list $vex "$root/bench/refcores/vexriscv_bram_sys.sv" \
                   "$rtl/rst_sync.sv" "$root/bench/refcores/fpga_top_vexriscv.sv"]
} else {
    puts "ERROR: unknown top '$top'. Expected fpga_top, fpga_top_pipelined, fpga_top_kws, fpga_top_picorv32[_bs] or fpga_top_vexriscv_sp/_mp."
    exit 1
}

file mkdir $outdir

read_verilog -sv $srcs
read_xdc $xdc
if {$period ne ""} {
    # A later create_clock on the same port and name replaces the board's.
    puts "INFO: exploration run, clock constraint overridden to ${period}ns"
    file mkdir $outdir
    set fh [open "$outdir/period_override.xdc" w]
    puts $fh "create_clock -add -name sys_clk_pin -period $period -waveform {0 [expr {$period / 2.0}]} \[get_ports { clk_i }\];"
    close $fh
    read_xdc "$outdir/period_override.xdc"
}

# fpga_top_pipelined specifically: PerformanceOptimized synthesis +
# retiming + a higher-effort place/route strategy, confirmed this
# session (docs/design-notes.md's 2026-10-23 entry) to recover most of
# a real Fmax regression (branch prediction/JAL-redirect/RAS added
# real IPC but widened the flush logic's own critical path) --
# WNS -5.284ns -> -4.838ns, Fmax ~65.4MHz -> ~67.4MHz, bringing
# CoreMark/sec back to within 0.6% of the pre-regression baseline.
# Zero RTL risk: retiming/placement are tool-verified functionally
# equivalent optimizations, not RTL changes, so no re-verification
# beyond the usual post-route timing report is needed. fpga_top
# (core.sv) keeps the plain default strategy -- this hasn't been
# measured there and core.sv's own reference numbers predate it.
#
# The extra phys_opt_design passes after place/route (2026-10-24,
# same session as the load-use stall) are a second, separate zero-RTL-
# risk win found the same way: trying additional iterations of the
# same confirmed-valid directives on the load-use-stall netlist
# recovered WNS -1.909ns -> -1.613ns (~84.0MHz -> ~85.2MHz) for free.
#
# synth_design's own -retiming flag (2026-10-24, same session) is a
# third: synthesis-time register balancing, separate from
# phys_opt_design's post-placement retiming, explicitly documented by
# Vivado's own help text as behavior/latency-preserving (no RTL
# change implied). WNS -1.613ns -> -1.504ns (~86.1MHz -> ~86.9MHz).
#
# route_design's own -directive AggressiveExplore (2026-10-24, same
# session) is a fourth, small win: WNS -1.504ns -> -1.446ns (~86.9MHz
# -> ~87.4MHz). Confirmed this is a genuinely different directive
# namespace from place_design's -- place_design rejects
# AggressiveExplore at runtime despite listing it in its own help text
# (a real Vivado inconsistency found earlier this session, still true
# on this netlist), but route_design accepts it. Guarded with a
# catch/fallback to HigherDelayCost in case that ever changes.
# Exploration builds of fpga_top_pipelined bypass its MMCM: the period
# override constrains clk_i, which must then be the core clock.
set generics {}
# FPGA versions of the accelerator's and the memories' leaf modules.
if {$top eq "fpga_top_pipelined" || $top eq "fpga_top_kws"} { lappend generics -verilog_define NN_FPGA }
# The program (bench/kws_accel/run.sh soc) and, from Vivado's 100MHz input, a 100MHz core clock.
# The network's images must have been split per bank (fpga/split_hex.py).
if {$top eq "fpga_top_kws"} {
    lappend generics -generic "IMEM_HEX=$root/build/fpga/kws/imem.hex" -generic "DMEM_HEX=$root/build/fpga/kws/dmem.hex"
}
if {$top eq "fpga_top_pipelined" && $period ne ""} { lappend generics -generic USE_MMCM=0 }
# VexRiscv configurations with the debug plugin (bench/refcores/vexriscv_bram_sys.sv).
if {$top eq "fpga_top_vexriscv_mp"} { lappend generics -verilog_define VEX_HAS_DEBUG }

if {$top ne "fpga_top"} {
    if {$strategy eq "retime"} {
        synth_design -top $top -part $part -directive PerformanceOptimized -retiming {*}$generics
    } else {
        synth_design -top $top -part $part -directive PerformanceOptimized {*}$generics
    }

    write_checkpoint -force "$outdir/post_synth.dcp"
    report_utilization -file "$outdir/post_synth_utilization.rpt"

    opt_design
    place_design -directive Explore
    phys_opt_design -directive AddRetime
    phys_opt_design -directive ExploreWithAggressiveHoldFix
    phys_opt_design -directive AddRetime
    phys_opt_design -directive Explore
    if {[catch {route_design -directive AggressiveExplore}]} {
        route_design -directive HigherDelayCost
    }
    phys_opt_design -directive Explore
} else {
    synth_design -top $top -part $part

    write_checkpoint -force "$outdir/post_synth.dcp"
    report_utilization -file "$outdir/post_synth_utilization.rpt"

    opt_design
    place_design
    route_design
}

write_checkpoint -force "$outdir/post_route.dcp"
report_utilization -file "$outdir/post_route_utilization.rpt"
report_timing_summary -file "$outdir/post_route_timing.rpt"
report_timing -delay_type max -max_paths 5 -file "$outdir/post_route_critical_paths.rpt"

puts "=== DONE: $top ==="
puts "Utilization: $outdir/post_route_utilization.rpt"
puts "Timing:      $outdir/post_route_timing.rpt"
