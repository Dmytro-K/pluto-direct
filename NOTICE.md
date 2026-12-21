# Licenses and third-party parts

The code of this repository is under the BSD 2-Clause license, see [LICENSE](LICENSE), except for
the files below. The submodules are separate projects with their own licenses.

## Files derived from maia-hdl (MIT)

| File | Derived from |
|---|---|
| `hdl/rtl/adf4001_refdet.sv` | 10 MHz reference detector of the PlutoSky R2 project |
| `hdl/rtl/pd_iq_pack.sv` | CS8/CS12 packer and CS12 sync framer |
| `hdl/rtl/system_top.sv`, `hdl/constr/system_constr.xdc` | board files of PlutoSky R2 |
| `hdl/tcl/system_bd.tcl`, `hdl/tcl/ps7.tcl`, `hdl/tcl/hold_fix.tcl` | block design scripts |

They come from the [F5OEO fork of maia-sdr](https://github.com/F5OEO/maia-sdr) (directory
`maia-hdl`, branch `refactor`) and its contributors, and stay under the license of that directory:

> Copyright (c) 2022-2024 Daniel Estevez <daniel@destevez.net>
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
> associated documentation files (the "Software"), to deal in the Software without restriction,
> including without limitation the rights to use, copy, modify, merge, publish, distribute,
> sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or
> substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
> NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
> NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
> DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT
> OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## Submodules

| Path | License |
|---|---|
| `tezuka_fw` | GPL-3.0; the kernel module and the kernel patches are GPL-2.0, `iqnetd` and the `iqnet_*` tools are MIT |
| `SoapyPlutoPAPR` | LGPL-2.1; new files, among them all of `iqnet/` and `test/`, are MIT |
| `hdl/adi-hdl` | per file. The cores used here offer a choice of GPL-2.0 or the ADI BSD license |

## Passing on a bitstream, an image or a board

- **Bitstream.** It contains cores of Analog Devices. Under the ADI BSD license it may be passed on
  without further conditions on the source, as long as it runs on or with an Analog Devices part,
  which the AD9361 is, and its
  [notice](https://github.com/analogdevicesinc/hdl/blob/main/LICENSE_ADIBSD) goes with it.
- **SD card images and boards.** They contain Linux, U-Boot, BusyBox and other GPL programs.
  Whoever gets them is entitled to the matching source code: give the exact commit of this
  repository and its submodules, and an offer to supply the source on request. Buildroot collects
  the sources and licenses of all packages with `legal-info`:

  ```bash
  make -C tezuka_fw/buildroot BR2_EXTERNAL=$PWD/tezuka_fw O=$PWD/tezuka_fw/output/plutodirect legal-info
  ```

- **Host software.** The code in `host/` is under the BSD 2-Clause license and contains none of
  GNU Radio, SDR++ or URH. What is built from it may contain more:
  - The packages for GNU Radio and URH contain the library `iqnet` (MIT). The ones for Windows also
    have libuv (MIT) inside, and beside it libiio and libad9361 (LGPL-2.1) with the libraries these
    need. Add their license texts: `host/mkwheel.py --license NAME=FILE`.
  - The module for SDR++ is built with parts of SDR++, so the binary is under GPL-3.0.
  - The tool `iqnet` contains the library `iqnet` and libuv (both MIT) and
    [getopt-plus](https://github.com/Dmytro-K/getopt-plus) (BSD 2-Clause). It loads libiio and
    libad9361 at run time. On Windows `cmake --install` puts them (LGPL-2.1) beside it with the
    DLLs they need; whoever passes that folder on adds their license texts.

This is a summary, not legal advice.
