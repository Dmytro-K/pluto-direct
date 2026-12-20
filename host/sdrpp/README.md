# pluto-direct source for SDR++

A module that adds the source "pluto-direct" to [SDR++](https://github.com/AlexandreRouma/SDRPlusPlus). The samples go straight from the FPGA of the board to SDR++ over UDP. Receive only: SDR++ cannot transmit.

You need an SDR++ of 2024-04-27 or later. On Windows take the [nightly build](https://www.sdrpp.org/nightly): the release 1.0.4 is too old. SDR++ itself is not built here, only its headers are used.

> [!NOTE]
> Tested on Linux against a model of the board. Not built with Visual Studio and not tried on Windows, on macOS or with the board yet.

All commands are for the root of this repository. What is the same for all programs (firewall, receive buffer, network) is in [docs/host.md](../../docs/host.md).

## Windows

You need Visual Studio 2022 with "Desktop development with C++", Git and Python. MinGW does not work: the official SDR++ is built with Visual Studio, and a C++ module has to come from the same compiler.

Use the "x64 Native Tools Command Prompt for VS 2022". `C:\sdrpp_windows_x64` is the unpacked SDR++, the folder with `sdrpp.exe`.

```bat
git submodule update --init SoapyPlutoPAPR
git clone --depth 1 https://github.com/AlexandreRouma/SDRPlusPlus build\sdrpp-src
git clone --depth 1 --branch v1.53.0 https://github.com/libuv/libuv build\libuv-src
cmake -S host\sdrpp -B build\sdrpp -G "Visual Studio 17 2022" -A x64 -DSDRPP_SOURCE_DIR=%CD%\build\sdrpp-src -DLIBUV_SOURCE_DIR=%CD%\build\libuv-src -DSDRPP_DIR=C:\sdrpp_windows_x64
cmake --build build\sdrpp --config Release
python host\sdrpp\install.py build\sdrpp\Release\pluto_direct_source.dll --sdrpp C:\sdrpp_windows_x64
```

- The release has no import libraries, so CMake makes them from `sdrpp_core.dll` and `volk.dll`. If the linker misses a symbol, the headers and the release do not match: take both from the same time.
- libuv may come from vcpkg too: leave out `LIBUV_SOURCE_DIR` and add `-DCMAKE_TOOLCHAIN_FILE=<vcpkg>\scripts\buildsystems\vcpkg.cmake -DVCPKG_TARGET_TRIPLET=x64-windows-static-md`.
- `libiio.dll` and `libad9361.dll` control the radio. They have to be beside `sdrpp.exe`; the official package has them there for its own PlutoSDR source.
- The samples come to UDP port 30432. Allow `sdrpp.exe` in the Windows firewall when it asks.

## Linux

You need SDR++, libuv with its development files, libiio 0.x and libad9361.

```bash
git submodule update --init SoapyPlutoPAPR
git clone --depth 1 https://github.com/AlexandreRouma/SDRPlusPlus build/sdrpp-src
cmake -S host/sdrpp -B build/sdrpp -DSDRPP_SOURCE_DIR=$PWD/build/sdrpp-src && cmake --build build/sdrpp -j
python3 host/sdrpp/install.py build/sdrpp/pluto_direct_source.so
```

## What install.py does

It copies the module and adds the source to `config.json` of SDR++; the old file stays beside it as a `.bak`. SDR++ must have run once and must be closed, because it writes this file on exit.

On Linux the module goes to `~/.config/sdrpp/modules`. `sudo python3 host/sdrpp/install.py build/sdrpp/pluto_direct_source.so --plugins /usr/lib/sdrpp/plugins --root ~/.config/sdrpp` puts it into the directory of SDR++ instead. `--root` is the directory of `config.json`. Use one of the two ways: SDR++ loads its own directory first and ignores a second copy. So without `--plugins` the installer stops if a copy is there.

By hand: copy the module to the module directory of SDR++, then add `pluto_direct_source` in the menu "Module Manager".

## Use

Choose "pluto-direct" in the menu "Source", enter the address of the board and press Play.

| Setting | Meaning |
|---|---|
| Samplerate | samples per second in SDR++ |
| Network Format | samples in the network. Auto takes the best one that fits into the gigabit: CS16 up to 29 MSPS, CS12 up to 39 MSPS, CS8 above |
| Decimation | in the FPGA. Auto takes the smallest one that the AD9361 can do the rate with |
| Channel | A or B |
| Bandwidth | analog filter of the AD9361. Auto follows the sample rate |
| Gain Mode, Gain | gain control of the AD9361, or a fixed gain of 0 to 71 dB |

The last line shows the state. SDR++ shows "playing" even if the connection has failed, so look there. More is in the log (Windows: start `sdrpp.exe -c`).

These settings are only in `pluto_direct_source_config.json`, beside `config.json`. Change them while SDR++ is closed:

| Key | Meaning |
|---|---|
| `controlPort` | TCP port of the board, 30433 |
| `rxPort` | UDP port on this computer, 30432 |
| `payload` | I/Q bytes per datagram, 1440. With jumbo frames 8952 |

## Lost samples

The last line of the menu counts them: `Receiving CS12, lost samples: 0`. The log tells the total after a stop: `lost samples: 4320 in 1 gaps`. Nothing is filled in, so the signal jumps there. Lower the rate, choose CS12 or CS8, and on Linux raise the receive buffer: `sudo sysctl -w net.core.rmem_max=33554432`.

## Other ways to build

`-DIQNET_SOURCE_DIR=...` takes the iqnet library from another place. `-DIQNET_LIBRARY=... -DIQNET_INCLUDE_DIR=...` uses a built one; on Windows give `iqnet.lib`, and `iqnet.dll` has to lie beside `sdrpp.exe`, not in `modules`.

macOS is prepared in `CMakeLists.txt` but was never tried.

## Tests

Linux only. They use a model of the board on localhost and need no screen.

```bash
cmake -S SoapyPlutoPAPR -B build/soapy-test -DTEZUKA_BUILD_TESTS=ON && cmake --build build/soapy-test -j
cmake -S host/sdrpp -B build/sdrpp -DSDRPP_SOURCE_DIR=$PWD/build/sdrpp-src -DPLUTO_DIRECT_BUILD_TESTS=ON && cmake --build build/sdrpp -j
ctest --test-dir build/sdrpp --output-on-failure
```

`-DIQNET_BUILD=...` names another directory than `build/soapy-test`. `sdrpp_server` runs the module inside of an installed SDR++ in server mode and is skipped if there is none.

## License

The source is under BSD-2-Clause. The built module contains parts of SDR++ and works only with it, so the binary is under GPL-3.0: whoever passes it on has to offer the source.
