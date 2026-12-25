# Using it

How to install the firmware, receive and transmit, and check that everything works. Measured numbers are in [results.md](results.md), the protocol and the registers in [design.md](design.md).

In the commands below `$IP` is the address of the board:

```bash
export IP=192.168.1.20
```

## First installation

> [!CAUTION]
> **Keep a copy of your SD card first**
>
> Ethernet on this board runs through the FPGA. If a bitstream does not work, the board cannot be reached over the network, and the old firmware can only be restored from the card.

1. Build the images: `make sdcard` (see [hdl.md](hdl.md#what-you-need) for what it needs). It builds the bitstream and the firmware and puts everything for the card into `build/sdcard/`, with `uEnv.txt` set up as `make flash` leaves it: the bitstream `pluto_direct_top.bin` selected and both channels on (`mode=2r2t`). `SD_DIR=<folder>` puts the files elsewhere, for example straight onto the mounted card.
2. Take a separate SD card with a single FAT32 partition and copy **everything** from `build/sdcard/` to it.
3. Do not bring over `uboot.env` from the old card: it holds the old boot commands.
4. Set the board to boot from SD and switch it on.

The board gets its address over DHCP. The user is `root` and the password `analog`. This is the well-known default of Tezuka, so do not expose the board to an open network. A static address is set on the board with `fw_setenv ipaddr_eth 192.168.1.20` and a reboot.

## Updating over the network

```bash
make flash IP=$IP
```

This replaces the kernel, the root file system and the device tree, stores the bitstream as `pluto_direct_top.bin`, selects it in `/boot/uEnv.txt` and reboots the board. It does not touch `BOOT.bin`. The board must already run Tezuka from a card that is mounted at `/boot`.

## Going back

Insert the old card, or copy the saved files back to it. Always change the kernel, the device tree and the bitstream together: they depend on each other.

## Running with SoapySDR

GNU Radio, SDR++ and URH also work without SoapySDR, and on Windows: see [host.md](host.md).

```bash
sudo sysctl -w net.core.rmem_max=33554432
```

Receive:

```bash
SoapySDRUtil --args="driver=tezuka,hostname=$IP,tezuka_transport=udp,tezuka_udp_path=pl,tezuka_format=CS12" --rate=30e6 --direction=RX
```

Transmit. **This really radiates**: connect a load or an attenuator first.

```bash
SoapySDRUtil --args="driver=tezuka,hostname=$IP,tezuka_transport=udp,tezuka_udp_path=pl,tezuka_format=CS12" --rate=30e6 --direction=TX
```

With `tezuka_transport=udp,tezuka_udp_path=pl` transmission goes straight into the FPGA too; `tezuka_tx_transport=iio` takes it back to IIO. The second channel is chosen like any SoapySDR channel: `--channels=1` or `--channels=0,1`. There is one stream per direction: in your own program pass both channels to a single `setupStream`. `SoapyPlutoPAPR/README.md` describes all arguments.

### Decimation and interpolation

SoapySDR has no call of its own for decimation in hardware, but it has settings per channel. They set the factor: `decimation` for RX and `interpolation` for TX, with the values 1, 2, 4 or 8. A device argument does the same: `decimation=8`.

```cpp
device->writeSetting(SOAPY_SDR_RX, 0, "decimation", "8");
device->setSampleRate(SOAPY_SDR_RX, 0, 2e6);  // the AD9361 runs at 16 MSPS
```

- `setSampleRate` sets the rate **on the computer**. The AD9361 runs `decimation` (or `interpolation`) times faster.
- To change both, set the factor first and then the rate.
- Both channels of a direction share the factor, and it cannot change while the stream is active.
- If the AD9361 had to run faster than 61.44 MSPS, the module refuses with an error.
- `setBandwidth(0)` makes the analog filter follow the rate. A value the AD9361 does not have is limited to the nearest one.
- The AD9361 has one rate, so changing it for RX changes it for TX too. `getSampleRate` always returns the real value.

## Jumbo frames

An MTU of 9000 fits about 5 % more samples into the gigabit, and takes CS8 up to 61 MSPS. The MTU has to be raised on the computer, and every switch on the way has to pass such frames. To keep it, with NetworkManager (`nmcli con show` lists the profiles):

```bash
sudo nmcli con mod <profile> 802-3-ethernet.mtu 9000 && sudo nmcli con up <profile>
```

The datagram size is set separately: `--jumbo` in `iqnet`, `tezuka_udp_payload=8952` in SoapySDR, or `-l 8952` in `iqnet_rx` and `iqnet_tx` (8928 for two channels in CS12; `iqnet` and SoapySDR round it down to what the format allows, the test tools do not know AD8 and AD6). On Windows the MTU is a setting of the network adapter: [host.md](host.md#jumbo-frames).

## Speed

Gigabit Ethernet sets the limit. Calculated from the frame sizes, MSPS per channel:

| Format | 1 channel | 1 channel, jumbo | 2 channels | 2 channels, jumbo |
|---|---|---|---|---|
| CS16 | 29.5 | 30.9 | 14.7 | 15.4 |
| CS12 | 39.4 | 41.2 | 19.7 | 20.6 |
| CS8 | 59.1 | 61.9 | 29.5 | 30.9 |
| AD8 | 57.1 | 60.0 | 28.5 | 30.0 |
| AD6 | 61.44 | 61.44 | 37.4 | 39.6 |

AD6 has room for 74.9 MSPS on one channel, but the AD9361 ends at 61.44.

Each direction has its own gigabit, so RX and TX do not share it. [results.md](results.md) says what of this has been measured.

## Compressed formats

AD8 and AD6 are the codecs ADLNS8-B32 and ADLNS6-B32: they send how much a sample differs from the one before, in steps that grow with the size of the difference, and choose the scale anew every 32 samples. The FPGA encodes and decodes them. They need the firmware with bitstream 1.2 or newer (`iqnet info` shows `compression ad8-b32, ad6-b32`).

| Format | Bytes per sample | Take it for |
|---|---|---|
| AD8 | 2.06 | weak signals, or signals with large and small levels, at rates where CS12 does not fit. Compared with CS8 it has 9 dB less noise at full level, and much more on a weak signal, because its steps follow the level |
| AD6 | 1.56 | one channel at 61.44 MSPS without jumbo frames, two channels up to 37 MSPS. At full level it has about 3 dB more noise than CS8, and less on a weak signal |

Both are lossy: the noise is about 43 dB below the signal in AD8 and 31 dB in AD6 when it fills the band, and lower for a signal that is narrow and in the middle of the band ([numbers](results.md#noise-of-the-compressed-formats)). A strong signal therefore hides a weak one 45 dB below it more than CS12 does.

```bash
iqnet rx -f 100M -r 50M -w ad8-b32 -d 5 capture.cs16
```

```bash
SoapySDRUtil --args="driver=tezuka,hostname=$IP,tezuka_transport=udp,tezuka_udp_path=pl,tezuka_format=AD6" --rate=61.44e6 --direction=RX
```

The automatic format takes AD6 only where nothing else fits: above 58 MSPS on one channel or 29 MSPS on two. AD8 has to be chosen.

## How transmission works

```mermaid
flowchart LR
  PC["Computer"] -- "UDP, port 30434" --> PHY --> TAP["Tap"]
  TAP -- "other frames" --> GEM["Ethernet of Linux"]
  TAP -- "frames of the stream" --> FIFO["FIFO 256 KiB"] --> UP["Unpacking,<br/>interpolation"] --> DAC["AD9361"]
  DAC -. "status, every 200 us" .-> PC
```

1. The computer opens a session with `TXSTART` on TCP port 30433 and sends I/Q over UDP to port 30434.
2. The FPGA takes these frames, checks their FCS and puts the data into the FIFO. They never reach Linux. All other frames go to Linux unchanged.
3. Playback starts once half of the FIFO is there (lost pieces count too), or when the last datagram of the transmission has arrived.
4. Every 200 us the board reports how much it has played. The SoapySDR module paces the sending by it, so the clock of the AD9361 sets the speed.

**Loss.** Every datagram carries its position in the stream. A lost one is replaced by zeros of the same length, so the signal after it stays where it belongs in time.

**Running dry.** If the data is late, the DAC gets zeros and `readStreamStatus` returns `SOAPY_SDR_UNDERFLOW`. At full gigabit speed the 256 KiB FIFO lasts for about 2.2 ms.

**End of a transmission.** Finish it with `SOAPY_SDR_END_BURST`. Without it the last samples may stay in the filter, and a short transmission (less than half of the FIFO) starts late: after 8.5 ms at 61.44 MSPS and 131 ms at 4 MSPS (rate of the AD9361, calculated).

### Full scale

| Format | RX | TX |
|---|---|---|
| CF32 (on the computer) | 1.0 | 1.0 |
| CS16 | 2047, aligned to the low end | 32767, aligned to the high end |
| CS12 | 2047 | 2047 |
| CS8 | 127 | 127 |

This is the scale of the samples in your program. The network format, AD8 and AD6 included, does not change it.

## Checks without SoapySDR

For everyday work there is [`iqnet`](../host/iqnet/README.md): it sets the radio, receives and
transmits, and `iqnet tx --wave pattern` sends the same pattern as `iqnet_tx -w pattern`, so its
captures go through `iqcmp.py check` as well. Build it with `make iqnet`.

```bash
iqnet --host $IP set rx -f 433.92M -r 2.5M
```

```bash
iqnet --host $IP rx -d 10 capture.cs16
```

The two tools below, `iqnet_rx` and `iqnet_tx`, are for diagnostics: they talk to the board
without libiio and never change the radio settings. Build them:

```bash
make tools
```

Send a tone for 10 seconds:

```bash
tezuka_fw/app/iqnet_tx/iqnet_tx -H $IP -m cs12 -s 10
```

Receive two channels with decimation by 4:

```bash
tezuka_fw/app/iqnet_rx/iqnet_rx -H $IP -T pl -m cs12 -c 3 -d 4
```

At the end `iqnet_tx` prints the counters of the board. Exit status 3 means loss or a FIFO that ran dry.

Neither tool changes the sample rate: the AD9361 keeps the one it had. That is also the speed `iqnet_rx` shows, as long as it is below the limit of Ethernet. To set 39 MSPS:

```bash
iio_attr -u ip:$IP -i -c ad9361-phy voltage0 sampling_frequency 39000000
```

## Checking the transmitter

### Bit for bit, off the air

The AD9361 has a digital loopback: samples sent to it come back through reception without reaching the radio part. The output still works meanwhile, so turn it down.

```bash
iio_attr -u ip:$IP -i -c ad9361-phy voltage0 sampling_frequency 10000000
```

```bash
iio_attr -u ip:$IP -o -c ad9361-phy voltage0 hardwaregain -80
```

```bash
iio_attr -u ip:$IP -D ad9361-phy loopback 1
```

In one terminal, send a pattern in which every sample carries its own number:

```bash
tezuka_fw/app/iqnet_tx/iqnet_tx -H $IP -m cs16 -w pattern -s 30
```

While it runs, capture and check in another:

```bash
tezuka_fw/app/iqnet_rx/iqnet_rx -H $IP -T pl -m cs16 -s 1 -o /tmp/loop.bin
```

```bash
uv run --with numpy python tezuka_fw/app/iqnet_rx/iqcmp.py check /tmp/loop.bin --mode cs16
```

`result: MATCH` means that no sample was lost or changed. Then switch the loopback off:

```bash
iio_attr -u ip:$IP -D ad9361-phy loopback 0
```

### On the air, with another receiver

> [!CAUTION]
> **Do not connect the transmitter output to a receiver with a cable unless there is an attenuator**
>
> A HackRF takes -5 dBm at its input at most, and the AD9361 can deliver more. Two antennas a metre apart are enough.

433.92 MHz (check that you may use this band in your country), 40 dB of attenuation, a tone 400 kHz above the carrier:

```bash
iio_attr -u ip:$IP -o -c ad9361-phy voltage0 hardwaregain -40
```

```bash
iio_attr -u ip:$IP -i -c ad9361-phy voltage0 sampling_frequency 4000000
```

```bash
iio_attr -u ip:$IP -o -c ad9361-phy altvoltage1 frequency 433920000
```

```bash
tezuka_fw/app/iqnet_tx/iqnet_tx -H $IP -m cs12 -F 0.1 -s 60
```

The receiver should show one strong peak at 434.32 MHz. Weaker ones at 433.92 MHz (leakage of the local oscillator) and 433.52 MHz (the image) are normal.

## When something is wrong

| What you see | Cause and what to do |
|---|---|
| `board ovf` or `underflows` grow steadily | The rate is above what the gigabit holds. Lower it, or use CS12 or CS8 |
| Loss only while receiving and transmitting at once | A port of the switch is overloaded. Check that port mirroring to the port of the computer is off, and turn off flow control |
| `iqnet_rx` gets nothing with `-l 8952` | Jumbo frames do not get through somewhere: check the MTU and the switch |
| `link is not 1000/full` | Streaming through the FPGA works only on a 1 Gbit/s link |
| `duplicate entry for tezuka` in SoapySDR | The module is installed twice, in `/usr` and in `/usr/local`. Keep one |
| `no data from ... in the first second` | A firewall on the computer. On Windows see [host.md](host.md#firewall) |
| A warning about the UDP receive buffer | `sudo sysctl -w net.core.rmem_max=33554432` |

## Limits

- The link has to run at 1 Gbit/s. At 100 Mbit/s there is no transmission through the FPGA.
- Rates below about 65 kHz on the computer are not possible: the AD9361 runs at 520.8 kHz or more, and the largest factor is 8.
- Jumbo frames need an MTU of 9000 on the computer and on every switch between it and the board.
- When the link is almost 100 % busy, a long burst of Linux frames can cost single RX datagrams (seen in simulation).
- After changing the sample rate, or after the clocks of the AD9361 have restarted, it is better to stop the stream and start it again.
