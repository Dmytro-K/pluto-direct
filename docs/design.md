# Design and protocol

The one description of what the HDL, the driver, the daemon and the programs on the computer have
agreed on. If you change something here, change it in all of them at once.

**Goal.** The PlutoSky R2 works as a transceiver and nothing else: I/Q goes straight between
Ethernet and the radio through the PL, in both directions, on two channels, as CS16, CS12, CS8 or
compressed (AD8, AD6), with decimation and interpolation in the PL. The CPU is in control but never
sees a sample. The HDL of this project is SystemVerilog; the ADI code (submodule `hdl/adi-hdl`) is
not changed.

## 1. Data path

```
RX: axi_ad9361 -> util_wfifo -> [pd_rx_frontend: decimation x1/2/4/8 -> packing] -> util_cpack2
      -> [pd_rx_stream] --gate--> axi_dmac (IIO, while the streamer is off)
      |         \-> pd_gmii_arb -> gmii_to_rgmii -> PHY
      \-> [pd_adlns_enc] -> pd_rx_stream, instead of util_cpack2 (AD8 and AD6)
TX: PHY -> gmii_to_rgmii -> [pd_gmii_rx_tap] -> GEM (everything but the frames of our stream)
                \-> [pd_tx_ingress] -> FIFO 256 KiB -> [pd_tx_frontend: unpacking -> interpolation]
      -> util_rfifo -> axi_ad9361        (axi_dmac -> util_upack2 -> util_rfifo while TX is off)
    TX status (pd_status_framer) -> pd_gmii_arb -> host
```

The block design holds one cell, `pluto_direct` (the square brackets above are its submodules);
the rest are ADI and Xilinx IP cores.

Clocks: `axi` 100 MHz; `smp` is `util_ad9361_divclk/clk_out`, at most 61.44 MHz (shared by ADC and
DAC; at full rate there is a sample **in every cycle**); `gtx` is `gmii_tx_clk`, 125 MHz at 1G;
`grx` is `gmii_rx_clk`, 125 MHz at 1G. `smp`, `gtx` and `grx` may stop or change their frequency.

## 2. Sample formats

RX and TX use the same byte order on the wire. A sample of a channel is an I/Q pair.

| Format | 1 channel | 2 channels (A, B) |
|---|---|---|
| CS16 | `I0 I1 Q0 Q1` (int16 LE: I, Q) | `IA QA IB QB`, int16 LE each |
| CS8 | `I Q` (int8) | `IA QA IB QB` (int8) |
| CS12 | burst of 24 bytes = 8 samples: 6 times `[Ihi][Ilo][Qhi][Qlo]`, where I and Q are two bit streams of 12 bytes, 12-bit samples with the most significant bit first | burst of 48 bytes: 6 times `[IA 2 bytes][QA 2][IB 2][QB 2]` |

So in CS12 the I stream of channel A is made of bytes 0,1, 4,5, 8,9, ... of the burst (1 channel)
or 0,1, 8,9, ... (2 channels).

- **RX**: signed 12-bit samples (full scale ±2047). CS16 is sign-extended. CS8 is rounded with error
  feedback; the accumulated error is limited to +2040, otherwise it would overflow on a signal stuck
  at full scale. In CS12 a sync burst replaces every 32768th burst, in each channel.
- **TX**: full scale of CS16 is ±32767 (the DAC takes the upper 12 bits), of CS12 ±2047 (shifted
  left by 4 in the PL), of CS8 ±127 (shifted left by 8). TX has **no** sync bursts: `offset` gives
  the alignment.
- `payload_len` is a multiple of 24, for two-channel CS12 a multiple of 48. Limits: 24 to 8952
  (two-channel CS12: 8928). AD8 and AD6 have their own groups, see below.

### CS12 on the computer

Every 3 bytes `x0 x1 x2` of a stream give two samples:

```c
s0 = (x0 << 4) | (x1 >> 4);
s1 = ((x1 & 0xF) << 8) | x2;
```

The sign of a 12-bit number:

```c
s = (s ^ 0x800) - 0x800;
```

A sync burst takes the place of one data burst (8 samples of 262144) and holds:

| Bytes | Contents |
|---|---|
| 0-19 | `A1 5C 1E AB D2 C5 EF 12 37 9A 4D 6B E1 F0 8A 3C 56 7D 91 24` |
| 20-23 | counter, `uint32` LE, +1 with every sync burst |

The receiver finds the burst boundary from it. The sync burst itself has to be thrown away, and a
counter that jumps by more than 1 means lost data. In a two-channel stream the bytes of the sync
bursts of both channels alternate in groups of 4, as the data does.

### AD8 and AD6 (ADLNS)

ADLNS8-B32 and ADLNS6-B32 are the block codecs of the lodec project: the difference from a predicted
sample as a sign and a logarithmic level, with one scale for 32 samples. No multiplier is needed. The
mode names are `ad8-b32` and `ad6-b32`.

I and Q of a channel are coded on their own; each is a *rail*. The stream is made of blocks, 32
samples of one rail each:

| Bytes | AD8 | AD6 |
|---|---|---|
| 0 | scale byte | scale byte |
| 1... | 32 codes of 8 bits | 32 codes of 6 bits, the first one in the lowest bits of byte 1 |
| block | 33 bytes | 25 bytes |

