# Top-level build driver for this project's FPGA and ASIC flows.
#
# Usage:
#   make fpga                       # TOP defaults to alu; synth + pack only
#   make fpga TOP=regfile           #   (no PCF yet -- see note below)
#   make fpga TOP=core PCF=x.pcf    # full synth->pack->place->route->bitstream,
#                                   #   once TOP has a real PCF/XDC
#   make asic                       # TOP defaults to alu; full RTL->GDSII
#   make asic TOP=regfile           #   (SKY130, via OpenLane 2 / Nix)
#   make clean
#
# Why synth+pack only by default: place/route need a PCF (pin-constraints
# file) mapping the module's ports to real chip pins. and_gate/d_ff/alu/
# decoder/regfile were never meant to touch a real board pin -- inventing
# fake pin assignments just to force a bitstream out wouldn't prove
# anything true. Synth+pack already confirms the RTL elaborates and maps
# onto real Xilinx primitives correctly, which is the meaningful check for
# these modules. Pass PCF=<file> to run the full flow once a module (e.g.
# core.sv, once it has real Arty A7 I/O) has pin constraints worth having.
#
# Each target first runs a check-*-env prerequisite that confirms the
# environment it needs is actually present, and fails with a specific
# remedy instead of failing deep inside the toolchain.
#
# FPGA environment (installed per docs/design-notes.md's 2026-10-03
# F4PGA install entry). Defaults below match that install; override if
# yours lives elsewhere:
#   F4PGA_INSTALL_DIR  - F4PGA conda+arch-defs install root
#   FPGA_FAM           - target FPGA family
#
# ASIC environment (installed per docs/design-notes.md's OpenLane/Nix
# install entry). Each TOP needs an asic/<TOP>/config.json (VERILOG_FILES,
# CLOCK_PORT if the design has a clock); see asic/alu/config.json.
#   NIX_INSTALL_DIR  - Nix install root (almost always /nix)
#   OPENLANE2_DIR    - openlane2 git checkout

SHELL := /bin/bash
.ONESHELL:
.SHELLFLAGS := -eu -o pipefail -c

export F4PGA_INSTALL_DIR ?= $(HOME)/opt/f4pga
export FPGA_FAM          ?= xc7
NIX_INSTALL_DIR          ?= /nix
OPENLANE2_DIR            ?= $(HOME)/tools/openlane2
TOP                      ?= alu

DEVICE            := xc7a50t_test
BITSTREAM_DEVICE  := artix7
PARTNAME          := xc7a35tcsg324-1

PCF ?=

RTL_DIR   := rtl
BUILD_DIR := build/fpga/$(TOP)

# Explicit per-module source lists, not a glob over rtl/*.sv: core.sv has
# no observable output yet and imem.sv's $readmemh path is relative to
# sim/, so blindly including every file would break unrelated targets.
# Add an entry here once a module is ready to go through this flow.
SRC_and_gate := $(RTL_DIR)/and_gate.sv
SRC_d_ff     := $(RTL_DIR)/d_ff.sv
SRC_alu      := $(RTL_DIR)/alu.sv
SRC_decoder  := $(RTL_DIR)/decoder.sv
SRC_regfile  := $(RTL_DIR)/d_ff.sv $(RTL_DIR)/regfile.sv
SRC_dmem     := $(RTL_DIR)/dmem.sv
SRC_fpga_top := $(RTL_DIR)/d_ff.sv $(RTL_DIR)/alu.sv $(RTL_DIR)/decoder.sv \
                $(RTL_DIR)/regfile.sv $(RTL_DIR)/imem.sv $(RTL_DIR)/dmem.sv \
                $(RTL_DIR)/core.sv $(RTL_DIR)/fpga_top.sv
SRC_fpga_top_pipelined := $(RTL_DIR)/d_ff.sv $(RTL_DIR)/alu.sv $(RTL_DIR)/decoder.sv \
                $(RTL_DIR)/regfile.sv $(RTL_DIR)/regfile_pipelined.sv $(RTL_DIR)/imem_pipelined.sv $(RTL_DIR)/dmem.sv \
                $(RTL_DIR)/ks_adder.sv $(RTL_DIR)/ex_alu.sv $(RTL_DIR)/ex_alu_decode.sv \
                $(RTL_DIR)/load_fmt.sv $(RTL_DIR)/mul_unit.sv $(RTL_DIR)/div_unit.sv $(RTL_DIR)/keep_dup.sv $(RTL_DIR)/cp_fetch.sv $(RTL_DIR)/cp_decode.sv $(RTL_DIR)/cp_execute.sv $(RTL_DIR)/cp_ras.sv $(RTL_DIR)/cp_bpred.sv $(RTL_DIR)/nn_accel.sv $(RTL_DIR)/core_pipelined.sv $(RTL_DIR)/rst_sync.sv $(RTL_DIR)/fpga_top_pipelined.sv

