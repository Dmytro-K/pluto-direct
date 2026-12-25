# pluto-direct: FPGA bitstream, firmware and host software of the transceiver.
#
#   make bitstream         Vivado: pluto_direct.xsa, pluto_direct_top.bin and reports/
#   make test [TB=tb_x]    simulate the testbenches of hdl/tb (Verilator)
#   make lint [TOP=x]      Verilator lint of the synthesisable sources
#   make firmware          SD card images with this bitstream (tezuka_fw, board plutodirect)
#   make sdcard            the firmware and everything for a new SD card, in build/sdcard
#   make flash IP=<addr>   copy the images to the running board, select the bitstream, reboot
#   make soapy             host SoapySDR module (driver=tezuka) and the library libiqnet
#   make wheels            packages for GNU Radio and URH, in build/dist
#   make sdrpp             module for SDR++
#   make iqnet             command line tool iqnet, with bash, zsh and PowerShell completion
#   make tools             host test tools: iqnet_rx, iqnet_tx
#   make check             tests of the board daemon and of the host software, on this PC
#   make clean             remove build/
#
# Variables, on the command line or in local.mk (not tracked by git):
#   VIVADO_DIR   Vivado 2026.1 installation, e.g. /opt/Xilinx/2026.1/Vivado
#                (default: the one whose vivado is in PATH)
#   VIVADO_JOBS  parallel Vivado runs (default 16)
#   PYTHON       Python of GNU Radio and URH (default python3)
#   SDRPP_SRC    source tree of SDR++ (default: CMake clones it into build/sdrpp/thirdparty)
#   IQNET_PREFIX install prefix of iqnet (default /usr/local)
#   SD_DIR       where make sdcard puts the files (default build/sdcard)

-include local.mk

HDL := hdl
BUILD := build

