# pluto-direct

Turns the **PlutoSky R2** SDR (Zynq-7020 + AD9361) into a pure network transceiver. I/Q samples go
straight between Gigabit Ethernet and the radio through the FPGA, in both directions at once. The
CPU of the board only sets things up and never touches a sample.

![Spectrum of 61 MSPS noise sent by the board, received with a HackRF](docs/img/noise61.png)

*Noise sent at 61 MSPS in CS8 and received over the air with a HackRF: about 52 MHz wide at −3 dB.*

## What it does

| | Receive | Transmit |
|---|---|---|
| Sample formats on the wire | CS16, CS12, CS8, AD8, AD6 | CS16, CS12, CS8, AD8, AD6 |
| Channels | 1, 2 or both | 1, 2 or both |
| Rate change in the FPGA | decimation ×1, ×2, ×4, ×8 | interpolation ×1, ×2, ×4, ×8 |
| Buffer in the FPGA | 32 KiB | 256 KiB |

- Fills a gigabit link in both directions at the same time: 117.65 MB/s received and 118.27 MB/s
  sent, with no datagram lost (measured, see [results](docs/results.md)).
- Up to 39 MSPS with full 12-bit samples, or 61 MSPS in CS8 with jumbo frames.
- [Compressed formats](docs/usage.md#compressed-formats) AD8 and AD6 (ADLNS), encoded and decoded in
  the FPGA: less noise than CS8 at the same rate, or 61.44 MSPS without jumbo frames (tested in
  simulation, not on the board yet).
- Works directly with [GNU Radio](host/gnuradio/README.md), [SDR++](host/sdrpp/README.md) and
  [URH](host/urh/README.md), and through SoapySDR with [Gqrx](host/gqrx/README.md) and many more.
- Lost packets become silence of the same length, so the signal never shifts in time.

```mermaid
flowchart LR
  PC["Computer<br/>GNU Radio, SDR++,<br/>URH, SoapySDR"] <-- "I/Q over UDP" --> FPGA["FPGA<br/>pluto_direct"]
  FPGA <--> RF["AD9361"]
  PC -- "control over TCP" --> CPU["ARM<br/>Linux, iqnetd"]
  CPU -- "start, stop, counters" --> FPGA
```

## Getting started

You need a PlutoSky R2, a spare SD card, a gigabit network, Vivado 2026.1, and what
[Buildroot](https://buildroot.org/downloads/manual/manual.html#requirement) asks for.

> [!CAUTION]
> Ethernet on this board runs through the FPGA. Keep a copy of your SD card: if a bitstream does
> not work, the network is gone and the card is the only way back.

```bash
git clone --recursive https://github.com/Dmytro-K/pluto-direct.git
cd pluto-direct
echo 'VIVADO_DIR := /opt/Xilinx/2026.1/Vivado' > local.mk   # only if vivado is not in PATH
make sdcard
```

Copy everything from `build/sdcard/` to a FAT32 card and boot the board from it. Later updates go
over the network: `make flash IP=<board address>`.

On the computer, build and install the SoapySDR module (it needs the development files of
SoapySDR, libuv, libiio and libad9361):

```bash
make soapy && sudo cmake --install build/soapy && sudo ldconfig
```

```bash
SoapySDRUtil --args="driver=tezuka,hostname=<board address>,tezuka_transport=udp,tezuka_udp_path=pl,tezuka_format=CS12" --rate=30e6 --direction=RX
```

GNU Radio, SDR++ and URH have their own way in, without SoapySDR. [host.md](docs/host.md) shows it,
for Linux and for Windows. For the command line there is `iqnet`, which sets the radio, receives
and transmits:

```bash
make iqnet && sudo cmake --install build/iqnet
```

```bash
iqnet --host <board address> rx -f 433.92M -r 2.5M -d 10 capture.cs16
```

Before you transmit, connect a load or an antenna you may use, and turn the output down. Never
connect the output to another receiver without an attenuator. You are responsible for following
the radio rules of your country.

## Layout

| Path | What it is |
|---|---|
| `hdl/` | the FPGA design in SystemVerilog, its testbenches, constraints and Tcl build |
| `tezuka_fw/` | firmware (submodule, fork of [F5OEO/tezuka_fw](https://github.com/F5OEO/tezuka_fw)): kernel driver `iqnet`, daemon `iqnetd`, test tools `iqnet_rx` and `iqnet_tx`, board `plutodirect` |
| `SoapyPlutoPAPR/` | SoapySDR module and the C library `iqnet` (submodule, fork of [F5OEO/SoapyPlutoPAPR](https://github.com/F5OEO/SoapyPlutoPAPR)) |
| `host/` | blocks for GNU Radio, module for SDR++, device for URH, command line tool `iqnet` |
| `docs/` | documentation |
| `Makefile` | builds and tests everything, see `make help` |

## Documentation

- [usage.md](docs/usage.md): installation, SoapySDR, jumbo frames, checks, troubleshooting
- [host.md](docs/host.md): GNU Radio, SDR++, URH, and Windows
- [host/iqnet](host/iqnet/README.md): `iqnet`, one command line tool to set the radio, receive and
  transmit, with shell completion
- [results.md](docs/results.md): what has been measured on the board, and what has not yet
- [hdl.md](docs/hdl.md): building and changing the FPGA design
- [design.md](docs/design.md): data path, wire format, registers, control protocol

## Tests

```bash
make test && make lint   # simulation of the FPGA design, needs Verilator 5
make check               # board daemon and host software against a model of the board
make check-iqnet         # only iqnet and its completion in bash and zsh
```

## License

BSD 2-Clause, see [LICENSE](LICENSE). A few files derived from maia-hdl are MIT, and the submodules
have their own licenses (GPL-3.0, LGPL-2.1 and others). [NOTICE.md](NOTICE.md) lists them and says
what to do when you pass on a bitstream, an SD card image or a board.

Built on the work of [Tezuka](https://github.com/F5OEO/tezuka_fw),
[Maia SDR](https://github.com/maia-sdr/maia-sdr), [Analog Devices](https://github.com/analogdevicesinc/hdl)
and [SoapyPlutoSDR](https://github.com/pothosware/SoapyPlutoSDR). Not affiliated with any of them.