The blocks of the rails alternate: `I Q` with one channel, `IA QA IB QB` with two.

| Bits of the scale byte | Meaning |
|---|---|
| `[3:0]` | scale, 0 to 12; 13 to 15 count as 12 |
| `[5:4]` | 0 |
| `[6]` | restart: the predictor starts from 0 with this block |
| `[7]` | plain: the block is coded without prediction |

The two flags are an addition of this project. With both at 0 a block is exactly what lodec writes; a
decoder of lodec that does not know the flags cannot read our streams.

**Payload.** A datagram holds whole groups, and the first block of every rail in it has the restart
flag. So every datagram decodes on its own, and a lost one costs only its own samples.

| | AD8 | AD6 |
|---|---|---|
| group | 264 bytes | 600 bytes |
| samples per channel in a group, 1 / 2 channels | 128 / 64 | 384 / 192 |
| default payload | 1320 | 1200 |
| largest payload | 8712 | 8400 |

**Decoder.** The top bit of a code is the sign (1 = minus), the rest is the number `n` of a level.
The levels are 128 for AD8 and 32 for AD6, in `pd_adlns_pkg.sv` and `SoapyPlutoPAPR/iqnet/adlns.cpp`:

```
error = round(level[n] * 2^scale)
p     = plain ? 0 : y - ((y + 8) >> 4)      // y: the previous output of the rail, 0 after a restart
y     = saturate16(p + error)  or  saturate16(p - error)
```

`y` goes on through plain blocks, so a block with prediction may follow one without.

**Encoder.** For every block:

1. `P` is the largest `|x|` of the block, `D` the largest `|x - predict(x before it)|`, over the
   input samples (`predict(y) = y - ((y + 8) >> 4)`, 0 before the first sample after a restart). The
   block is plain if `P <= D`. A block of a signal near the edge of the band is therefore plain:
   there a prediction would only make the error larger.
2. The scale is the smallest one whose top level reaches the smaller of the two.
3. Each code is the level closest to `x - p`, with `p` from the decoded samples, as in the decoder.

The encoder in the PL and the one in `iqnet` make the same bytes; `hdl/tb/tb_adlns.sv` compares the
PL with a C++ model.

**Scale of the samples.** RX codes the 12-bit samples, ±2047; the host sees them as from CS12. TX
decodes to 16 bits, ±32767, as CS16.

**TX.** All datagrams of a stream are equally long, the last one (EOB) too: the host fills it with
zeros. A gap becomes zero bytes, as for the other formats. They decode as blocks of scale 0 without
flags: the output falls towards zero within some 100 samples and then stays within ±8 of 32767. The
time scale is kept, and the next datagram begins with a restart.

### RX frame (board to host)

UDP to the host port given in START. The Ethernet, IPv4 and UDP fields are big-endian, the iqnet
fields little-endian.

| Offset | Length | Field | Value |
|---|---|---|---|
| 0 | 7 | preamble | `55 55 55 55 55 55 55` |
| 7 | 1 | SFD | `D5` |
| 8 | 6 | dst MAC | MAC of the host or the gateway |
| 14 | 6 | src MAC | MAC of the board |
| 20 | 2 | EtherType | `08 00` |
| 22 | 1 | version/IHL | `45` |
| 23 | 1 | TOS | `00` |
| 24 | 2 | total length | `20 + 8 + 16 + payload_len` |
| 26 | 2 | identification | `seq[15:0]` |
| 28 | 2 | flags/fragment | `40 00` (DF) |
| 30 | 1 | TTL | `40` |
| 31 | 1 | protocol | `11` (UDP) |
| 32 | 2 | header checksum | one's complement of the sum of the 10 header words |
| 34 | 4 | src IP | address of the board |
| 38 | 4 | dst IP | address of the host |
| 42 | 2 | src port | 30432 |
| 44 | 2 | dst port | port of the host |
| 46 | 2 | UDP length | `8 + 16 + payload_len` |
| 48 | 2 | UDP checksum | pseudo header + UDP + iqnet + payload; `0000` is sent as `FFFF` |
| 50 | 4 | iqnet `magic` | `49 4E 51 31` (`IQNET_MAGIC`, LE) |
| 54 | 4 | iqnet `seq` | LE |
| 58 | 8 | iqnet `offset` | LE |
| 66 | `payload_len` | I/Q | bytes of the `util_cpack2` words in memory order: byte 0 is `data[7:0]` |
| 66 + `payload_len` | 4 | FCS | Ethernet CRC-32 from the dst MAC to the end of the I/Q, lowest byte first |

- The first datagram after START has `seq == 0` and `offset == 0`. Then `seq` grows by 1 and
  `offset` by the number of I/Q bytes, including those the board had to drop. So a jump of `seq` is
  a loss in the network, and a jump of `offset` alone is a loss on the board.
- There are at least 12 idle cycles between frames. Frames of Linux have priority and are never
  dropped.
- `payload_len` is 1440 by default (AD8 1320, AD6 1200). Anything above 1440 makes jumbo frames and
  needs an MTU of 9000.

## 3. UDP from host to board (TX data)

