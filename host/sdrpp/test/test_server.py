#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Test of the built module inside of a real SDR++ in server mode, without a screen and a board.

The board is ../../tests/fake_board.py, everything stays on 127.0.0.0/8. SDR++ gets
its own configuration with no other module, so it touches neither radio hardware nor the settings
of the user. Exit status 77: something that is needed is missing, the test was skipped.
"""
import argparse
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

from sdrpp_client import Client

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT.parent / "tests"))

import fake_board  # noqa: E402

SKIPPED = 77
INSTALLER = ROOT / "install.py"
HOST = "##pluto_direct_host"
RATE = "##pluto_direct_rate"
FORMAT = "##pluto_direct_format"
DECIMATION = "##pluto_direct_decimation"
CHANNEL = "##pluto_direct_channel"
BANDWIDTH = "##pluto_direct_bandwidth"
GAIN_MODE = "##pluto_direct_gain_mode"
GAIN = "##pluto_direct_gain"
options = None


def free_port(kind):
    with socket.socket(socket.AF_INET, kind) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_for(condition, seconds=5.0):
    """The first true value of the condition, otherwise the last one."""
    end = time.monotonic() + seconds
    while True:
        value = condition()
        if value or time.monotonic() > end:
            return value
        time.sleep(0.02)


class Board(fake_board.FakeBoard):
    def __init__(self, directory, *arguments):
        super().__init__(directory, "--pattern", "tone", *arguments)

    def rx(self, name, channel=0):
        return self.radio(f"voltage{channel}|in|{name}")

    def frequency(self):
        return self.radio("altvoltage0|out|frequency")


class Server:
    """SDR++ with nothing but the module under test."""

    def __init__(self, directory, board, **settings):
        self.root = directory / "root"
        self.root.mkdir()
        (directory / "plugins").mkdir()
        (self.root / "config.json").write_text(json.dumps({
            "modulesDirectory": str(directory / "plugins"), "source": "pluto-direct",
            "modules": [], "moduleInstances": {}}))
        self.settings_path = self.root / "pluto_direct_source_config.json"
        self.settings_path.write_text(json.dumps({
            "host": "127.0.0.1", "controlPort": board.port,
            "rxPort": free_port(socket.SOCK_DGRAM), "samplerate": 2000000, **settings}))
        # --force: another SDR++ of the user may run meanwhile
        subprocess.run([sys.executable, INSTALLER, options.module, "--root", self.root,
                        "--force"], check=True, stdout=subprocess.DEVNULL)

        port = free_port(socket.SOCK_STREAM)
        self.log_path = directory / "sdrpp.log"
        with open(self.log_path, "w", encoding="utf-8") as log:
            self.process = subprocess.Popen(
                # or the log would stay in SDR++ until it ends
                ["stdbuf", "-oL", options.sdrpp, "--server", "--addr", "127.0.0.1", "--port",
                 str(port), "--root", self.root],
                env={**os.environ, **fake_board.ENVIRONMENT, **board.environment},
                stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                # a background job of a shell ignores it, and the child would too
                preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
        wait_for(lambda: self.process.poll() is not None or self.listens(port), 20)
        if self.process.poll() is not None:
            raise RuntimeError("SDR++ does not start:\n" + self.log())
        self.client = Client(port)

    @staticmethod
    def listens(port):
        # looking does not count as the one client the server takes
        pattern = f"0100007F:{port:04X} 00000000:0000 0A"
        return pattern in Path("/proc/net/tcp").read_text()

    def log(self):
        return self.log_path.read_text(errors="replace")

    def settings(self):
        return json.loads(self.settings_path.read_text())

    def interrupt(self):
        """As Ctrl+C; returns the exit status and the seconds it took."""
        begin = time.monotonic()
        self.process.send_signal(signal.SIGINT)
        return self.process.wait(20), time.monotonic() - begin

    def close(self):
        self.client.close()
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait()


class ServerTest(unittest.TestCase):
    def begin(self, *board_arguments, **settings):
        directory = tempfile.TemporaryDirectory(prefix="pluto-direct-")
        self.addCleanup(directory.cleanup)
        self.board = Board(Path(directory.name), *board_arguments)
        self.addCleanup(self.board.close)
        self.server = Server(Path(directory.name), self.board, **settings)
        self.addCleanup(self.server.close)
        self.client = self.server.client

    def status(self, pattern, seconds=5.0):
        """Wait for a status line."""
        menu = wait_for(lambda: (lambda m: m if re.search(pattern, m.text) else None)(
            self.client.menu()), seconds)
        self.assertIsNotNone(menu, f"no status '{pattern}' but '{self.client.menu().text}'\n"
                                   + self.server.log())
        return menu

    def becomes(self, expected, function):
        wait_for(lambda: function() == expected)
        self.assertEqual(function(), expected)

    def receives_tone(self):
        frequency, amplitude = self.client.tone()
        self.assertAlmostEqual(frequency, 1 / 16, places=4)
        self.assertAlmostEqual(amplitude, 0.5, places=2)

    def timed(self, function):
        begin = time.monotonic()
        function()
        self.client.menu()  # answered after the command is done
        return time.monotonic() - begin

    def test_receive(self):
        self.begin()
        self.assertEqual(self.client.rate, 2e6)
        self.assertEqual(self.client.menu().text, "")
        self.client.tune(433.92e6)  # before the start
        self.client.start()
        menu = self.status("^Receiving CS16, lost samples: 0$")
        self.receives_tone()
        self.assertEqual(self.board.frequency(), "433920000")
        self.assertEqual(self.board.rx("rf_bandwidth"), "2000000")  # automatic
        self.assertEqual(self.board.rx("gain_control_mode"), "slow_attack")
        self.assertEqual(self.board.rx("rf_port_select"), "A_BALANCED")
        for widget in (HOST, RATE, FORMAT, DECIMATION, CHANNEL, GAIN):
            self.assertTrue(menu.disabled[widget], widget)
        for widget in (BANDWIDTH, GAIN_MODE):
            self.assertFalse(menu.disabled[widget], widget)

        begin, samples = time.monotonic(), self.client.received
        time.sleep(2)
        rate = (self.client.received - samples) / (time.monotonic() - begin)
        self.assertAlmostEqual(rate / 2e6, 1.0, delta=0.03)
        self.client.stop()
        menu = self.client.menu()
        self.assertEqual(menu.text, "")
        self.assertFalse(menu.disabled[HOST])
        self.becomes("1", lambda: self.board.radio("altvoltage0|out|powerdown"))

    def test_radio_settings(self):
        self.begin()
        self.client.start()
        self.status("Receiving")
        for n in range(200):  # a mouse on the scale
            self.client.tune(100e6 + n * 1e3)
        self.becomes("100199000", self.board.frequency)

        self.client.choose(GAIN_MODE, "AGC fast")
        self.becomes("fast_attack", lambda: self.board.rx("gain_control_mode"))
        menu = self.client.choose(GAIN_MODE, "Manual")
        self.assertFalse(menu.disabled[GAIN])
        self.becomes("manual", lambda: self.board.rx("gain_control_mode"))
        self.becomes("40", lambda: self.board.rx("hardwaregain"))
        self.client.set(GAIN, 33.0)
        self.becomes("33", lambda: self.board.rx("hardwaregain"))
        self.client.choose(BANDWIDTH, "5 MHz")
        self.becomes("5000000", lambda: self.board.rx("rf_bandwidth"))
        self.client.choose(BANDWIDTH, "Auto")
        self.becomes("2000000", lambda: self.board.rx("rf_bandwidth"))
        self.receives_tone()

        # what the radio refuses is said, and forgotten when it is right again
        self.client.tune(1e3)
        self.status("^Receiving .*tunes from 46 to 6000 MHz$")
        self.client.tune(200e6)
        self.status("^Receiving CS16, lost samples: 0$")
        self.assertEqual(self.board.frequency(), "200000000")

    def test_settings_are_kept(self):
        self.begin(samplerate="nonsense", decimation=3, gain=1000.0, channel=None)
        menu = self.client.menu()
        self.assertEqual(menu.entries[RATE][menu.values[RATE]], "4 MHz")
        self.assertEqual(menu.values[GAIN], 71.0)
        self.client.set(HOST, " 127.0.0.1\t\u00e9")
        self.client.choose(RATE, "2.4 MHz")
        wait_for(lambda: self.client.rate == 2.4e6)
        self.assertEqual(self.client.rate, 2.4e6)
        self.client.choose(FORMAT, "CS12 (12 bit)")
        self.client.choose(DECIMATION, "4")
        self.client.choose(CHANNEL, "B (RX2)")
        self.client.choose(BANDWIDTH, "3 MHz")
        self.client.choose(GAIN_MODE, "Manual")
        self.client.set(GAIN, 12.0)
        expected = {"host": "127.0.0.1", "samplerate": 2400000, "format": "cs12",
                    "decimation": 4, "channel": "B", "bandwidth": 3000000, "gainMode": "manual",
                    "gain": 12.0}
        self.becomes(expected, lambda: {k: self.server.settings().get(k) for k in expected})

        self.client.start()
        self.status("^Receiving CS12, lost samples: 0$")
        start = self.board.starts()[-1].split()
        for word in ("cs12", "decim=4", "channels=2"):  # channels is a mask: 2 = B
            self.assertIn(word, start)
        self.assertEqual(self.board.radio("phy_rate"), "9600000")
        self.assertEqual(self.board.rx("hardwaregain", 1), "12")
        self.receives_tone()

    def test_rates(self):
        self.begin()
        for name, wire in (("0.25 MHz", "CS16"), ("20 MHz", "CS16"), ("35 MHz", "CS12"),
                           ("50 MHz", "CS8"), ("58 MHz", "CS8")):
            self.client.choose(RATE, name)
            self.client.start()
            self.status(f"^Receiving {wire}, ")
            self.receives_tone()
            self.client.stop()

    def test_many_starts(self):
        self.begin()
        slowest = 0.0
        for _ in range(20):
            self.client.start()
            slowest = max(slowest, self.timed(self.client.stop))
        self.assertLess(slowest, 0.2)
        self.client.start()
        self.status("^Receiving CS16, lost samples: 0$", 10)
        self.receives_tone()

    def test_lost_data(self):
        self.begin()
        self.client.start()
        self.status("lost samples: 0$")
        self.board.fault("GAP 3")
        self.status(f"lost samples: {3 * 1440 // 4}$")
        self.receives_tone()

    def test_board_ends_the_stream(self):
        self.begin()
        self.client.start()
        self.status("Receiving")
        self.board.fault("HANGUP")
        self.status("the board ended the stream")
        self.assertTrue(self.client.menu().disabled[HOST])  # SDR++ still plays
        self.client.stop()
        self.client.start()
        self.status("^Receiving")
        self.receives_tone()

    def test_no_data(self):
        self.begin("--rx-samples", "100000")
        self.client.start()
        self.status(f"no data arrive.* {self.server.settings()['rxPort']}\\?$")
        self.assertLess(self.timed(self.client.stop), 0.2)

    def test_board_is_busy(self):
        self.begin("--busy")
        self.client.start()
        self.status("busy|refused")

    def test_no_address(self):
        self.begin(host="")
        self.client.start()
        self.status("Enter the address")
        self.client.stop()
        self.client.set(HOST, "127.0.0.1")
        self.client.start()
        self.status("^Receiving")

    def test_board_does_not_answer(self):
        self.begin(host="127.0.0.2")
        with socket.socket() as silent:  # takes the connection and says nothing
            silent.bind(("127.0.0.2", self.board.port))
            silent.listen()
            self.assertLess(self.timed(self.client.start), 0.2)
            self.assertRegex(self.client.menu().text, "Connecting to 127.0.0.2")
            self.assertLess(self.timed(lambda: self.client.tune(1e8)), 0.2)
            self.status("127.0.0.2.*(answer|time)", 8)

            # stop while the connection is being opened, then go on with the right board
            self.client.stop()
            self.client.start()
            time.sleep(0.3)
            self.assertLess(self.timed(self.client.stop), 0.2)
            self.assertEqual(self.client.menu().text, "")
            self.client.set(HOST, "127.0.0.1")
            self.assertLess(self.timed(self.client.start), 0.2)
            self.status("^Receiving", 10)
            self.receives_tone()

    def exits(self):
        status, seconds = self.server.interrupt()
        if status == -signal.SIGINT:
            self.skipTest("this version of SDR++ does not handle SIGINT")
        self.assertEqual(status, 0, self.server.log())
        self.assertLess(seconds, 8)

    def test_exit_while_connecting(self):
        self.begin(host="127.0.0.2")
        with socket.socket() as silent:
            silent.bind(("127.0.0.2", self.board.port))
            silent.listen()
            self.client.start()
            time.sleep(0.3)
            self.exits()

    def test_highest_rate(self):
        """Only a codec gets it through the network, so there is no warning."""
        self.begin()
        self.client.choose(RATE, self.client.menu().entries[RATE][-1])
        self.client.start()
        self.status("^Receiving AD6-B32, ")
        self.assertIn("AD6-B32", self.server.log())
        self.assertNotIn("do not fit", self.server.log())

    def test_exit_while_receiving(self):
        self.begin()
        self.client.start()
        self.status("^Receiving")
        self.exits()
        self.assertIn("lost samples: 0 in 0 gaps", self.server.log())
        self.assertEqual(self.board.log()[-1], "STOP")


def main():
    global options
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdrpp", default="sdrpp", help="the program SDR++")
    parser.add_argument("--module", type=Path, required=True, help="pluto_direct_source.so")
    options, rest = parser.parse_known_args()
    if fake_board.missing():
        print("skipped: " + fake_board.missing())
        return SKIPPED
    try:
        trial = subprocess.run([options.sdrpp, "--help"], stdin=subprocess.DEVNULL,
                               capture_output=True, text=True, timeout=20)
    except OSError as error:
        print(f"skipped: {error}")
        return SKIPPED
    if trial.returncode != 0:
        print(f"skipped: {options.sdrpp} does not run: {trial.stderr.strip()}")
        return SKIPPED
    unittest.main(argv=[sys.argv[0], *rest], verbosity=2)


if __name__ == "__main__":
    sys.exit(main())
