# iqnet: the command line tool

One program that configures the pluto-direct transceiver and receives and transmits I/Q: it reads
and sets the radio (`info`, `set`), records the RX stream into a file or a pipe (`rx`), plays a
file, a pipe or a generator (`tx`), and finds boards in the network (`scan`). It is built on the
C library `iqnet` (`SoapyPlutoPAPR/iqnet/iqnet.h`), which is linked into the program; `libiio` and
`libad9361` are loaded at run time, only for the radio settings.

> [!NOTE]
> Tested on Linux against the model of the board (`fake_board_server` and the fake libiio of
> `SoapyPlutoPAPR/test`), with the completion in real bash and zsh. The Windows build is cross
> compiled and checked under wine (help, completion output, `rx` to a file and to stdout, `tx`
> from a generator and from stdin, against the model of the board running on Linux).
>
> **Not tried yet:** the board itself, Windows itself (only wine), the MSYS2 build, and the
> PowerShell completion, which has never been run (it was written from the documentation and
> sources of PowerShell).

All commands are for the root of this repository. What is the same for all programs on the
computer (firewall, receive buffer, network) is in [docs/host.md](../../docs/host.md).

## Build

### Linux

You need CMake 3.22 or later, Ninja, a C and C++ compiler and libuv with its development files;
for the radio settings libiio 0.x and libad9361 at run time.

```bash
git submodule update --init SoapyPlutoPAPR host/iqnet/getopt-plus
cmake -G Ninja -S host/iqnet -B build/iqnet
cmake --build build/iqnet
ctest --test-dir build/iqnet --output-on-failure
```

The tests with the model of the board also need the headers of libiio and libad9361 (`iio.h`,
`ad9361.h`) and Python 3 with numpy; the tests of the completion need Python 3, bash and zsh.
What is missing is skipped.

Options of the build:

| Option | |
| --- | --- |
| `-DIQNET_USE_INSTALLED=ON` | link an installed `libiqnet` instead of its sources; searched in `CMAKE_PREFIX_PATH` and the system, or given with `IQNET_LIBRARY` and `IQNET_INCLUDE_DIR` |
| `-DLIBUV_SOURCE_DIR=...` | build libuv from these sources into the program |
| `-DIQNET_TOOL_BUILD_TESTS=OFF` | no tests |
| `-DIQNET_INSTALL_RUNTIME=OFF` | Windows: install only `iqnet.exe`, not the DLLs it needs (default ON) |
| `-DIQNET_RUNTIME_DIRS=...` | Windows: more folders with DLLs for the install, searched before the folder of the compiler |

### Windows: MSYS2 UCRT64

