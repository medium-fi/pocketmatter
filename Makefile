# make         Build and package the core in build/release/.
# make project Prepare build/project/ap_core.qpf for the Quartus GUI.
# make package Repackage a verified fit after a menu or help edit.
# make verify  Check the release safeguards against a successful build.
# make test    Run memory, controls and A/V checks offline.
# make test LONG=1    Check both SDRAM recovery taps, Whirlpool and slow motion.
#
# Git, tar, Python 3.10+ and Quartus Prime Lite 18.1.1 with Cyclone V support.
# The simulator only needs Python, Verilator 5 and a C++17 compiler.
PYTHON ?= python3
PROJECT := build/project
FIT ?= $(PROJECT)/output_files
SIM := verilator --cc --exe --build -j 4 -Wno-WIDTH -CFLAGS "-std=c++17 -UNDEBUG"

.PHONY: all project roms package verify test
all:
	$(PYTHON) fpga/project.py --build

project:
	$(PYTHON) fpga/project.py

roms:
	mkdir -p build/roms
	cd build/roms && $(PYTHON) ../../fpga/tables.py

package:
	$(PYTHON) fpga/package.py "$(FIT)"

verify:
	$(PYTHON) tests/release.py "$(FIT)"

test: roms
	$(SIM) --top store --Mdir build/memory rtl/store.sv rtl/mobile.sv "$(CURDIR)/tests/memory.cpp"
	build/memory/Vstore
	$(SIM) --top playback --Mdir build/controls rtl/playback.sv "$(CURDIR)/tests/playback.cpp"
	build/controls/Vplayback
	$(SIM) --top matter --Mdir build/tank rtl/*.sv "$(CURDIR)/tests/tank.cpp"
	cd build/roms && ../tank/Vmatter $(if $(filter 1,$(LONG)),long)
