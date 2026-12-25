# URH with pluto-direct

Adds the device **Pluto-direct** to [Universal Radio Hacker](https://github.com/jopohl/urh) 2.10. Recording, sending, the spectrum analyzer, the protocol sniffer, the simulator and the command line use it like any other SDR. The samples go straight between URH and the FPGA of the board over UDP.

The package `urh_pluto_direct` is pure Python and calls the C library `iqnet`. URH itself is not changed.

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

2. Then one of these two ways.

**With pip.** Take the 64-bit Python 3.13 from python.org, the only version URH has a wheel for:

```bat
py -3.13 -m venv urh
urh\Scripts\pip install build\dist\urh_pluto_direct-1.0.0-py3-none-mingw_x86_64_ucrt_gnu.win_amd64.whl
urh\Scripts\urh-pluto-direct
```

**As a plugin folder**, for URH from the Windows installer. Unpack `build\dist\PlutoDirect-1.0.0-win_amd64.zip` into `_internal\urh\plugins` of the installation, so that `plugins\PlutoDirect\device.py` is there. This needs administrator rights. The device is then in the normal URH, but not in `urh_cli`. The folder also works in `urh/plugins` of a URH installed with pip.

## Linux

You need URH, pip, libuv, libiio 0.x, libad9361, SoapySDR (only for the build) and their development files.

```bash
git submodule update --init SoapyPlutoPAPR
cmake -S SoapyPlutoPAPR -B build/soapy -DCMAKE_BUILD_TYPE=Release && cmake --build build/soapy -j
python3 host/mkwheel.py -o build/dist build/soapy/iqnet/libiqnet.so.1
python3 -m pip install --user --break-system-packages build/dist/urh_pluto_direct-1.0.0-py3-none-linux_x86_64.whl
~/.local/bin/urh-pluto-direct
```

With `--user` pip writes only to `~/.local`. The other option makes it do so on systems that reserve `pip` for virtual environments; an old `pip` does not know it, leave it out there.

## More about the installation

- After an installation with pip start URH with `urh-pluto-direct`, and its command line with `urh-pluto-direct-cli`. The commands `urh` and `urh_cli` do not know the device.
- The library is looked for in `IQNET_LIB` (full path), then in the package, then in the system.
- Without installing anything:

  ```bash
  PYTHONPATH=host/urh IQNET_LIB=$PWD/build/soapy/iqnet/libiqnet.so.1 python3 -m urh_pluto_direct
  ```

## Use

Choose **Pluto-direct** as the device and enter the IP address of the board. It is remembered.

| Setting | Meaning |
|---|---|
| Sample rate | 65.1 kHz to 61.44 MHz. Decimation and interpolation in the FPGA are chosen for you |
| Bandwidth | limited to what the AD9361 can do, at least 200 kHz |
| Gain, receive | 0 to 71 dB, automatic gain control is off |
| Gain, send | 0 dB is full power, -89 dB the least. **Begin low**, and with a load or an attenuator. It is the scale of URH; the other programs count from 0 (least) to 89 (full power) |
| Channel | RX1 or RX2, TX1 or TX2 |

Nothing but you chooses full power. URH remembers one gain for all devices; 0 or more from there does not count here, and the dialog begins at -67 dB. So 0 dB has to be chosen anew in every dialog. `urh-pluto-direct-cli` sends with -60 dB if neither `-g` nor the project file gives a gain below 0.

```bash
urh-pluto-direct-cli -d Pluto-direct -di 192.168.1.20 -f 433.92e6 -s 2e6 -g 40 --parameters 0 100% -rx -r -rt 5 -file signal.cs16
```

- **Network format.** The best one that fits the gigabit: CS16 up to 29 MSPS, CS12 up to 39 MSPS, CS8 up to 58 MSPS, and the compressed AD6 above.
- **Fast recordings.** Switch *DC correction* off above about 40 MSPS: URH cannot do it fast enough.
- **Sending** counts what the board has played. *Sending finished* means that the last sample has left the FIFO. After a pause it goes on a few milliseconds before the place where it stopped.
- **Simulator.** The AD9361 has one sample rate for both directions. Set the same one for receiving and sending.
- **Firewall.** Received data comes from UDP port 30432 of the board to a port that changes.

## Lost samples

Lost samples become zeros, so the recording keeps its time scale. The dialog and the log say how many, at most once per second: `Lost samples: 1080 in 1 gaps, zeros replace them`. On Linux raise the receive buffer: `sudo sysctl -w net.core.rmem_max=33554432`.

After sending the dialog tells if something went wrong: `2 underflows and 0 lost datagrams`. An underflow means that the data came too late and the board sent zeros.

## How it works

- `register.py` makes the device known. URH has no interface for that, so it replaces a few methods, and refuses a URH that does not look as expected.
- `device.py` is the device. URH starts a process of its own for every stream, and only this process loads the library. Up to 64 MiB of samples wait there while URH is busy.
- `board.py` is the board as URH needs it, `iqnet.py` calls the library.

## Tests

They use a model of the board on localhost, open no window, and are skipped without URH. `python3` has to be the Python of URH, with pytest.

```bash
cmake -S SoapyPlutoPAPR -B build/soapy-test -DTEZUKA_BUILD_TESTS=ON && cmake --build build/soapy-test -j
python3 -m pytest host/urh/tests
```

`IQNET_BUILD` names another directory than `build/soapy-test`.

## License

BSD-2-Clause, with no code of URH, which is under GPL-3.0. A wheel also contains the library `iqnet` (MIT). The one for Windows has libuv (MIT) in it, and libiio and libad9361 (LGPL-2.1) with their libraries beside it. Before you pass it on, add their license texts with `--license` of `mkwheel.py`.