SRC := $(SRC_$(TOP))

.PHONY: fpga check-fpga-env asic check-asic-env clean

check-fpga-env:
	if [ -z "$(SRC)" ]; then
	  echo "ERROR: unknown TOP='$(TOP)'. Known targets: and_gate d_ff alu decoder regfile dmem fpga_top fpga_top_pipelined"
	  exit 1
	fi
	if [ ! -d "$(F4PGA_INSTALL_DIR)/$(FPGA_FAM)/conda" ]; then
	  echo "ERROR: F4PGA conda environment not found at $(F4PGA_INSTALL_DIR)/$(FPGA_FAM)/conda"
	  echo "  Set F4PGA_INSTALL_DIR and/or FPGA_FAM, or run the F4PGA install steps in docs/design-notes.md."
	  exit 1
	fi
	if [ ! -d "$(F4PGA_INSTALL_DIR)/$(FPGA_FAM)/share" ]; then
	  echo "ERROR: F4PGA architecture definitions not found at $(F4PGA_INSTALL_DIR)/$(FPGA_FAM)/share"
	  echo "  Re-run the architecture-definition download steps in docs/design-notes.md."
	  exit 1
	fi
	echo "check-fpga-env: OK (TOP=$(TOP), F4PGA_INSTALL_DIR=$(F4PGA_INSTALL_DIR), FPGA_FAM=$(FPGA_FAM))"

fpga: check-fpga-env
	mkdir -p $(BUILD_DIR)
	source "$(F4PGA_INSTALL_DIR)/$(FPGA_FAM)/conda/etc/profile.d/conda.sh"
	conda activate $(FPGA_FAM)
	cd $(BUILD_DIR)
	symbiflow_synth -t $(TOP) -v $(addprefix $(CURDIR)/,$(SRC)) -d $(BITSTREAM_DEVICE) -p $(PARTNAME)
	symbiflow_pack -e $(TOP).eblif -d $(DEVICE)
	if [ -z "$(PCF)" ]; then
	  echo "Stopping after synth+pack: $(TOP) has no PCF (pin-constraints file)."
	  echo "  Place/route/bitstream need real pin assignments; see the note"
	  echo "  at the top of this Makefile. Pass PCF=<file> to go further."
	  echo "Pack succeeded: $(BUILD_DIR)/$(TOP).net"
	  exit 0
	fi
	symbiflow_place -e $(TOP).eblif -d $(DEVICE) -p $(PCF) -n $(TOP).net -P $(PARTNAME)
	symbiflow_route -e $(TOP).eblif -d $(DEVICE)
	symbiflow_write_fasm -e $(TOP).eblif -d $(DEVICE)
	symbiflow_write_bitstream -d $(BITSTREAM_DEVICE) -f $(TOP).fasm -p $(PARTNAME) -b $(TOP).bit
	echo "Bitstream: $(BUILD_DIR)/$(TOP).bit"

ASIC_DIR    := asic/$(TOP)
ASIC_CONFIG := $(ASIC_DIR)/config.json

check-asic-env:
	if [ ! -f "$(ASIC_CONFIG)" ]; then
	  echo "ERROR: no $(ASIC_CONFIG). Known ASIC targets: alu regfile dmem_sram (see asic/*/config.json)"
	  echo "  d_ff and dmem exist too, but each hits a known issue -- see docs/design-notes.md."
	  exit 1
	fi
	if [ ! -d "$(NIX_INSTALL_DIR)/var/nix" ]; then
	  echo "ERROR: Nix not found at $(NIX_INSTALL_DIR). See the OpenLane/Nix install steps in docs/design-notes.md."
	  exit 1
	fi
	if [ ! -d "$(OPENLANE2_DIR)" ]; then
	  echo "ERROR: openlane2 checkout not found at $(OPENLANE2_DIR)."
	  echo "  git clone https://github.com/efabless/openlane2 $(OPENLANE2_DIR)"
	  exit 1
	fi
	echo "check-asic-env: OK (TOP=$(TOP), OPENLANE2_DIR=$(OPENLANE2_DIR))"

asic: check-asic-env
	. "$(NIX_INSTALL_DIR)/var/nix/profiles/default/etc/profile.d/nix-daemon.sh"
	cd $(OPENLANE2_DIR)
	nix-shell --run "openlane $(CURDIR)/$(ASIC_CONFIG)"
	LATEST_RUN=$$(ls -td $(CURDIR)/$(ASIC_DIR)/runs/*/ | head -1)
	echo "GDS: $${LATEST_RUN}final/gds/$(TOP).gds"

clean:
	rm -rf build
