# GNU Radio blocks

Two blocks for GNU Radio 3.10: **pluto-direct Source** receives and **pluto-direct Sink** transmits. The samples go straight between GNU Radio and the FPGA of the board over UDP. SoapySDR is not needed.

The package `gr_iqnet` is pure Python and calls the C library `iqnet`. So nothing has to be compiled for a certain version of Python or GNU Radio.

> [!NOTE]
> Tested on Linux against a model of the board. Not tried on Windows, on macOS or with the board yet.

All commands are for the root of this repository. What is the same for all programs (firewall, receive buffer, network) is in [docs/host.md](../../docs/host.md).

## Windows

1. Make the packages once in the shell "MSYS2 UCRT64" of [MSYS2](https://www.msys2.org). They work on every PC, also without MSYS2:

   ```bash
   pacman -S --needed git mingw-w64-ucrt-x86_64-{gcc,cmake,ninja,pkgconf,libuv,libiio,libad9361-iio,soapysdr,python}
   git submodule update --init SoapyPlutoPAPR
   cmake -G Ninja -S SoapyPlutoPAPR -B build/soapy -DCMAKE_BUILD_TYPE=Release
   cmake --build build/soapy --target iqnet_bundle
   python host/mkwheel.py -o build/dist build/soapy/iqnet-windows
   ```

2. Install the wheel into the Python of GNU Radio. The second command shows the blocks to GNU Radio Companion (GRC). With [radioconda](https://github.com/ryanvolz/radioconda), in its prompt:

   ```bat
   python -m pip install build\dist\gr_iqnet-1.0.0-py3-none-mingw_x86_64_ucrt_gnu.win_amd64.whl
   python -m gr_iqnet install
   ```

   For the GNU Radio of MSYS2, in the shell "MSYS2 UCRT64". `pip` is a package of its own there:

   ```bash
   pacman -S --needed mingw-w64-ucrt-x86_64-{gnuradio,python-pip}
   python -m pip install --user --break-system-packages build/dist/gr_iqnet-1.0.0-py3-none-mingw_x86_64_ucrt_gnu.win_amd64.whl
   python -m gr_iqnet install --user
   ```

## Linux

You need GNU Radio, pip, libuv, libiio 0.x, libad9361, SoapySDR (only for the build) and their development files.

```bash
git submodule update --init SoapyPlutoPAPR
cmake -S SoapyPlutoPAPR -B build/soapy -DCMAKE_BUILD_TYPE=Release && cmake --build build/soapy -j
python3 host/mkwheel.py -o build/dist build/soapy/iqnet/libiqnet.so.1
python3 -m pip install --user --break-system-packages build/dist/gr_iqnet-1.0.0-py3-none-linux_x86_64.whl
python3 -m gr_iqnet install
```

With `--user` pip writes only to `~/.local`. The other option makes it do so on systems that reserve `pip` for virtual environments; an old `pip` does not know it, leave it out there.

## More about the installation

- `python -m gr_iqnet install` copies the block descriptions into the installation of GNU Radio, or into your own GRC directory if that cannot be written. Run it again after every update. `uninstall` removes them; do it before `pip uninstall gr_iqnet`.
- `python -m gr_iqnet info` tells which library is used and whether GRC will find the blocks.
- The library is looked for in `IQNET_LIB` (full path), then in the package, then in the system.
- Without installing anything:

  ```bash
  export PYTHONPATH=$PWD/host/gnuradio GRC_BLOCKS_PATH=$PWD/host/gnuradio/gr_iqnet/grc IQNET_LIB=$PWD/build/soapy/iqnet/libiqnet.so.1
  ```

## Use

The blocks are in the category **pluto-direct** of GRC. `examples/` has a spectrum display and a tone transmitter:

```bash
grcc -o build host/gnuradio/examples/rx_spectrum.grc && python3 build/rx_spectrum.py --host 192.168.1.20
```

In Python:

```python
import gr_iqnet
source = gr_iqnet.source(host="192.168.1.20", samp_rate=4e6, center_freq=433.92e6, gain0=40)
```

Keep every block in a variable, as here: GNU Radio itself does not keep Python blocks alive.

- **Rate.** `samp_rate` is the rate on the computer. The AD9361 runs `decimation` or `interpolation` times faster, between 0.52 and 61.44 MSPS; *Automatic* takes the smallest factor that works. It chooses the factor while the flowgraph is stopped and keeps it while it runs. For a rate that changes at run time choose a fixed factor that covers the whole range: 4 does 250 kSPS to 15 MSPS. The AD9361 has one rate for both directions, so with a source and a sink `samp_rate * decimation` must equal `samp_rate * interpolation`. If not, the start logs an error. If only one of them changes it while both run, the tags of the source tell the new rate.
- **Gain.** RX 0 to 71 dB. TX 0 to 89 dB, where 89 is full power and 0 the least. **Begin low**, and with a load or an attenuator.
- **Network format.** *Automatic* takes the best one that fits the gigabit at the start (CS16 up to 29 MSPS, CS12 up to 39 MSPS, CS8 up to 58 MSPS, AD6 above; half of it with two channels), and keeps it until the stop. AD8-B32 and AD6-B32 are [compressed](../../docs/usage.md#compressed-formats).
- **Full scale.** Float 1.0, int8 127, int16 32767 (RX: 32752, the 12 bits of the AD9361 times 16).
- **Bursts.** A tag `tx_eob` on the last sample ends a transmission. With *Length Tag Name* the sink takes tagged streams instead (`packet_len`) and drops samples outside of packets. The tags are read from the first input.
- **Messages to `cmd`.** A pair such as `(freq . 100e6)`, which the frequency sink sends on a double click, or a dictionary with `freq`, `rate`, `bandwidth`, `gain`, `gain_mode` (source only: True, False, `off`, `slow`, `fast`, `hybrid`) and `chan` (0 = A, 1 = B; without it all channels in use).
- **Two boards** on one computer need different *Data UDP Ports*.

## Lost samples

Nothing is filled in: after a gap the stream goes on with the next sample that came. You see it in four places.

1. The log, at most once per second: `iqnet_source :warning: lost samples: 4320 in 1 gaps since the start`
2. Tags on the first sample after the gap, on every output: `rx_time`, `rx_rate`, `rx_freq`. `rx_time` is the pair (whole seconds, fraction) since the start of the stream. Between two tags it should grow by the number of samples between them divided by `rx_rate`; if it grows more, the rest is the gap. The Tag Debug block prints them. The same tags come at the start, after retuning and after a change of the rate.
3. The message port `status`, as often as the log: `((lost_samples . 4320) (gaps . 1))`. Connect it to Message Debug, as the examples do.
4. The methods `gaps()` and `lost_samples()` (per channel). In GRC a Function Probe with the block ID and one of these names makes a variable of it.

All counters begin at 0 with every start. For the sink they are `underflows` (the board ran out of samples and sent zeros) and `lost_datagrams` (did not arrive, or too late), with the methods `underflows()` and `lost_datagrams()`; there are no tags.

If samples are lost: lower the rate, choose CS12, CS8 or AD6-B32, and on Linux raise the receive buffer: `sudo sysctl -w net.core.rmem_max=33554432`. Avoid slow blocks written in Python in the same flowgraph, as they share one interpreter lock.

## Good to know

- The constructor connects to the board and raises an error if that fails. What goes wrong later is in the log. If the board ends the stream, the block finishes, as at the end of a file.
- A retune tag marks the first sample read after the change. Samples that were already on their way come after it as well.
- *Radio Control: Off* streams without libiio and leaves the radio as it is. Then `samp_rate` has to be the real rate.
- The blocks set the switch interval of Python to 0.1 ms, if it is longer, for the whole program.

## Tests

They use a model of the board on localhost and are skipped without GNU Radio. `python3` has to be the Python of GNU Radio, with pytest, numpy and PyYAML.

```bash
cmake -S SoapyPlutoPAPR -B build/soapy-test -DTEZUKA_BUILD_TESTS=ON && cmake --build build/soapy-test -j
python3 -m pytest host/gnuradio/tests
```

`IQNET_BUILD` names another directory than `build/soapy-test`.

## License

BSD-2-Clause. A wheel also contains the library `iqnet` (MIT). The one for Windows has libuv (MIT) in it, and libiio and libad9361 (LGPL-2.1) with their libraries beside it. Before you pass it on, add their license texts with `--license` of `mkwheel.py`.
