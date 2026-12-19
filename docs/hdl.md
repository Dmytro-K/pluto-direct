# Building and changing the HDL

The FPGA code of this project is SystemVerilog. Tcl scripts create the Vivado project from scratch, and the `Makefile` in the root runs everything. [design.md](design.md) describes the structure of the core, the registers and the module ports.

## Layout

| Path | What it is |
|---|---|
| `hdl/rtl/` | the core `pluto_direct.sv`, its modules `pd_*.sv`, the board top `system_top.sv`, control of the ADF4001 |
| `hdl/tb/` | testbenches that check their own results |
| `hdl/tcl/` | packaging of the ADI cores, block design, PS7, synthesis and implementation |
| `hdl/constr/` | pins, clocks, constraints for clock domain crossings |
| `hdl/adi-hdl/` | submodule of ADI HDL. Never changed: the build works on a copy |

## What you need

- **Vivado 2026.1.** If `vivado` is not in `PATH`, set the path once in `local.mk`, which git ignores:

  ```make
  VIVADO_DIR := /opt/Xilinx/2026.1/Vivado
  ```

- **Verilator 5** for simulation (tested with 5.054).
- For the firmware, everything [Buildroot](https://buildroot.org/downloads/manual/manual.html#requirement) asks for, plus `jq`, `zip` and about 10 GB of disk space. `make firmware` downloads Buildroot itself on the first run.

## Workflow

1. Change a module in `hdl/rtl/` and its testbench in `hdl/tb/`.
2. Check that one module: `make test TB=tb_tx_frontend`.
3. Check everything: `make test && make lint`.
4. Build the bitstream: `make bitstream`. The reports go to `build/reports/`. Do not edit the sources while it runs, Vivado then takes its own results for out of date.
5. Build the firmware and update the board: `make firmware && make flash IP=<address>`.

A new `.sv` file in `hdl/rtl/` becomes part of simulation and synthesis by itself.

The bitstream build stops with an error if timing is not met, nets are unrouted, or a signal crosses between clocks around `pd_sync`, `pd_pulse_sync`, `pd_bus_cdc` and `pd_afifo`.

To look at the project in the GUI, open `build/vivado/pluto_direct.xpr`. Changes made in the GUI are gone after the next build: move them to `hdl/tcl/`.

## When a new FSBL is needed

Only if you change the PS7 settings in `hdl/tcl/ps7.tcl` (DDR, MIO, FCLK frequencies). The firmware uses a ready `fsbl.elf` that was generated from exactly these parameters.