The board listens on UDP port `IQNET_PL_TX_PORT` = 30434. A 16-byte LE header, then I/Q:

```c
struct iqnet_tx_hdr {
	iqnet_u32 magic;  /* IQNET_TX_MAGIC 0x31544e49, 'I' 'N' 'T' '1' */
	iqnet_u32 seq;    /* from 0 after TXSTART; for diagnostics */
	iqnet_u64 offset; /* [47:0] byte offset of the first I/Q byte; [63:48] flags */
};
#define IQNET_TX_F_EOB (1ull << 48) /* last datagram of a transmission */
```

The PL takes a frame if TX is on, the link is 1G, and these match: dst MAC, EtherType 0800, IHL 5,
not a fragment, UDP, src IP = host, dst IP = board, src port = port of the host, dst port = port of
the board. Such a frame **never reaches the GEM**, not a single byte of it. All other frames pass
to the GEM unchanged, 64 cycles later. A frame is accepted only after its FCS has been checked; the
UDP checksum is not checked. The src MAC is not compared. A frame with more than 15 bytes before
the SFD, or cut off before the UDP port of the board, goes to the GEM.

Reception (E is the expected offset, 0 at the start; O and L are the offset and the length):

- O = E: accept. O > E: accept, `gaps`++, and play the gap of O - E bytes as **zeros**, so the time
  scale is kept; a gap above 16 MiB is not filled. O < E: drop, `late`++.
- No room in the data or the descriptor FIFO: drop the whole datagram, `drops`++, E stays.
- Wrong FCS, `rx_er`, magic or length (not a multiple of 24, 0, above 8952, or not the one of the
  IP and UDP headers), or an offset that is not a multiple of 8: `bad`++. The PL does not check that
  the offset is a multiple of 24 (48), or the length a multiple of 48 for two-channel CS12: keeping
  the CS12 burst phase is up to the host. The same goes for the groups of AD8 and AD6.
- Offsets do not wrap: after 2^48 bytes (about 26 days at full 1G) the stream has to be restarted.

Player: `IDLE` -> (at least `start_level` bytes to play, counting completely received datagrams and
the gaps between them, **or** EOB received, **or** there is data and nothing has arrived for 2^19
`smp` cycles: 8.5 ms at 61.44 MHz, longer at lower rates) -> `RUN`. Playback always stops after EOB:
zeros push the rest out of the filter (2 input samples at x1, 64 at x2 to x8), then `IDLE` without
an error, and the start condition is checked again even if more data is waiting. Running dry without
EOB: `underflows`++, zeros to the DAC, `IDLE` (`start_level` has to fill up again). Up to 32 of the
last input samples then stay in the filter until new data comes, so a stream should end with EOB.
Outside of `RUN` the DAC gets zeros. `underflow_samples` counts the zero samples from an underflow
to the first real one.

## 4. UDP from board to host (TX status, flow control)

Every `status_period` (200 us by default) while TX is on: from port 30434 to the port of the TX
socket of the host, UDP checksum 0, exactly 64 bytes LE:

```c
struct iqnet_tx_status {
	iqnet_u32 magic;             /* IQNET_STATUS_MAGIC 0x31534e49, 'I' 'N' 'S' '1' */
	iqnet_u32 seq;
	iqnet_u64 consumed;          /* offset of the next byte the PL will play */
	iqnet_u64 received;          /* E: end of the last accepted datagram */
	iqnet_u32 fill;              /* bytes in the FIFO */
	iqnet_u32 underflows;
	iqnet_u32 gaps;
	iqnet_u32 late;
	iqnet_u32 drops;
	iqnet_u32 bad;
	iqnet_u32 capacity;          /* size of the FIFO, bytes (262144) */
	iqnet_u32 state;             /* [0] RUN */
	iqnet_u64 underflow_samples;
};
```

The host keeps `sent - consumed <= capacity - 2 * (payload + 64)`, and at most 1000 datagrams not
yet played (the PL has 1024 descriptors). The fields come from different clock domains, so
`consumed` may be ahead of `received` for a moment. If the window is closed and the status has not
moved for 20 ms (the tail was lost), the host sends one more datagram regardless of the window.
Status datagrams may get lost or arrive out of order: check `seq`.

## 5. Registers (`0x43C20000`, 4 KiB)

