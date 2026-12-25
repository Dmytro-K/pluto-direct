# Programs on the computer

The board works with GNU Radio, SDR++ and URH directly, and with every other program through SoapySDR. This page has what they share. Each program has its own page:

| Program | Receive | Transmit | Page |
|---|---|---|---|
| GNU Radio 3.10 | yes | yes | [host/gnuradio](../host/gnuradio/README.md) |
| SDR++ | yes | SDR++ cannot | [host/sdrpp](../host/sdrpp/README.md) |
| URH 2.10 | yes | yes | [host/urh](../host/urh/README.md) |
| Gqrx | yes | Gqrx cannot | [host/gqrx](../host/gqrx/README.md) |
| any program with SoapySDR | yes | yes | [usage.md](usage.md#running-with-soapysdr) |
| the command line, `iqnet` | yes | yes | [host/iqnet](../host/iqnet/README.md) |
| your own, in C or Python | yes | yes | [iqnet.h](https://github.com/Dmytro-K/SoapyPlutoPAPR/blob/master/iqnet/iqnet.h) |

> [!NOTE]
> The layers for GNU Radio, SDR++ and URH, and the SoapySDR module in Gqrx, were tested on Linux against a model of the board. They were not tried with the board yet. On Windows nothing has been run yet, only the library and its tests under wine.

## How it fits together

```mermaid
flowchart TB
  GR["GNU Radio blocks<br/>(Python)"] --> API
  URH["URH device<br/>(Python)"] --> API
  SDRPP["SDR++ module<br/>(C++)"] --> API
  API["iqnet.h, plain C<br/>libiqnet.so.1 or iqnet.dll"] --> CORE
  GQRX["Gqrx<br/>(gr-osmosdr)"] --> SOAPY
  SOAPY["SoapySDR module<br/>driver=tezuka"] --> CORE
  CORE["core: streams, sample conversion,<br/>control of the AD9361"] --> UV["libuv"]
  CORE --> IIO["libiio, libad9361"]
  UV <-- "I/Q over UDP, control over TCP" --> BOARD["board"]
  IIO <-- "frequency, gain, rate" --> BOARD
```

The core is in `SoapyPlutoPAPR/iqnet/`. All network code goes through [libuv](https://libuv.org), so it is the same on Linux and Windows. GNU Radio and URH load the library at run time through its C interface: they need no compiler, and no certain version of Python.

## Windows

What you need depends on the program:

| Program | To build | To run |
|---|---|---|
| GNU Radio | MSYS2, once | the Python of GNU Radio: radioconda or MSYS2 |
| URH | MSYS2, once | URH from its installer, or Python 3.13 |
| SDR++ | Visual Studio 2022 | the nightly build of SDR++ |

SDR++ is the exception, because a C++ module has to come from the same compiler as the program that loads it. `iqnet.exe` is built in MSYS2 as well; so far it has only been run under wine.

First let the computer check itself, in the shell "MSYS2 UCRT64", in `SoapyPlutoPAPR`. It needs no board:

```bash
test/windows_check.sh
```

It builds everything, runs the tests and measures whether the full speed of the gigabit gets through. [windows.md](https://github.com/Dmytro-K/SoapyPlutoPAPR/blob/master/docs/windows.md) explains the packages it needs and the report.

### Firewall

The board sends from its UDP port 30432. If nothing arrives, allow this in a PowerShell with administrator rights, with the address of the board. One rule serves all programs:

```powershell
New-NetFirewallRule -DisplayName "pluto-direct" -Direction Inbound -Protocol UDP -RemoteAddress 192.168.1.20 -RemotePort 30432 -Action Allow
```

If you once refused when Windows asked about a program, there is a rule that blocks it, and that one wins. Delete it.

### Jumbo frames

Windows takes frames of 9000 bytes only if the driver of the network adapter is told so. That is a setting of the adapter, so it needs administrator rights once; it stays after a reboot. In a PowerShell as administrator, with the name of the adapter from `Get-NetAdapter`:

```powershell
Get-NetAdapterAdvancedProperty -Name "Ethernet" -RegistryKeyword "*JumboPacket"
```

```powershell
Set-NetAdapterAdvancedProperty -Name "Ethernet" -RegistryKeyword "*JumboPacket" -RegistryValue 9014
```

The first command shows which values the driver takes (`ValidRegistryValues`); most take 9014, some 9000 or 9216. The adapter restarts, and its MTU follows. The same is "Jumbo Packet" or "Jumbo Frame" under Device Manager, the adapter, Properties, Advanced.

Without administrator rights it cannot be done, and no program can work around it: the adapter drops larger frames before Windows sees them, and the board does not take fragmented datagrams. Without jumbo frames the speed is only about 5 % lower ([usage.md](usage.md#speed)).

Whether the computer itself takes such frames can be checked without rights: this sends one frame of 9000 bytes that must not be split.

```powershell
ping -f -l 8972 192.168.1.20
```

The answer "Packet needs to be fragmented but DF set" means the MTU of the computer is still too small. Any other answer, even none, says nothing about the way to the board. That is shown by a capture: if it gets no samples while one without `--jumbo` does, a switch on the way drops the frames.

```powershell
iqnet --host 192.168.1.20 rx --jumbo -d 2 jumbo.cs16
```

In a virtual machine the adapter of the host and the virtual one both need it.

Not yet tried with the board on Windows.

### Virtual machines

Set the network adapter to "bridged". Behind NAT the samples go to the address of the host and do not reach the virtual machine. Such a machine shows whether the programs work; its speed says little about a real computer.

## Linux

```bash
make soapy wheels
```

builds the library, the SoapySDR module and the packages for GNU Radio and URH in `build/dist`. `make sdrpp` builds the module for SDR++; it downloads the source of SDR++ for its headers. `make iqnet` builds the command line tool `iqnet` with its completion for bash, zsh and PowerShell. All of them print how to install the result.

Every program loses samples without a larger receive buffer:

```bash
sudo sysctl -w net.core.rmem_max=33554432
```

## Good to know

- **Speed.** Unless you choose a format, the layers take the best one that fits the gigabit: CS16 up to 29 MSPS, CS12 up to 39 MSPS, CS8 up to 58 MSPS and above that the compressed AD6, half of it with two channels. [More](usage.md#speed).
- **One rate.** The AD9361 has one sample rate for both directions. A program that changes it for one changes it for the other, even if that is another program.
- **One stream.** The board serves one RX and one TX stream at a time. The second program gets the error `busy`.
- **Gain.** RX is 0 to 71 dB everywhere. TX in GNU Radio and SoapySDR is 0 to 89 dB, and 89 is full power. URH counts from -89 to 0 dB, and 0 is full power.
- **Lost samples.** GNU Radio leaves them out and marks the place with a tag. SDR++ leaves them out and counts them in the menu. URH puts zeros in their place. SoapySDR reports an overflow.
- **`IQNET_LIB`** is the path of the library for GNU Radio and URH, if it is neither in their package nor in the system.
- **`IQNET_UDP_OFFLOAD=0`** makes the system send and receive every datagram on its own. Try it if a network driver loses or corrupts data.
