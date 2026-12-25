# Gqrx with pluto-direct

[Gqrx](https://www.gqrx.dk) gets its samples from gr-osmosdr, which can use any SoapySDR module. So it needs only the SoapySDR module of this repository, `driver=tezuka`, and the right device string. Gqrx itself is not changed. It only receives.

> [!NOTE]
> Tested on Linux with Gqrx 2.17.7 against a model of the board. Not tried with the board or on Windows yet.

## Installation

**Linux.** In the root of this repository:

```bash
make soapy && sudo cmake --install build/soapy && sudo ldconfig
```

```bash
sudo sysctl -w net.core.rmem_max=33554432
```

The module has to be built against the same version of SoapySDR as gr-osmosdr. That is so if both come from the packages of the distribution.

**Windows.** radioconda contains Gqrx. The module has to be built with Visual Studio against the SoapySDR of radioconda, see [windows.md](https://github.com/Dmytro-K/SoapyPlutoPAPR/blob/master/docs/windows.md). The firewall and the network are the same for all programs: [docs/host.md](../../docs/host.md#windows).

## Set up

In "Configure I/O devices" the board is in the list "Device" twice. Choose the entry that begins with **UDP:**; the other one takes the slow way through libiio. "Device scan" searches again.

If the board is not in the list, choose "Other..." and enter as "Device string", with the address of the board:

```
soapy=0,driver=tezuka,hostname=192.168.1.20,tezuka_transport=udp,tezuka_udp_path=pl
```

Then:

- **Input rate**: type it in, for example `4000000`. Without decimation it is 520834 to 61440000. Gqrx does not show an error if the board refuses a rate: it goes on, and the frequencies on the screen are wrong. The terminal then says `Failed to set RX input rate`.
- **Bandwidth**: 0 makes the analog filter follow the rate.
- **Decimation** in this window is done by Gqrx on the computer.

More can be added at the end of the device string, also to one from the list:

| Addition | Effect |
|---|---|
| `tezuka_format=CS12`, `CS8`, `AD8` or `AD6` | fewer bits per sample, for rates above 29 MSPS ([which one](../../docs/usage.md#speed)) |
| `decimation=8` (or 2, 4) | filters in the FPGA; rates from 65105 to 7680000 with 8 |
| `tezuka_udp_payload=8952` | jumbo frames, see [usage.md](../../docs/usage.md#jumbo-frames) |

[All arguments](https://github.com/Dmytro-K/SoapyPlutoPAPR/blob/master/README.md).

## Use

- "Input controls" has the gain `PGA`, 0 to 71 dB, and "Hardware AGC", which is the slow AGC of the AD9361.
- "Freq. correction" has no effect: the module has no such setting.
- High rates load the computer: Gqrx draws and filters the whole band. If the sound breaks up, take a lower rate.

## If something does not work

| What happens | Reason |
|---|---|
| `no match` or "Failed to set input device" | The module is not found, or the board does not answer. `SoapySDRUtil --info` has to list `tezuka` |
| No entry with "UDP:" | The search did not reach TCP port 30433 of the board, or the bitstream has no streamer |
| `busy` | Another program receives from the board |
| The spectrum stands still | The samples do not arrive: firewall, or a virtual machine behind NAT |

## Test

`host/tests/test_osmosdr.py` makes the calls of Gqrx through gr-osmosdr with a model of the board, also with the entry from the device list. It is part of `make check`, and is skipped without gr-osmosdr.