| Offset | Name | Access | Bits |
|---|---|---|---|
| `0x000` | `ID` | R | `0x4C505149` (`'I' 'Q' 'P' 'L'` in memory) |
| `0x004` | `VERSION` | R | `[31:16]` major, `[15:0]` minor: `0x00010002` |
| `0x008` | `CTRL` | RW | `[0]` `enable`; `[1]` `link_up` (written by the driver); `[2]` `snapshot` (clears itself); `[3]` `clear` (clears itself) |
| `0x00C` | `STATUS` | R | `[0]` `armed`; `[1]` `streaming` (allowed and running); `[2]` `speed_1g`; `[3]` `snapshot_done` |
| `0x010` | `DST_MAC_LO` | RW | MAC bytes 2-5 (`[31:24]` = byte 2) |
| `0x014` | `DST_MAC_HI` | RW | `[15:8]` byte 0, `[7:0]` byte 1 |
| `0x018` | `SRC_MAC_LO` | RW | as `DST_MAC_LO` |
| `0x01C` | `SRC_MAC_HI` | RW | as `DST_MAC_HI` |
| `0x020` | `SRC_IP` | RW | IPv4, `[31:24]` is the first octet |
| `0x024` | `DST_IP` | RW | the same |
| `0x028` | `PORTS` | RW | `[31:16]` src, `[15:0]` dst |
| `0x02C` | `PAYLOAD_LEN` | RW | `[13:0]` bytes, a multiple of 24, 24 to 8952 |
| `0x040`/`0x044` | `DATAGRAMS_LO/HI` | R | snapshot |
| `0x048`/`0x04C` | `BYTES_LO/HI` | R | snapshot |
| `0x050`/`0x054` | `OVERFLOWS_LO/HI` | R | snapshot |
| `0x058`/`0x05C` | `LINUX_FRAMES_LO/HI` | R | snapshot |
| `0x060`/`0x064` | `LINUX_DROPS_LO/HI` | R | snapshot |
| `0x068` | `FIFO_HWM` | R | snapshot, words of 8 bytes |
| `0x06C` | `FIFO_DEPTH` | R | depth of the data FIFO in words (build parameter) |
| `0x070` | `CAPS` | R | `[0]` TX, `[1]` RX decimation, `[2]` TX interpolation, `[3]` two channels, `[4]` AD8 and AD6 in both directions, `[11:8]` largest log2 factor (3) |
| `0x074` | `RX_DECIM` | RW | `[1:0]` log2 of the factor; written only while `CTRL.enable = 0`; always in effect, for IIO too |
| `0x078` | `RX_CODEC` | RW | `[2:0]` 0: the words of `util_cpack2` (CS16, CS12, CS8), 3 AD8, 4 AD6; `[5:4]` channel mask; written only while `CTRL.enable = 0`; no effect on IIO |
| `0x100` | `TX_CTRL` | RW | `[0]` enable, `[1]` link_up, `[2]` snapshot (clears itself) |
| `0x104` | `TX_STATUS` | R | `[0]` armed, `[1]` running, `[2]` speed_1g, `[3]` snapshot_done |
| `0x108`/`0x10C` | `TX_HOST_MAC_LO/HI` | RW | as `DST_MAC_*` |
| `0x110`/`0x114` | `TX_LOCAL_MAC_LO/HI` | RW | |
| `0x118` | `TX_HOST_IP` | RW | |
| `0x11C` | `TX_LOCAL_IP` | RW | |
| `0x120` | `TX_PORTS` | RW | `[31:16]` port of the board, `[15:0]` port of the host |
| `0x124` | `TX_FORMAT` | RW | `[2:0]` 0 CS16, 1 CS12, 2 CS8, 3 AD8, 4 AD6; `[4]` two channels; `[5]` which channel, if there is one |
| `0x128` | `TX_INTERP` | RW | `[1:0]` log2 |
| `0x12C` | `TX_START_LEVEL` | RW | bytes |
| `0x130` | `TX_STATUS_PERIOD` | RW | `gtx` cycles (25000 by default) |
| `0x134` | `TX_FIFO_BYTES` | R | 262144 |
| `0x140`... | `TX_DATAGRAMS`, `TX_BYTES`, `TX_CONSUMED`, `TX_RECEIVED` | R | 64 bits each, LO/HI: `0x140`, `0x148`, `0x150`, `0x158` |
| `0x160`-`0x174` | `TX_UNDERFLOWS`, `TX_GAPS`, `TX_LATE`, `TX_DROPS`, `TX_BAD`, `TX_FILL` | R | 32 bits each, one after the other |
| `0x178`/`0x17C` | `TX_UNDERFLOW_SAMPLES` | R | 64 bits |

- **RX.** Registers `0x010` to `0x02C` can be written only while `CTRL.enable = 0`.
- `CTRL.enable` 0->1 clears the counters, `seq` and `offset`, then `armed` = 1. 1->0: the frame on
  its way is finished, the remaining data is dropped, and the DMA gets the samples again. Counters
  are read with `CTRL.snapshot` -> `STATUS.snapshot_done`.
- Presence: EMIO `gpio_i[63]` = 1 only in a bitstream with the streamer. The driver checks it before
  it touches the registers.
- **TX.** Registers `0x108` to `0x130` can be written only while `TX_CTRL.enable = 0`.
- `TX_CTRL.enable` 0->1: counters and offset are cleared, the FIFOs are read until they are empty,
  `armed` = 1 (all clocks have to run; data and `link_up` are not needed). 1->0: zeros to the DAC,
  the contents of the FIFO are dropped, `armed` = 0, the DMA path is active again. The counters keep
  their values after a stop.
- After `enable` 1->0, `armed` stays 1 until the DAC is back on the DMA path and the status frame on
  its way is finished; a stopped `gmii_rx_clk` does not delay this. With `enable` = 1, `armed` means
  that all four domains are running. A new session starts only once all domains have stopped.
- After reset: `TX_PORTS` = 30434/0, `TX_START_LEVEL` = 131072. `TX_START_LEVEL` is rounded up to 8
  bytes and limited to the size of the FIFO at the start; reading returns what was written.
