# SPDX-License-Identifier: BSD-2-Clause
"""A model of the board on localhost, for the tests of all programs.

It comes from the build of SoapyPlutoPAPR with -DTEZUKA_BUILD_TESTS=ON, as do the iqnet library
and the fake libiio. IQNET_BUILD names the directory of that build if it is not build/soapy-test.
"""
import os
import socket
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUILD = Path(os.environ.get("IQNET_BUILD") or ROOT / "build/soapy-test").resolve()
LIBRARY = BUILD / "iqnet/libiqnet.so.1"
FAKE_IIO = BUILD / "test/libfake_iio.so"
SERVER = BUILD / "test/fake_board_server"

# for the program that uses the library
ENVIRONMENT = {"IQNET_LIB": str(LIBRARY), "IQNET_LIBIIO": str(FAKE_IIO),
               "IQNET_LIBAD9361": str(FAKE_IIO)}


def missing():
    """Why there can be no test, or None."""
    if sys.platform != "linux":
        return "the fake board needs Linux"
    for path in (LIBRARY, FAKE_IIO, SERVER):
        if not path.exists():
            return f"{path} is missing: build SoapyPlutoPAPR with its tests, or set IQNET_BUILD"
    return None


class FakeBoard:
    """The program fake_board_server; `fake_board_server --help` lists the options."""

    def __init__(self, directory, *options):
        self._log = directory / "board.log"
        self.state = directory / "radio.txt"  # the settings of the fake AD9361
        self.played = directory / "played.iq"  # int16, what the board has transmitted
        self._server = subprocess.Popen(
            [SERVER, "--state", self.state, "--log", self._log, "--tx-file", self.played,
             *options], stdout=subprocess.PIPE, text=True)
        values = dict(self._server.stdout.readline().strip().split("=", 1) for _ in range(2))
        self.port = int(values["IQNET_TEST_PORT"])
        self.environment = {"FAKE_IIO_STATE": values["FAKE_IIO_STATE"]}

    def close(self):
        self._server.terminate()
        self._server.wait(10)
        self._server.stdout.close()

    def fault(self, command):
        """Such as "GAP 3", "SKIP 3", "MUTE 1" or "HANGUP"."""
        with socket.create_connection(("127.0.0.1", self.port), timeout=5) as connection:
            connection.sendall(f"FAKE {command}\n".encode())
            assert connection.recv(100) == b"OK\n"

    def log(self):
        """The lines the board has received."""
        return self._log.read_text().splitlines() if self._log.exists() else []

    def starts(self):
        """The commands that have started a stream, RX and TX."""
        return [line for line in self.log() if line.startswith(("START", "TXSTART"))]

    def radio(self, name):
        """A setting such as "voltage0|in|hardwaregain" or "phy_rate", None if there is none."""
        for line in self.state.read_text().splitlines() if self.state.exists() else ():
            key, _, value = line.partition("=")
            if key in (name, "ad9361-phy|" + name):
                return value
        return None