VERILATOR ?= verilator
RTL_PKG := $(HDL)/rtl/pd_pkg.sv $(HDL)/rtl/pd_adlns_pkg.sv
# system_top is board glue around the block design; it is checked by Vivado
RTL := $(RTL_PKG) $(filter-out $(RTL_PKG) $(HDL)/rtl/system_top.sv,$(sort $(wildcard $(HDL)/rtl/*.sv)))
TBS := $(sort $(basename $(notdir $(wildcard $(HDL)/tb/tb_*.sv))))
TB ?= $(TBS)

.PHONY: help bitstream test lint firmware sdcard flash soapy wheels sdrpp iqnet tools \
	check check-sdrpp check-iqnet clean
.DEFAULT_GOAL := help
.DELETE_ON_ERROR:

help:
	@sed -n '/^# Var/q; s/^#   \(make.*\)/  \1/p' Makefile

# --- Bitstream ---

VIVADO_DIR ?= $(patsubst %/bin/vivado,%,$(realpath $(shell command -v vivado)))
VIVADO_JOBS ?= 16

VIVADO := $(VIVADO_DIR)/bin/vivado
BOOTGEN := $(VIVADO_DIR)/bin/bootgen
XSA := $(BUILD)/pluto_direct.xsa
BIN := $(BUILD)/pluto_direct_top.bin
ADI := $(HDL)/adi-hdl
ADI_COPY := $(BUILD)/adi-hdl
ADI_STAMP := $(BUILD)/adi-hdl.stamp
SYNTH_RTL ?= $(wildcard $(HDL)/rtl/*.sv)

# What tcl/package_ips.tcl copies; a change there repackages the ADI cores.
ADI_PARTS := scripts projects/scripts library/scripts library/common library/interfaces \
	library/xilinx/common library/xilinx/util_clkdiv library/util_cdc library/util_axis_fifo \
	library/axi_dmac library/axi_ad9361 library/util_wfifo library/util_rfifo library/util_pack
ADI_SRCS := $(shell find $(addprefix $(ADI)/,$(ADI_PARTS)) -type f 2>/dev/null)

# $(call vivado,script,arguments). Vivado drops .Xil and journals into its working directory,
# hence the cd and the absolute paths.
define vivado
	@test -x "$(VIVADO)" || { echo "Vivado not found: set VIVADO_DIR, see make help"; exit 1; }
	@mkdir -p $(BUILD)/log
	@echo "vivado $(1).tcl, log: $(BUILD)/log/$(1).log"
	@cd $(BUILD)/log && "$(VIVADO)" -mode batch -notrace -nojournal -log $(1).log \
		-source $(abspath $(HDL)/tcl/$(1).tcl) -tclargs $(2) > $(1).out 2>&1 \
		|| { grep -E '^ERROR|^pluto-direct' $(1).out; tail -n 5 $(1).out; exit 1; }
endef

bitstream: $(XSA) $(BIN)

$(ADI_STAMP): $(ADI_SRCS) $(HDL)/tcl/package_ips.tcl
	@test -f $(ADI)/scripts/adi_env.tcl || \
		{ echo "$(ADI) is empty: git submodule update --init $(ADI)"; exit 1; }
	$(call vivado,package_ips,$(abspath $(ADI)) $(abspath $(ADI_COPY)))
	@touch $@

$(XSA): $(ADI_STAMP) $(SYNTH_RTL) $(wildcard $(HDL)/constr/*.xdc) \
		$(filter-out %/package_ips.tcl,$(wildcard $(HDL)/tcl/*.tcl))
	$(call vivado,build,$(abspath $(BUILD) $(ADI_COPY)/library $(BUILD)/ipcache) $(VIVADO_JOBS) \
		$(abspath $(SYNTH_RTL)))
	@grep '^INFO: pluto-direct' $(BUILD)/log/build.log
	@echo "critical warnings: $$(cat $(BUILD)/log/build.log \
		$(BUILD)/vivado/pluto_direct.runs/*/runme.log | grep '^CRITICAL WARNING' | sort -u | wc -l)"

# Raw configuration data for "fpga load" of U-Boot
$(BIN): $(XSA)
	@mkdir -p $(BUILD)/bin
	@unzip -p $(XSA) system_top.bit > $(BUILD)/bin/pluto_direct.bit
	@echo "img : { $(BUILD)/bin/pluto_direct.bit }" > $(BUILD)/bin/pluto_direct.bif
	@"$(BOOTGEN)" -image $(BUILD)/bin/pluto_direct.bif -process_bitstream bin -arch zynq -w \
		-o i $(BUILD)/bin/pluto_direct.bit.bin > $(BUILD)/log/bootgen.log \
		|| { cat $(BUILD)/log/bootgen.log; exit 1; }
	@cp $(BUILD)/bin/pluto_direct.bit.bin $@
	@ls -l $(XSA) $@

# --- Simulation and lint ---

test: $(addprefix sim-,$(TB))

# A testbench that needs more than rtl/*.sv lists extra Verilator arguments in tb/<name>.f
# (paths relative to the repository root).
.PHONY: $(addprefix sim-,$(TBS))
$(addprefix sim-,$(TBS)): sim-%:
	@mkdir -p $(BUILD)/sim/$*
	@$(VERILATOR) --binary --timing --assert -j 4 -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
		--Mdir $(BUILD)/sim/$* --top-module $* $(if $(wildcard $(HDL)/tb/$*.f),-f $(HDL)/tb/$*.f) \
		$(RTL) $(HDL)/tb/$*.sv > $(BUILD)/sim/$*/build.log 2>&1 || { cat $(BUILD)/sim/$*/build.log; exit 1; }
	@$(BUILD)/sim/$*/V$* +verilator+rand+reset+2 || { echo "FAIL $*"; exit 1; }

LINT_TOPS = $(or $(TOP),pluto_direct adf4001_init adf4001_refdet)

lint:
	@for top in $(LINT_TOPS); do \
		$(VERILATOR) --lint-only -Wall -Wno-PROCASSINIT -Wno-DECLFILENAME --timing --quiet \
			--top-module $$top $(RTL) || exit 1; \
	done

# --- Firmware ---

FW := tezuka_fw
BOARD := plutodirect
FW_XSA := $(FW)/board/tezuka/$(BOARD)/bitstream/pluto_direct.xsa
FW_JOBS ?= $(shell nproc)

# The bitstream is read from this file on every build. Buildroot does not track the sources of the
# local packages and of the device tree, so these are built again in an existing output.
firmware: bitstream
	@mkdir -p $(dir $(FW_XSA))
	@cmp -s $(XSA) $(FW_XSA) || cp $(XSA) $(FW_XSA)
	@if [ -f $(FW)/output/$(BOARD)/.config ]; then \
		env -u LD_LIBRARY_PATH BR2_EXTERNAL=$(abspath $(FW)) \
			$(MAKE) -C $(FW)/buildroot O=$(abspath $(FW))/output/$(BOARD) \
			iqnet-kmod-dirclean iqnetd-dirclean linux-dirclean; \
	fi
	@test -d $(FW)/buildroot || { cd $(FW) && ./getbuildroot.sh; }
	cd $(FW) && ./build.sh -j$(FW_JOBS) $(BOARD)

# The kernel and device tree of this firmware need this bitstream, so it is copied under its own
# name and selected in /boot/uEnv.txt. The stock system_top.bin stays on the card.
BITSTREAM ?= pluto_direct_top.bin
SSH_USER ?= root
REBOOT ?= 1

# U-Boot strips the second channel from the device tree unless mode=2r2t is set, and the flash
# target of tezuka_fw does not copy uEnv.txt, so the mode is set in the one on the card.
define FLASH_REMOTE
grep "^mode=" /boot/uEnv.txt | tail -n 1 | grep -q 2r2t || \
	{ sed -i "/^mode=/d" /boot/uEnv.txt && printf "\nmode=2r2t\n" >> /boot/uEnv.txt; } && \
	sync$(if $(filter 1,$(REBOOT)), && reboot)
endef

# Everything for a new card with one FAT32 partition, set up as make flash leaves a card: this
# bitstream selected and both channels on. Files already in SD_DIR are overwritten, not removed.
SD_DIR ?= $(BUILD)/sdcard
SD_IMAGES := $(FW)/output/$(BOARD)/images/sdimg

sdcard: firmware
	@test -f $(SD_IMAGES)/$(BITSTREAM) || { echo "$(SD_IMAGES)/$(BITSTREAM) is missing"; exit 1; }
	mkdir -p $(SD_DIR)
	cp -r $(SD_IMAGES)/. $(SD_DIR)/
	sed -i -e 's/^bitstream_image=.*/bitstream_image=$(BITSTREAM)/' -e '/^mode=/d' \
		$(SD_DIR)/uEnv.txt
	printf '\nmode=2r2t\n' >> $(SD_DIR)/uEnv.txt
	@echo "copy everything in $(SD_DIR) to the card"

flash:
	$(MAKE) -C $(FW) flash BOARD=$(BOARD) BITSTREAMS="pluto_direct_top.bin" EXTRA_BITSTREAMS= \
		BITSTREAM="$(BITSTREAM)" REBOOT=0 $(if $(IP),IP="$(IP)")
	ssh $(SSH_USER)@$(IP) '$(FLASH_REMOTE)'

# --- Host ---

SOAPY_BUILD := $(BUILD)/soapy
SOAPY_PREFIX ?= /usr/local

soapy:
	cmake -S SoapyPlutoPAPR -B $(SOAPY_BUILD) -DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX=$(SOAPY_PREFIX)
	cmake --build $(SOAPY_BUILD) -j
	@echo "install: sudo cmake --install $(SOAPY_BUILD) && sudo ldconfig"

PYTHON ?= python3
DIST := $(BUILD)/dist

wheels: soapy
	$(PYTHON) host/mkwheel.py -o $(DIST) $(SOAPY_BUILD)/iqnet/libiqnet.so.1
	@echo "install: $(PYTHON) -m pip install --user --break-system-packages <wheel>"
	@echo "then for GNU Radio: $(PYTHON) -m gr_iqnet install, and for URH: urh-pluto-direct"

# CMake clones the sources of SDR++ and libuv into the build directory unless SDRPP_SRC is set.
# Only the headers of SDR++ are used. They have to fit the installed SDR++.
SDRPP_SRC ?=
SDRPP_BUILD := $(BUILD)/sdrpp
SDRPP_SOURCE = $(if $(SDRPP_SRC),-DSDRPP_SOURCE_DIR=$(abspath $(SDRPP_SRC)))

sdrpp:
	cmake -S host/sdrpp -B $(SDRPP_BUILD) $(SDRPP_SOURCE)
	cmake --build $(SDRPP_BUILD) -j
	@echo "install: cmake --build $(SDRPP_BUILD) --target install_module (SDR++ closed)"

IQNET_BUILD := $(BUILD)/iqnet
IQNET_PREFIX ?= /usr/local

iqnet:
	cmake -G Ninja -S host/iqnet -B $(IQNET_BUILD) -DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX=$(IQNET_PREFIX)
	cmake --build $(IQNET_BUILD)
	@echo "install: sudo cmake --install $(IQNET_BUILD)  (or add --prefix ~/.local, without sudo)"

check-iqnet: iqnet
	ctest --test-dir $(IQNET_BUILD) --output-on-failure

TOOL_DIRS = $(patsubst %/Makefile,%,$(wildcard $(FW)/app/iqnet_*/Makefile))

tools:
	@for dir in $(TOOL_DIRS); do $(MAKE) -C $$dir || exit 1; done

check:
	$(MAKE) -C $(FW)/package/iqnetd/test check
	cmake -S SoapyPlutoPAPR -B $(BUILD)/soapy-test -DTEZUKA_BUILD_TESTS=ON
	cmake --build $(BUILD)/soapy-test -j
	ctest --test-dir $(BUILD)/soapy-test --output-on-failure
	$(PYTHON) -m pytest -q -p no:cacheprovider host/tests
	$(PYTHON) -m pytest -q -p no:cacheprovider host/gnuradio/tests
	$(PYTHON) -m pytest -q -p no:cacheprovider host/urh/tests
	$(MAKE) check-iqnet
	$(MAKE) check-sdrpp

check-sdrpp:
	cmake -S host/sdrpp -B $(BUILD)/sdrpp-test $(SDRPP_SOURCE) \
		-DIQNET_BUILD=$(abspath $(BUILD)/soapy-test) -DPLUTO_DIRECT_BUILD_TESTS=ON
	cmake --build $(BUILD)/sdrpp-test -j
	ctest --test-dir $(BUILD)/sdrpp-test --output-on-failure

clean:
	rm -rf $(BUILD)