- The hardware does not limit `TX_STATUS_PERIOD`: less than about 130 cycles (0 included) leaves no
  room for RX data, because the status has priority. The driver checks the limits.
- `snapshot_done` (RX and TX) stays 0 while the clock of the domain with the counters stands still:
  the driver needs a timeout.
- A reset of `smp` or `gtx` during a TX session starts it again from offset 0.
- TX counters are read with `TX_CTRL.snapshot` -> `TX_STATUS.snapshot_done`, as in RX.
- RX and TX are independent: they can run together and be switched on and off in any order.

## 6. HDL modules (`hdl/rtl`)

Common: `pd_pkg`, `pd_adlns_pkg` (levels of the codec), `pd_sync`, `pd_pulse_sync`, `pd_bus_cdc`,
`pd_afifo`. The ports below are exact;
the composite types come from `pd_pkg`. Internal modules whose ports are not described here:
`pd_hb_fir` (folded FIR of the half-band filter with its coefficients), `pd_hb_decim`,
`pd_hb_interp`, `pd_iq_pack`, `pd_chunker`, `pd_csum`, `pd_crc32`, `pd_framer`, `pd_gmii_rx_tap`,
`pd_tx_player`, `pd_tx_unpack`, `pd_axil_slave`, `pd_adlns_rail_enc`.