Install [MSYS2](https://www.msys2.org) and open "MSYS2 UCRT64".

```bash
pacman -S --needed git mingw-w64-ucrt-x86_64-{gcc,cmake,ninja,pkgconf,libuv,libiio,libad9361-iio}
git submodule update --init SoapyPlutoPAPR host/iqnet/getopt-plus
cmake -G Ninja -S host/iqnet -B build/iqnet-ucrt -DCMAKE_INSTALL_PREFIX=$MINGW_PREFIX
cmake --build build/iqnet-ucrt
cmake --install build/iqnet-ucrt
```

For the radio settings `iqnet.exe` loads `libiio.dll` and `libad9361.dll`, first from its own
folder, then from the `PATH`. `cmake --install` therefore puts them beside it, together with every
DLL that they and `iqnet.exe` need and that is not a part of Windows (libxml2, libusb, libuv,
winpthread, ...): the installed `bin` folder works on a PC without MSYS2. It looks for them in the
folder of the compiler (`/ucrt64/bin`). Installed into that folder itself, as above, nothing is
copied. To make a folder to take elsewhere:

```bash
cmake --install build/iqnet-ucrt --prefix ~/iqnet
```

Visual Studio cannot build it: getopt-plus needs `getopt_long()` of MinGW or glibc.

### Windows: cross build on Linux

With [zig](https://ziglang.org) 0.17 as the compiler, as for the library
([SoapyPlutoPAPR/docs/windows.md](../../SoapyPlutoPAPR/docs/windows.md)); libuv comes from its
sources:

```bash
git clone --depth 1 --branch v1.x https://github.com/libuv/libuv build/libuv-src
cmake -G Ninja -S host/iqnet -B build/iqnet-win \
      -DCMAKE_TOOLCHAIN_FILE=$PWD/SoapyPlutoPAPR/cmake/zig-mingw.cmake \
      -DLIBUV_SOURCE_DIR=$PWD/build/libuv-src
cmake --build build/iqnet-win
WINEDEBUG=-all ctest --test-dir build/iqnet-win --output-on-failure
```

The result is one `iqnet.exe` without other DLLs. Under wine only the tests without a board run.

## Install

```bash
cmake --install build/iqnet                         # to /usr/local, as root
cmake --install build/iqnet --prefix ~/.local       # for one user
```

| File | |
| --- | --- |
| `bin/iqnet` | the program |
| `share/bash-completion/completions/iqnet` | completion for bash |
| `share/zsh/site-functions/_iqnet` | completion for zsh |
| `share/iqnet/iqnet.ps1` | completion for PowerShell |
| `bin/*.dll` | Windows only: `libiio.dll`, `libad9361.dll` and the DLLs they and `iqnet.exe` need |

## Shell completion

Commands, options, their values (formats, channels, wave forms, shells, ...), files and host
names are completed. The scripts are small and the same for every program: they ask
`iqnet __complete`, so they never go out of date. Each one can also be printed with
`iqnet completion bash|zsh|powershell`.

**bash** (with the bash-completion package): the installed file is found by itself under `/usr`
and `/usr/local`; a recent bash-completion also looks in `~/.local/share/bash-completion`.
Otherwise, or without bash-completion, in `~/.bashrc`:

```bash
source <(iqnet completion bash)
```

**zsh**: the installed `_iqnet` is used if its directory is in `$fpath` (`/usr/share/zsh/...` and
usually `/usr/local/share/zsh/site-functions` are). For `~/.local`, in `~/.zshrc` before
`compinit`:

```zsh
fpath=(~/.local/share/zsh/site-functions $fpath)
```

or, after `compinit`:

```zsh
source <(iqnet completion zsh)
```

**PowerShell** 5.1 and 7, in `$PROFILE` (`notepad $PROFILE`):

```powershell
iqnet completion powershell | Out-String | Invoke-Expression
```

## Use

```
iqnet [--host ADDR] [--ctrl-port PORT] [--uri URI] [--no-radio] [-v] COMMAND [OPTIONS] [ARGS]
```

The board is `--host`, else the environment variable `IQNET_HOST`, else the only board that
`iqnet scan` finds; a board found twice (over Ethernet and over USB, with the same address or
serial number) counts once, and its address outside 192.168.2.0/24 is used. `iqnet --help`,
`iqnet COMMAND --help` and `iqnet help COMMAND` list everything. Options may also be written `--freq=433.92M`.

| Global option | |
| --- | --- |
| `-H, --host ADDR` | address or name of the board |
| `--ctrl-port PORT` | TCP port of `iqnetd` on the board, default 30433 |
| `--uri URI` | libiio context of the radio, default `ip:ADDR` |
| `--no-radio` | only stream: libiio is not used, the radio stays as it is |
| `-v, --verbose` | messages of the library; twice: debug |

**Numbers** take SI prefixes and an optional unit: `433.92M`, `433.92MHz`, `2.4G`, `250k`,
`1e6`. A small `m` would be milli and is refused. Counts take `k`, `M`, `G` (decimal) and `Ki`,
`Mi`, `Gi` (binary): `-n 2.5M`, `--buffer 256Mi`. Durations are seconds or have a unit:
`10`, `2.5s`, `500ms`, `2min`, `1h`.

**Exit status**: 0 done; 1 error (no board, busy, file); 2 wrong command line; 3 the transfer
is complete but samples were lost (RX) or the board ran dry or missed data (TX), unless
`--ignore-loss` is given. Ctrl+C ends `rx` and `tx` cleanly and counts as done; a second Ctrl+C
ends the program at once.

### info

The board, what its FPGA can do, the settings of both directions and their ranges:

```bash
iqnet --host 192.168.1.20 info
```

### set

Changes the radio without streaming; the direction is `rx` or `tx`. Gain and gain control go to
all channels unless `-c` says otherwise. The new settings are printed.

```bash
iqnet set rx -f 433.92M -r 2.5M -g 30            # 30 dB on both channels, gain control off
iqnet set rx -a slow -c B                          # gain control of channel B
iqnet set tx -f 915M -g 40,50                      # 40 dB on A, 50 dB on B
iqnet set rx --factor 4 -r 1M                      # AD9361 at 4 MSPS, decimation 4 in the FPGA
iqnet set tx -b 5M                                 # analog bandwidth; "-b auto" follows the rate
```

| Option | |
| --- | --- |
| `-f, --freq HZ` | centre frequency; both channels of a direction share it |
| `-r, --rate SPS` | samples per second on the computer; the AD9361 has one rate for RX and TX. Without `--factor` the smallest factor that can do it is taken |
| `-g, --gain DB[,DB]` | RX 0 to 71 dB, TX 0 to 89 dB (89 = full power); two values for A and B (`rx` and `tx` need `-c AB` for them). In RX it turns the gain control off |
| `-a, --agc MODE` | RX gain control: `off`, `slow`, `fast`, `hybrid` |
| `-b, --bandwidth HZ` | analog bandwidth, or `auto`: it follows the rate. A rate without `-b` sets `auto` |
| `--factor N` | decimation (RX) or interpolation (TX) in the FPGA: 1, 2, 4, 8 |
| `-c, --channels CH` | `A`, `B` or `AB` |

### rx

Records the RX stream into FILE, or to stdout with `-`. It takes the options of `set` (applied
before the start) and:

| Option | |
| --- | --- |
| `-c, --channels CH` | `A` (default), `B` or `AB`; with two channels the samples of A and B alternate in the file |
| `-F, --format FMT` | file format, see below; default from the extension of FILE, else `cs16` |
| `-w, --wire FMT` | samples in the network: `auto` (default: the best that fits 1 Gbit/s), `cs16`, `cs12`, `cs8`, or compressed `ad8-b32`, `ad6-b32` ([usage.md](../../docs/usage.md#compressed-formats)) |
| `-d, --duration TIME` | stop after this long (counted in samples, so exact). If the data stop, a warning comes after 3 s, and at 1.1 × TIME + 2 s it ends with exit status 1 |
| `-n, --samples N` | stop after N samples per channel |
| `-p, --payload BYTES` | I/Q bytes per datagram, multiple of 24, at most 8952 (jumbo frames); default 1440. Rounded down to what the format needs: 264 for `ad8-b32`, 600 for `ad6-b32` |
| `--jumbo` | jumbo frames: the same as `-p 8952`, rounded down to 8928 for two channels in CS12, 8712 in AD8 and 8400 in AD6. The MTU of 9000 has to be set on the computer and on every switch on the way ([usage.md](../../docs/usage.md#jumbo-frames)) |
| `-u, --port PORT` | local UDP port of the data, default 30432; 0 takes a free one |
| `--sigmf` | write SigMF metadata: `x.sigmf-data` gets `x.sigmf-meta`, any other name `NAME.sigmf-meta`, which names the data file in `core:dataset` |
| `--fill-gaps` | write zeros for lost samples, so the time in the file stays right |
| `--ignore-loss` | exit status 0 even if samples were lost |
| `--cs16-full` | `cs16` with full scale 32767 instead of 2047 |
| `--buffer BYTES` | memory between the network and the file, default 64Mi |
| `-q, --quiet` | no status line and no summary |

Once a second a status line on stderr shows the time, the samples, the rate, the lost samples and
how full the buffer is; at the end a summary. Lost data is reported with the number of samples and
gaps, and gives exit status 3.

```bash
iqnet rx -f 433.92M -r 2.5M -g 30 -d 10 capture.cs16
iqnet rx -f 100M -r 2.4M -F cf32 - | python3 my_receiver.py    # to a pipe
iqnet rx -f 2.4G -r 20M -c AB -F cf32 --sigmf -n 100M both.sigmf-data
iqnet rx -r 58M -w cs8 -F cs8 -d 60 /dev/shm/fast.cs8          # one channel, the highest rate of cs8
iqnet rx -r 61.44M -w ad6-b32 -d 5 /dev/shm/full.cs16          # compressed, the whole band
# TX looped back to RX by a cable while "iqnet tx -r 2M --wave pattern" plays:
iqnet rx -r 2M -F cs16 -n 1M loopback.cs16 && \
    python3 tezuka_fw/app/iqnet_rx/iqcmp.py check loopback.cs16 --mode cs16
```

### tx

Plays FILE, stdin with `-`, or a generator. It takes the options of `set` and:

| Option | |
| --- | --- |
| `-g, --gain DB[,DB]` | TX gain; **default 0 dB, the lowest power**. `keep` leaves the gain as it was set before (`iqnet set tx -g ...`) |
| `-c, --channels CH` | `A` (default), `B` or `AB`; with two channels the samples of A and B alternate in the file |
| `-F, --format FMT` | file format, see below; default from the extension of FILE, else `cs16`. For `x.sigmf-data` the SigMF metadata tells it (`x.sigmf-meta` or `x.sigmf-data.sigmf-meta`) |
| `-w, --wire FMT` | as in `rx` |
| `-W, --wave WAVE` | generator instead of a file: `tone`, or `pattern` |
| `-t, --tone HZ[,HZ]` | tone offset from the centre; default rate/64, and for B the negative of A |
| `-A, --amplitude A` | tone, 0 to 1 of full scale; default 0.5 |
| `-l, --loop` | play the file again and again (until `-d`, `-n` or Ctrl+C) |
| `--repeat N` | play the file N times |
| `-d, --duration TIME`, `-n, --samples N` | stop after so long or so many samples per channel; a generator runs until Ctrl+C without them. A board that plays nothing for 2 s while data wait ends `tx` with exit status 1 |
| `-p, --payload BYTES`, `--jumbo` | as in `rx` |
| `--start-level BYTES` | bytes in the FIFO of the board before it starts to play; default half of it |
| `--ignore-loss` | exit status 0 even after an underflow or lost datagrams |
| `--buffer BYTES`, `-q, --quiet` | as in `rx` |

At the end the burst is closed (end of burst), played to its end, and the counters of the board
are printed: underflows, datagrams missed, late, without room, bad. Any of them gives exit
status 3.

The generators are those of `iqnet_tx -w tone|pattern`, sample for sample: the values are made
at the resolution of the wire format in use (16, 12 or 8 bit). The pattern makes every sample
unique, so `iqcmp.py check` finds every lost, repeated or changed sample in a loopback capture.

```bash
iqnet tx -f 433.92M -r 2.5M -g 20 capture.cs16
iqnet tx -f 433.92M -r 2.5M -g 20 --repeat 3 capture.cs16
some_modulator | iqnet tx -f 915M -r 1M -g 30 -F cf32 -
iqnet tx -f 2.4G -r 10M --wave tone --tone 1M -g 10 -d 30
iqnet tx -r 2M --wave pattern -w cs8 -c AB -n 10M
```

### scan

Looks for boards in the network (mDNS, through libiio) and prints address, URI and description:

```bash
iqnet scan
```

### completion

Prints the completion script of a shell, see [Shell completion](#shell-completion):

```bash
iqnet completion bash
```

## File formats

Samples are I/Q pairs, little endian. The full scale is that of `iqnet.h`.

| Format | Bytes per sample | Full scale RX | Full scale TX | SigMF |
| --- | --- | --- | --- | --- |
| `cs16` | 4: int16 I, Q | 2047 (12 bit in the low end), 32767 with `--cs16-full` | 32767 | `ci16_le` |
| `cs8` | 2: int8 I, Q | 127 | 127 | `ci8` |
| `cu8` | 2: uint8 I, Q, zero at 128 (as rtl_sdr) | 127 | 127 | `cu8` |
| `cf32` | 8: float32 I, Q | 1.0 | 1.0 | `cf32_le` |
| `cs12` | 3: `I[7:0]`, `Q[3:0] I[11:8]`, `Q[11:4]` | 2047 | 2047 | none |

The extension of the file chooses the format when `-F` is not given: `.cs16`, `.sc16`, `.ci16`,
`.cs8`, `.sc8`, `.ci8`, `.cu8`, `.cf32`, `.fc32`, `.cfile`, `.cs12`. Note that a `cs16` capture
plays 16 times quieter than it was received unless it was made with `--cs16-full`.

## Throughput

Measured on Linux (32 cores, other builds running) against the model of the board on the same
computer, so the network is the loopback interface, not Ethernet; 5 or 10 s each, no sample lost:

| Command | CPU time of iqnet (user + system) per second |
| --- | --- |
| `rx -r 58M -w cs8 -F cs8` to `/dev/null` | 0.10 s |
| `rx -r 58M -w cs8 -F cs8` to a file on tmpfs | 0.12 s |
| `rx -r 58M -w cs8 -F cu8` to tmpfs | 0.13 s |
| `rx -r 29M -w cs8 -c AB -F cs8` to `/dev/null` | 0.16 s |
| `rx -r 30.72M -w cs16 -F cs16` to tmpfs | 0.17 s |
| `rx -r 29M -w cs8 -c AB -F cf32` to tmpfs (464 MB/s) | 0.34 s |
| `rx -r 30.72M -w cs16 -F cf32` to tmpfs | 0.21 s |
| `tx -r 58M -w cs8 -F cs8` from tmpfs | 0.11 s |
| `tx -r 58M -w cs8 -F cs8 -` from a pipe | 0.13 s |
| `tx -r 58M -w cs8 --wave tone` | 0.14 s |

RX reads the stream in pieces of about 2 MiB per channel (`min_samples` of `iqnet_rx_read()`), and
a second thread puts them into the order of the file and writes them; between the two are 64 MiB
(`--buffer`), so a disk that stalls for a moment loses nothing. TX reads the file ahead in the
same way. Under a heavy load of the computer the model of the board itself fell behind a few
times and reported underflows; that says nothing about the board.

## Tests

`ctest --test-dir build/iqnet` runs:

- `iqnet.unit`: numbers, file formats, generators;
- `iqnet.cli.*`: help, errors of the command line, completion, without a board (also under
  wine);
- `iqnet.board.*`: every command against `fake_board_server` and the fake libiio, built here
  from `SoapyPlutoPAPR/test`: `info` and `set` and what they write into the state of the fake
  AD9361, `rx` of every format and channel set to files and stdout with duration and sample
  count, SigMF, lost data and its exit status, `tx` from files, stdin and both generators bit
  for bit as the model plays them (the pattern also through `iqcmp.py check`), underflows, the
  safe TX gain, no board, a busy board, a board without TX, and Ctrl+C;
- `iqnet.completion.bash`, `iqnet.completion.zsh`: the completion of this `iqnet`, typed with TAB
  into an interactive bash and zsh under a pseudo terminal (`test/test_completion.py`): commands,
  global and command options, short and long, `--opt=value`, values with their descriptions,
  numbers (nothing offered), files (with blanks, quoted, in directories, under `~`, after `--`),
  host names, options already given, the cursor inside a word. bash once with the script of
  `iqnet completion bash` and once with the installed file found by the bash-completion package;
  zsh once with the installed `_iqnet` in `$fpath` and once with `iqnet completion zsh` sourced;
- `complete.*`: the completion module on its own, see [complete/README.md](complete/README.md).
