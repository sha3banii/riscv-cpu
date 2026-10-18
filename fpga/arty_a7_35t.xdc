# Arty A7-35T constraints for fpga_top/fpga_top_pipelined, matching
# their clk_i/rst_ni/led_o[3:0] ports. Pin assignments and the 100MHz
# period taken verbatim from Digilent's own official master XDC
# (github.com/Digilent/digilent-xdc/blob/master/Arty-A7-35-Master.xdc),
# not guessed -- fetched and cross-checked before writing this file.
#
# Reset polarity caveat, not yet resolved: ck_rst's active-high/low
# sense at the board level hasn't been verified against the Arty
# reference manual. Harmless for synthesis/timing numbers (no bearing
# on LUT count or Fmax), but needs checking before this ever drives a
# real bitstream -- rst_ni in this project's RTL is active-low
# throughout.

set_property -dict { PACKAGE_PIN E3  IOSTANDARD LVCMOS33 } [get_ports { clk_i }];
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports { clk_i }];

set_property -dict { PACKAGE_PIN C2  IOSTANDARD LVCMOS33 } [get_ports { rst_ni }];

set_property -dict { PACKAGE_PIN H5  IOSTANDARD LVCMOS33 } [get_ports { led_o[0] }];
set_property -dict { PACKAGE_PIN J5  IOSTANDARD LVCMOS33 } [get_ports { led_o[1] }];
set_property -dict { PACKAGE_PIN T9  IOSTANDARD LVCMOS33 } [get_ports { led_o[2] }];
set_property -dict { PACKAGE_PIN T10 IOSTANDARD LVCMOS33 } [get_ports { led_o[3] }];