```systemverilog
// smp: reception. With decim_log2 = 0 the samples pass with their values unchanged.
module pd_rx_frontend (
    input  logic             clk, rst,
    input  logic [1:0]       decim_log2,
    input  logic [3:0]       in_enable,        // {Q1, I1, Q0, I0} from util_wfifo
    input  logic             in_valid,
    input  logic [3:0][15:0] in_data,          // [0] = I0
    output logic [3:0]       pack_enable,      // to util_cpack2
    output logic             pack_valid,
    output logic [3:0][15:0] pack_data,
    output logic             smp_valid,        // the samples before packing, to pd_adlns_enc
    output logic [3:0][15:0] smp_data);
// The mode of a channel follows from its {Q, I} enables: 11 CS16, 01 (I only) CS8, 10 (Q only) CS12.

// Chains of half-band filters; 4 independent rails with a common valid. x1 is transparent.
module pd_decim_chain (
    input  logic             clk, rst,
    input  logic [1:0]       log2_factor,
    input  logic             in_valid,          // may be high in every cycle, no back-pressure
    input  logic [3:0][15:0] in_data,           // 12 bits signed, aligned to the low end
    output logic             out_valid,
    output logic [3:0][15:0] out_data);         // saturated to 12 bits
module pd_interp_chain (
    input  logic             clk, rst,
    input  logic [1:0]       log2_factor,
    input  logic             in_valid,
    output logic             in_ready,
    input  logic [3:0][15:0] in_data,           // 16 bits, full scale
    output logic             out_valid,
    input  logic             out_ready,
    output logic [3:0][15:0] out_data);         // has to sustain 1 sample per cycle

// The whole RX streamer: chunker + csum + FIFO + framer + start and stop
module pd_rx_stream #(parameter int FIFO_DEPTH = 4096, DESC_DEPTH = 16) (
    input  logic        axi_clk, axi_rst,
    input  logic        enable, link_up, clear, snapshot,   // clear, snapshot: pulses of 1 cycle
    input  pd_pkg::net_cfg_t cfg,               // host = receiver, local = board
    input  logic [13:0] payload_len,
    input  logic [1:0]  speed_mode,             // asynchronous
    output logic        armed, streaming, snapshot_done,
    output logic [63:0] datagrams, bytes, overflows, linux_frames, linux_drops,
    output logic [31:0] fifo_hwm,
    input  logic        smp_clk, smp_rst,
    input  logic        s_valid,                // words from util_cpack2
    input  logic [63:0] s_data,
    output logic        smp_gate,               // 1: the words belong to the streamer, DMA closed
    output logic        chunk_run,              // smp: the first word after its rise begins a datagram
    input  logic        gtx_clk, gtx_rst,
    output logic        pending, allowed,
    input  logic        go,
    output logic [7:0]  txd,
    output logic        tx_en,
    output logic        arb_clear,              // gtx
    input  logic [63:0] arb_linux_frames, arb_linux_drops);

// smp: samples to AD8 or AD6. The configuration is static while run = 1. One sample per cycle.
module pd_adlns_enc (
    input  logic             clk,
    input  logic             run,               // chunk_run of pd_rx_stream; 0 is a reset
    input  logic             six,               // AD6
    input  logic [1:0]       channels,          // mask
    input  logic [10:0]      payload_words,     // of 8 bytes; whole groups
    input  logic             in_valid,
    input  logic [3:0][15:0] in_data,           // 12 bits signed
    output logic             out_valid,
    output logic [63:0]      out_data);

// smp: the counterpart, in pd_tx_frontend beside pd_tx_unpack. rst also aligns it to a block.
module pd_adlns_dec (
    input  logic             clk, rst,
    input  logic             six, two_ch, ch_sel,
    input  logic             in_valid,
    output logic             in_ready,
    input  logic [63:0]      in_data,
    output logic             out_valid,
    input  logic             out_ready,
    output logic [3:0][15:0] out_data,          // {QB, IB, QA, IA}
    output logic             busy);

// gtx: arbiter. Priority: Linux > TX status > RX data. Linux is never lost.
module pd_gmii_arb #(parameter int LINUX_DEPTH = 16384) (
    input  logic       clk, rst,
    input  logic [7:0] gem_txd,  input logic gem_tx_en, gem_tx_er,
    output logic [7:0] phy_txd,  output logic phy_tx_en, phy_tx_er,
    input  logic       st_pending, st_allowed,  output logic st_go,
    input  logic [7:0] st_txd,                  input  logic st_tx_en,
    input  logic       rx_pending, rx_allowed,  output logic rx_go,
    input  logic [7:0] rx_txd,                  input  logic rx_tx_en,
    input  logic       clear,
    output logic [63:0] linux_frames, linux_drops);
// Handshake pending/go/tx_en: go in cycle t -> first byte of the preamble in t+1, then without a
// break up to the last byte of the FCS.

// gtx: the status frame. run = 0 is a reset (a frame on its way is finished).
module pd_status_framer (
    input  logic        clk, rst, run,
    input  logic [31:0] period,
    input  pd_pkg::net_cfg_t      cfg,
    input  pd_pkg::tx_in_stats_t  in_stats,
    input  pd_pkg::tx_out_stats_t out_stats,
    input  logic [31:0] capacity,
    output logic        pending, busy,
    input  logic        go,
    output logic [7:0]  txd,
    output logic        tx_en);

// grx: delay line and filter in front of the GEM, parser, FCS, staging buffer, offset.
module pd_tx_ingress #(parameter int GEM_DELAY = 64, FIFO_AW = 15, DESC_AW = 10) (
    input  logic        clk,
    input  logic [7:0]  phy_rxd,  input  logic phy_rx_dv, phy_rx_er,
    output logic [7:0]  gem_rxd,  output logic gem_rx_dv, gem_rx_er,
    input  logic        run,                    // level in grx; its edge clears state and counters
    input  logic        match_en,               // run and 1G: take frames
    input  pd_pkg::net_cfg_t cfg,
    output logic        idle,                   // after run = 0: there will be no more writes
    output logic        fifo_w_en,
    output logic [63:0] fifo_w_data,
    input  logic [FIFO_AW:0] fifo_w_level,
    output logic        desc_w_en,              // after the last data word of a datagram
    output pd_pkg::tx_desc_t desc_w_data,
    input  logic [DESC_AW:0] desc_w_level,
    output pd_pkg::tx_in_stats_t stats);

// smp: player, unpacking, interpolation, multiplexer with the DMA path.
module pd_tx_frontend #(parameter int FIFO_AW = 15, START_TIMEOUT = 1 << 19) (
    input  logic        clk, rst,
    input  logic        direct,                 // 1: feeds the DAC from here, 0: DMA path straight through
    input  logic        run,                    // its edge clears state and counters
    input  pd_pkg::fmt_t format,
    input  logic        two_ch, ch_sel,
    input  logic [1:0]  interp_log2,
    input  logic [FIFO_AW:0] start_level,       // words
    input  logic        fifo_valid,  input logic [63:0] fifo_data,  output logic fifo_ready,
    input  logic [FIFO_AW:0] fifo_level,
    input  logic        desc_valid,  input pd_pkg::tx_desc_t desc_data,  output logic desc_ready,
    input  logic        dac_req,                // util_rfifo din_valid_0
    output logic        dac_rsp_valid,          // exactly one for every dac_req
    output logic [3:0][15:0] dac_rsp_data,
    output logic        upack_rd_en,
    input  logic        upack_rd_valid,
    input  logic [3:0][15:0] upack_rd_data,
    output pd_pkg::tx_out_stats_t stats);
// run = 0: both FIFOs are read and discarded. direct = 0: every dac_req is answered, with zeros when
// util_upack2 had nothing.

// The TX session: FIFO 32768x64 and 1024 descriptors, start and stop across 4 domains, pd_bus_cdc for
// the counters, instances of pd_tx_ingress, pd_tx_frontend and pd_status_framer.
module pd_tx_session (...);
// AXI4-Lite and the registers of section 5.
module pd_regs (...);
```

`pluto_direct` is the top of the core, the block design cell. Its ports are flat (vectors, no
structs) and carry `X_INTERFACE_*` attributes:

| Group | Ports |
|---|---|
| AXI | `s_axi_lite_clk`, `s_axi_lite_rst` (active high), `s_axi_lite_*` (AXI4-Lite, 12-bit address) |
| smp | `smp_clk`, `smp_rst` |
| util_wfifo | `adc_enable_0..3`, `adc_valid`, `adc_data_0..3[15:0]` |
| util_cpack2 | `pack_enable_0..3`, `pack_valid`, `pack_data_0..3[15:0]`, `s_fifo_wr_en/data[63:0]/overflow` (from `packed_fifo_wr`), `m_fifo_wr_en/data/overflow` (to `axi_dmac`) |
| util_rfifo | `dac_req`, `dac_rsp_valid`, `dac_rsp_data_0..3[15:0]` |
| util_upack2 | `upack_rd_en`, `upack_rd_valid`, `upack_rd_data_0..3[15:0]` |
| GMII TX | `gmii_tx_clk`, `gmii_tx_rst`, `gem_txd/tx_en/tx_er`, `phy_txd/tx_en/tx_er` |
| GMII RX | `gmii_rx_clk`, `phy_rxd/rx_dv/rx_er`, `gem_rxd/rx_dv/rx_er` |
| | `speed_mode[1:0]` |

