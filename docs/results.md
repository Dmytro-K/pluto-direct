# Results

Everything below was measured on a PlutoSky R2 (XC7Z020, AD9361) on 2026-12-19, unless it says otherwise. The computer and the board were connected through a gigabit switch.

The bitstream of these measurements differed from the current one in a single module, the one that programs the ADF4001 reference chip. The rest of the HDL is the same.

## Streaming

Reception measured with `iqnet_rx`, 10 seconds each, CS12, datagrams of 1440 bytes, AD9361 at 30.72 MSPS:

| Channels | Received, MSPS per channel | MB/s | Loss |
|---|---|---|---|
| 1 | 30.72 | 92.16 | none; all 1172 sync bursts checked were right |
| 2 | 19.71 | 118.26 | the board skipped samples: two channels at 30.72 MSPS make 184 MB/s, the link holds about 118 |

So for two channels in CS12 without loss the AD9361 must not run faster than about 19.7 MSPS. The fastest two-channel run without loss so far is 10 MSPS.

Sending and receiving at the same time, one channel unless it says otherwise, datagrams of 1440 bytes:

| Test | Result |
|---|---|
| CS16, 10 MSPS, digital loopback | `iqcmp.py check`: MATCH, 10,125,360 samples in a row, bit for bit |
| Two channels, 10 MSPS, digital loopback; sent as CS12, received as CS16 | `iqcmp.py check --channels 3`: MATCH on both channels, channels not swapped |
| CS12, 40 MSPS, digital loopback (more than a gigabit holds) | all 39,134,464 samples received are right, bit for bit; zeros replaced the rest, which did not fit the link |
| CS16, 30 MSPS (more than a gigabit holds) | the network lost no datagram; 118.27 MB/s (29.57 MSPS) sent while 117.65 MB/s (29.41 MSPS) were received |

The gigabit link is filled completely in both directions at once. 30 MSPS need 120 MB/s, so the board skips the rest: `underflows` when sending (1.4 % of the samples became zeros) and `board ovf` when receiving. To avoid this, stay below the limit: about 29.4 MSPS for CS16 and about 39.2 MSPS for CS12 (calculated from the measured 117.65 MB/s; reception is slightly slower because it shares the link with the status datagrams).

## Filters

The filters in the PL, with a tone of half the full scale through the digital loopback, AD9361 at 32 MSPS:

| Test | Result |
|---|---|
| Interpolation x8, 0.4 MHz tone | the tone is clean over the whole capture (32 million samples), the strongest image is 79 dB below it |
| Decimation x8, 0.4 MHz tone (in the band) | passes with its level unchanged |
| Decimation x8, 6.4 MHz tone (outside the band) | gone: only zeros at the output, so more than 60 dB of attenuation |

## Noise across the whole band

Noise sent as CS8 at 61 MSPS, centred on 2441 MHz, antennas next to each other, received with a HackRF:

![Spectrum of the noise, taken with hackrf_sweep: a plateau 12 to 13 dB above the background from 2414 to 2466 MHz](img/noise61.png)

The band is 51.9 MHz wide at -3 dB and 57.4 MHz at -6 dB. The analog filter of the AD9361 (56 MHz at most) and its interpolators cut off the rest. The notches exactly at the edges of the digital band and the weak shoulders behind them (8 to 11 dB below the plateau) are probably what is left of the images after the interpolators of the AD9361. For a signal this wide the analog filter has to be opened, it is 18 MHz by default:

```bash
iio_attr -u ip:$IP -o -c ad9361-phy voltage0 rf_bandwidth 56000000
```

CS8 at 61 MSPS with jumbo frames works for sending and receiving, and the SoapySDR module works with the board, but the counters of those runs were not recorded.

## Noise of the compressed formats

Not measured on the board: calculated with the codec of `iqnet`, whose output the encoder in the FPGA repeats bit for bit in simulation. Signal to noise in dB, of 12-bit I/Q samples as they come from the AD9361:

| Signal | CS8 | AD8 | AD6 |
|---|---|---|---|
| noise in 90 % of the band | 34.7 | 43.5 | 31.4 |
| noise in 20 % of the band, in the middle | 34.7 | 52.9 | 41.4 |
| noise in 20 % of the band, near the edge (0.35 of the rate) | 34.7 | 43.8 | 31.7 |
| tone at 0.02 of the rate | 45.8 | 60.6 | 49.4 |
| tone at 0.25 of the rate | 45.8 | 46.3 | 34.9 |
| 6 FM stations | 41.0 | 44.1 | 31.8 |
| weak noise, 30 of 2047 rms | 10.3 | 64.8 | 29.9 |
| very weak noise, 10 of 2047 rms | 0.8 | no error | 44.6 |

## FPGA resources

Vivado 2026.1, the whole design (from `build/reports`):

| Resource | Used | Available in the XC7Z020 |
|---|---|---|
| LUT | 23831 (45 %) | 53200 |
| BRAM36 | 91 (65 %) | 140 |
| DSP | 116 (53 %) | 220 |

Most of the BRAM, 64 blocks, is the transmit FIFO. The smallest timing margin (WNS) is 0.100 ns, at the RGMII input. The build log has no critical warnings. The encoder of AD8 and AD6 takes 2743 LUT, the decoder 962 LUT and 2 BRAM36, no DSP.

A simulation of the whole core with two CS16 channels in both directions at once gave 115.4 MB/s received and 117.7 MB/s sent, without loss and next to Linux traffic.

## Not tested on the board yet

- Decimation and interpolation x2 and x4 (tested in simulation).
- The compressed formats AD8 and AD6 (tested in simulation: the FPGA against a C++ model bit for bit, one channel at 61.44 MSPS without loss).
- Two channels without loss faster than 10 MSPS.
- The current `adf4001_init`, and the external 10 MHz reference with it (tested in simulation).