Block design interfaces: `s_axi_lite` (aximm), `s_fifo_wr` and `m_fifo_wr`
(`analog.com:interface:fifo_wr:1.0`); the other ports are `X_INTERFACE_IGNORE`. The `gmii_rx_clk`
domain has no reset: the clock may disappear, and the start of a session clears the state.

Code rules: SystemVerilog-2017 that Vivado 2026.1 synthesises and Verilator 5 accepts; 4 spaces,
lines of at most 99 characters; `always_ff`/`always_comb`, `logic`, named connections; synchronous
resets, active high; clock domain crossings only through `pd_sync`, `pd_pulse_sync`, `pd_bus_cdc`
and `pd_afifo`; `make lint TOP=<module>` without warnings; sparse comments that explain why. Every
testbench checks itself (`$fatal` on an error, `PASS` at the end, a timeout).

## 7. Kernel: `/dev/iqnet`

`IQNET_IOC_PL_START` starts reception through the FPGA: address and port of the host, `payload_len`
`decim` (0 and 1: no decimation, 2, 4, 8), and for AD8 and AD6 `codec` (`IQNET_FMT_AD8` or
`IQNET_FMT_AD6`) with `channels` (mask). `codec` 0 sends the words that the scan elements of the IIO
buffer choose. `iqnet_uapi.h` describes all ioctls in full.
Transmission and the capabilities of the bitstream:

```c
#define IQNET_FMT_CS16 0
#define IQNET_FMT_CS12 1
#define IQNET_FMT_CS8  2
#define IQNET_FMT_AD8  3
#define IQNET_FMT_AD6  4
struct iqnet_pl_tx_start {
	__s32 buffer_fd;        /* /dev/iio:deviceN of cf-ad9361-dds-core-lpc */
	__u32 host_addr;        /* IPv4 of the host, network byte order */
	__u16 host_port;        /* port of the TX socket of the host, network byte order */
	__u16 local_port;       /* port of the board, network byte order */
	__u32 format;           /* IQNET_FMT_* */
	__u32 channels;         /* mask 1, 2 or 3 */
	__u32 interp;           /* 0/1, 2, 4, 8 */
	__u32 start_level;      /* bytes; 0 = half of the FIFO */
	__u32 status_period_us; /* 0 = 200 */
	__u32 flags;            /* 0 */
	__u32 reserved[6];      /* 0 */
};
struct iqnet_pl_tx_stats {
	__u64 datagrams, bytes, consumed, received, underflow_samples;
	__u32 underflows, gaps, late, drops, bad, fill, fifo_bytes, running; /* running: TX session active */
};
#define IQNET_IOC_PL_TX_START _IOW(IQNET_IOC_MAGIC, 6, struct iqnet_pl_tx_start)
#define IQNET_IOC_PL_TX_STOP  _IO(IQNET_IOC_MAGIC, 7)
#define IQNET_IOC_PL_TX_STATS _IOR(IQNET_IOC_MAGIC, 8, struct iqnet_pl_tx_stats)
struct iqnet_pl_caps {      /* without a streamer: present = 0, the maxima and channels = 1 */
	__u32 present, version, tx, max_decim, max_interp, channels, tx_fifo_bytes, adlns;
};
#define IQNET_IOC_PL_CAPS     _IOR(IQNET_IOC_MAGIC, 9, struct iqnet_pl_caps)
```

- `status_period_us` is 0 or 10 to 1000000, otherwise `-EINVAL`; so is a `start_level` above the size
  of the FIFO. `-EOPNOTSUPP` if `CAPS` lacks what is asked for.
- RX and TX sessions are independent (one of each). Closing an fd of `/dev/iqnet` stops only what was
  started from it. After STOP, `RX_DECIM` and `RX_CODEC` return to 0.
- The IIO TX buffer has to be enabled (after TX_START), because that makes the driver switch
  `axi_ad9361` to DATA_SEL_DMA. All scan elements are enabled whatever the channel mask is: a channel
  without one would play the DDS, while the PL feeds it zeros.
- Start order of RX with `path=pl`: first `buffer/enable` = 1, then PL_START. `buffer/enable` is what
  hands the scan elements to the PL, and the streamer sends from the moment it is `armed`; the other
  way round the first samples would have the format of the previous stream.
- Two channels in CS8 and CS12 need the scan masks 0x05 and 0x0A, which kernel patch `0013` adds.
- Stop order of TX: TX_STOP, then `buffer/enable` = 0 (a buffer in use answers `-EBUSY`).

## 8. Control: TCP 30433

ASCII lines, each ending in `\n`. `iqnet_proto.h` has the full description.

```
START <udp_port> <cs12|cs8|cs16|ad8-b32|ad6-b32> [path=kernel|pl] [payload=<bytes>] [channels=1|2|3]
      [decim=1|2|4|8] [blocks=<n>] [block_size=<bytes>] [gso=<segs>]
   -> OK <payload_len> <block_size>
STOP    -> OK
STATS   -> STATS datagrams= bytes= overflows= running= path= linux_frames= linux_drops= fifo_hwm= ...
TXSTART <host_udp_port> <cs12|cs8|cs16|ad8-b32|ad6-b32> [channels=1|2|3] [interp=1|2|4|8]
        [start_level=<bytes>] [status_us=<n>]
   -> OK <board_udp_port> <fifo_bytes> <max_payload>
TXSTOP  -> OK
TXSTATS -> TXSTATS datagrams= bytes= consumed= received= underflows= underflow_samples= gaps=
           late= drops= bad= fill= fifo_bytes= running=
CAPS    -> CAPS pl=<0|1> tx=<0|1> decim=<max> interp=<max> channels=<1|2> adlns=<0|1>
```

- An error is `ERR <explanation>`. `channels` is a bit mask. `path=pl` streams straight from the FPGA,
  `path=kernel` (the default) goes through `iqnet.ko` and the CPU; `blocks`, `block_size` and `gso`
  apply only to the latter, and `decim` only to `path=pl` (`decim=1` is allowed for both).
- `ad8-b32` and `ad6-b32` need `path=pl` and a bitstream with the codec (`adlns=1` in CAPS). Without
  `payload=` the daemon takes 1320 and 1200; a payload that is no multiple of the group is an error.
  `<max_payload>` of TXSTART is a multiple of the group too.
- The daemon serves up to 4 connections at a time, with one RX and one TX stream per board; anything
  more gets `ERR busy...`. Closing a connection stops only what it started. STOP or TXSTOP of somebody
  else's stream is `ERR busy...`, without a stream it is `OK`.
- `status_us` is 10 to 1000000. `channels` in CAPS is the smaller of what the bitstream and the mode
  of the AD9361 allow. The daemon checks that the payload of two-channel CS12 is a multiple of 48.
- If the local oscillator of a direction is off (SoapySDR turns it off in `closeStream`), the daemon
  turns it on for the time of the stream.
- `iqnet_proto.h` is identical, byte for byte, in `tezuka_fw/package/iqnet-kmod/src/` and
  `SoapyPlutoPAPR/iqnet/`.

## 9. Host

The core in `SoapyPlutoPAPR/iqnet/` does the streams, the conversion of the samples and the control of
the AD9361. The SoapySDR module links it; the layers in `host/` use its C interface `iqnet.h`
([host.md](host.md) has a picture). Each stream has one libuv loop and one I/O thread. For RX the
thread fills a ring, for TX it sends what the credit of the board allows.

Automatic wire format (`IQNET_WIRE_AUTO`): the first of CS16, CS12 and CS8 that fits the gigabit with
1 % to spare. If none does, AD6, if the board has the codec; otherwise CS8 with a warning. AD8 is
only taken when it is asked for.

SoapySDR (`driver=tezuka`):

- `tezuka_tx_transport=iio|udp`: `udp` by default with `tezuka_transport=udp` and
  `tezuka_udp_path=pl`, otherwise `iio`.
- The TX format on the wire is the same `tezuka_format` (CS16, CS12, CS8, AD8 or AD6). Host formats: CF32, CS16,
  CS12, CS8. The full scale of host CS16 is 32767 in TX (aligned to the high end, as with IIO) and
  2047 in RX.
- Channel 0, 1 or both, for RX and TX. One stream per direction: a second `setupStream` without
  `closeStream` is an error. Both channels are one stream with `{0, 1}`.
- `writeStream` waits for credit for up to `timeoutUs`; `SOAPY_SDR_END_BURST` sets EOB and fills an
  incomplete datagram with zeros. `readStreamStatus` returns `SOAPY_SDR_UNDERFLOW` for every new
  underflow, otherwise `SOAPY_SDR_TIMEOUT`.
- **Decimation and interpolation in the PL** through the settings API of SoapySDR, per direction and
  channel: key `decimation` for RX, `interpolation` for TX, values 1, 2, 4, 8, and the same keys as
  device arguments. Only with `path=pl`. `setSampleRate` is the rate on the host; the AD9361 runs at
  `rate x decimation`. It has one rate for RX and TX, so `getSampleRate` always returns the real one.
  A change while the stream is active is an error (`std::runtime_error`). If the AD9361 cannot run at
  what the requested rate needs with the new factor, the factor is accepted with a warning and the
  rate has to be set again.
- More device arguments: `tezuka_udp_ctrl_port` (30433), `tezuka_tx_start_level` (`start_level=` of
  TXSTART).

## 10. Firmware

The board `plutodirect` in `tezuka_fw` has its own defconfig, device tree and bitstream
`pluto_direct.xsa`, and shares the other board files with `plutoskyr2`. Its device tree has no
`adi,axi-decimation-core-available` and `adi,axi-interpolation-core-available`, because the filters
here are our own. The node of the PL bus is called `/pl-axi` and not `/fpga-axi@0`, so that the U-Boot
script for 1R1T mode leaves the device tree alone.
