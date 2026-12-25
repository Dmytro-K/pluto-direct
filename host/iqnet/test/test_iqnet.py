#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Tests of iqnet against fake_board_server and the fake libiio, on 127.0.0.1.

Environment (ctest sets it): IQNET_TOOL, FAKE_BOARD_SERVER, FAKE_IIO, IQCMP_PY, IQNET_TEST_WORK.
Run one group: test_iqnet.py -v Rx
"""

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

try:
    import numpy as np
except ImportError:
    print("the tests need numpy", file=sys.stderr)
    sys.exit(77)

TOOL = os.environ.get("IQNET_TOOL", "")
SERVER = os.environ.get("FAKE_BOARD_SERVER", "")
FAKE_IIO = os.environ.get("FAKE_IIO", "")
IQCMP = os.environ.get("IQCMP_PY", "")
WORK = os.environ.get("IQNET_TEST_WORK", tempfile.gettempdir())

TIMEOUT = 60


def saw(n):
    """RX of the fake board in 12 bit: I counts from -2048, Q is its complement."""
    i = (np.arange(n) % 4096) - 2048
    return i, ~i


def pattern(n, channel, bits):
    """iqnet_tx -w pattern at the resolution of the wire (iqnet_tx.c pattern_sample)."""
    k = np.arange(n, dtype=np.int64)
    flip = 0xFFF if channel else 0
    if 8 == bits:
        i = ((k ^ flip) & 0xFF).astype(np.uint8).view(np.int8)
        q = (((171 * k + (k >> 8) + 0x5A) ^ flip) & 0xFF).astype(np.uint8).view(np.int8)
        return i.astype(np.int64), q.astype(np.int64)
    i = (((k ^ flip) & 0xFFF) ^ 0x800) - 0x800
    q = ((((2731 * k + (k >> 12) + 0x5A5) ^ flip) & 0xFFF) ^ 0x800) - 0x800
    return i, q


def tone(n, cycles, full_scale, amplitude=0.5):
    """iqnet_tx -w tone: a table of 2^16 entries, a 32 bit phase."""
    a = 2 * np.pi * np.arange(65536) / 65536
    scale = full_scale * amplitude
    table_i = np.rint(scale * np.cos(a)).astype(np.int64)
    table_q = np.rint(scale * np.sin(a)).astype(np.int64)
    step = round((cycles - np.floor(cycles)) * 2**32) & 0xFFFFFFFF
    phase = (np.arange(n, dtype=np.uint64) * np.uint64(step)) & np.uint64(0xFFFFFFFF)
    index = (phase >> np.uint64(16)).astype(np.int64)
    return table_i[index], table_q[index]


def finish(p, timeout):
    """stderr and exit status of a program started with stderr=PIPE; None if it hangs."""
    try:
        err = p.communicate(timeout=timeout)[1]
    except subprocess.TimeoutExpired:
        p.kill()
        p.communicate()
        return None, "hangs"
    return p.returncode, err.decode(errors="replace") if isinstance(err, bytes) else err


def free_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class Board:
    """fake_board_server in the background, with its own directory and state file."""

    def __init__(self, *options, tx_file=False, log=False):
        os.makedirs(WORK, exist_ok=True)
        self.dir = tempfile.mkdtemp(prefix="board_", dir=WORK)
        self.state = self.path("state")
        self.tx_file = self.path("played.iq") if tx_file else None
        self.log = self.path("board.log") if log else None
        cmd = [SERVER, "--state", self.state, *options]
        if self.tx_file:
            cmd += ["--tx-file", self.tx_file]
        if self.log:
            cmd += ["--log", self.log]
        self.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, text=True)
        values = dict(self.proc.stdout.readline().strip().split("=", 1) for _ in range(2))
        self.port = int(values["IQNET_TEST_PORT"])

    def path(self, name):
        return os.path.join(self.dir, name)

    def close(self):
        self.proc.send_signal(signal.SIGTERM)
        self.proc.wait(TIMEOUT)
        self.proc.stdout.close()
        for name in os.listdir(self.dir):
            os.remove(os.path.join(self.dir, name))
        os.rmdir(self.dir)

    def env(self, **extra):
        env = dict(
            os.environ, IQNET_LIBIIO=FAKE_IIO, IQNET_LIBAD9361=FAKE_IIO, FAKE_IIO_STATE=self.state
        )
        env.pop("IQNET_HOST", None)
        env.update(extra)
        return env

    def argv(self, args):
        return [TOOL, "--host", "127.0.0.1", "--ctrl-port", str(self.port), *args]

    def run(self, *args, data=None, env=None):
        """iqnet with these arguments; stdout as bytes, stderr as text."""
        p = subprocess.run(
            self.argv(args),
            input=data,
            capture_output=True,
            check=False,
            env=env or self.env(),
            timeout=TIMEOUT,
        )
        return p.returncode, p.stdout, p.stderr.decode(errors="replace")

    def start(self, *args, **kwargs):
        return subprocess.Popen(self.argv(args), env=self.env(), **kwargs)

    def fake(self, command):
        """A fault while a stream runs, see fake_board_server --help."""
        with socket.create_connection(("127.0.0.1", self.port)) as s:
            s.sendall(b"FAKE " + command.encode() + b"\n")
            assert s.recv(100) == b"OK\n"

    def settings(self):
        """The state file of the fake AD9361 as a dict."""
        out = {}
        with open(self.state) as f:
            for line in f:
                if "=" in line:
                    k, v = line.strip().split("=", 1)
                    out[k] = v
        return out

    def played(self):
        return np.fromfile(self.tx_file, dtype="<i2").astype(np.int64)


class BoardTest(unittest.TestCase):
    board_options = ()
    tx_file = False
    log = False

    def setUp(self):
        self.board = Board(*self.board_options, tx_file=self.tx_file, log=self.log)

    def tearDown(self):
        self.board.close()

    def run_ok(self, *args, data=None):
        rc, out, err = self.board.run(*args, data=data)
        self.assertEqual(0, rc, err)
        return out, err

    def run_fails(self, status, text, *args, data=None):
        rc, _, err = self.board.run(*args, data=data)
        self.assertEqual(status, rc, err)
        self.assertIn(text, err)
        return err


class Info(BoardTest):
    def test_info(self):
        out, _ = self.run_ok("info")
        text = out.decode()
        for line in [
            "board       127.0.0.1",
            "RX yes, TX yes, 2 channels",
            "decimation up to 8",
            "RX  frequency   2.4 GHz",
            "TX  frequency   2.45 GHz",
            "gain control slow",
            "RX  rate, auto",
            "TX  gain        0 dB to 89 dB",
        ]:
            self.assertIn(line, text)

    def test_set_rx(self):
        out, _ = self.run_ok("set", "rx", "-f", "433.92M", "-g", "30,40", "-r", "2.5M", "-b", "2M")
        s = self.board.settings()
        self.assertEqual("433920000", s["ad9361-phy|altvoltage0|out|frequency"])
        self.assertEqual("30", s["ad9361-phy|voltage0|in|hardwaregain"])
        self.assertEqual("40", s["ad9361-phy|voltage1|in|hardwaregain"])
        self.assertEqual("manual", s["ad9361-phy|voltage0|in|gain_control_mode"])
        self.assertEqual("manual", s["ad9361-phy|voltage1|in|gain_control_mode"])
        self.assertEqual("2500000", s["phy_rate"])
        self.assertEqual("2000000", s["ad9361-phy|voltage0|in|rf_bandwidth"])
        self.assertIn("RX  frequency   433.92 MHz", out.decode())
        out, _ = self.run_ok("info")
        self.assertIn("RX  gain B      40 dB, gain control off", out.decode())

    def test_set_agc_one_channel(self):
        self.run_ok("set", "rx", "--agc", "fast", "-c", "B")
        s = self.board.settings()
        self.assertEqual("fast_attack", s["ad9361-phy|voltage1|in|gain_control_mode"])
        self.assertNotEqual("fast_attack", s.get("ad9361-phy|voltage0|in|gain_control_mode"))

    def test_set_tx(self):
        self.run_ok("set", "tx", "--freq", "915MHz", "--gain", "50")
        s = self.board.settings()
        self.assertEqual("915000000", s["ad9361-phy|altvoltage1|out|frequency"])
        self.assertEqual("-39", s["ad9361-phy|voltage0|out|hardwaregain"])
        self.assertEqual("-39", s["ad9361-phy|voltage1|out|hardwaregain"])

    def test_set_factor(self):
        out, _ = self.run_ok("set", "rx", "--factor", "4", "-r", "1M")
        self.assertIn("RX  rate        1 MSPS, decimation 4", out.decode())
        self.assertEqual("4000000", self.board.settings()["phy_rate"])

    def test_set_bandwidth(self):
        self.run_ok("set", "tx", "-b", "5M")
        self.assertEqual("5000000", self.board.settings()["ad9361-phy|voltage0|out|rf_bandwidth"])
        self.run_ok("set", "tx", "-r", "3M")  # a rate without -b: the bandwidth follows it
        self.assertEqual("3000000", self.board.settings()["ad9361-phy|voltage0|out|rf_bandwidth"])

    def test_set_errors(self):
        self.run_fails(2, "--agc is for rx only", "set", "tx", "--agc", "slow")
        self.run_fails(2, "invalid --gain '80'", "set", "rx", "-g", "80")
        self.run_fails(2, "invalid DIRECTION 'up'", "set", "up")
        self.run_fails(2, "DIRECTION is missing", "set")
        self.run_fails(2, "invalid --factor '3'", "set", "rx", "--factor", "3")
        self.run_fails(2, "--no-radio leaves nothing", "--no-radio", "set", "rx", "-f", "1G")


class Errors(BoardTest):
    def test_no_board(self):
        p = subprocess.run(
            [TOOL, "--host", "127.0.0.1", "--ctrl-port", str(free_port()), "rx", "-n", "1", "-"],
            capture_output=True,
            check=False,
            env=self.board.env(),
            timeout=TIMEOUT,
        )
        err = p.stderr.decode()
        self.assertEqual(1, p.returncode, err)
        self.assertIn("cannot open the board at 127.0.0.1", err)
        self.assertIn("Check the address", err)
        # a capture that fails keeps an existing file and leaves no new one
        old = self.board.path("old.cs16")
        with open(old, "wb") as f:
            f.write(b"keep")
        new = self.board.path("new.cs16")
        for path in (old, new):
            rc, _, err = self.board.run(
                "--ctrl-port", str(free_port()), "rx", "-u", "0", "-n", "1", path
            )
            self.assertEqual(1, rc, err)
        with open(old, "rb") as f:
            self.assertEqual(b"keep", f.read())
        self.assertFalse(os.path.exists(new))

    def test_wrong_options(self):
        # glibc: "unrecognized option '--bogus'", MinGW: "unknown option -- bogus"
        self.run_fails(2, "bogus", "rx", "--bogus", "x")
        self.run_fails(2, "invalid --format 'wav'", "rx", "-F", "wav", "x")
        self.run_fails(2, "invalid --rate '0'", "tx", "-r", "0", "--wave", "tone")
        self.run_fails(2, "invalid --channels 'C'", "rx", "-c", "C", "x")
        self.run_fails(2, "invalid --duration", "rx", "-d", "1d", "x")
        self.run_fails(2, "--sigmf needs a FILE", "rx", "--sigmf", "-")
        self.run_fails(2, "SigMF has no data type for cs12", "rx", "--sigmf", "-F", "cs12", "x")
        self.run_fails(2, "--loop and --repeat need a file", "tx", "--loop", "-")
        self.run_fails(2, "--gain sets the gain by hand", "rx", "-g", "10", "-a", "slow", "x")
        self.run_fails(2, "unknown command 'rcv'", "rcv")
        self.run_fails(2, "--jumbo and --payload", "rx", "--jumbo", "-p", "1440", "x")
        # rx and tx stream channel A unless told: a second gain would be ignored
        x = self.board.path("x.cs16")
        self.run_fails(2, "two gains need both channels", "rx", "-g", "30,40", "-n", "1", x)
        self.run_fails(
            2, "two gains need both channels", "tx", "-g", "30,40", "--wave", "tone", "-n", "1"
        )

    def test_no_libiio(self):
        env = self.board.env(IQNET_LIBIIO=os.path.join(WORK, "no_such_libiio.so"))
        rc, _, err = self.board.run("rx", "-u", "0", "-n", "100", "-", env=env)
        self.assertEqual(1, rc, err)
        self.assertIn("--no-radio", err)
        rc, out, err = self.board.run("--no-radio", "rx", "-u", "0", "-n", "1000", "-", env=env)
        self.assertEqual(0, rc, err)
        self.assertEqual(4000, len(out))
        self.assertIn("no radio control", err)


class Busy(BoardTest):
    board_options = ("--busy",)

    def test_busy(self):
        err = self.run_fails(1, "cannot start RX", "rx", "-u", "0", "-n", "10", "-")
        self.assertIn("Another program streams from the board", err)
        self.run_fails(1, "cannot start TX", "tx", "--wave", "tone", "-n", "10")


class OneChannel(BoardTest):
    board_options = ("--no-tx", "--channels", "1")

    def test_no_tx(self):
        self.run_fails(1, "takes no TX data", "tx", "--wave", "tone", "-n", "1000")

    def test_one_channel(self):
        self.run_fails(2, "only channel A", "rx", "-c", "AB", "-u", "0", "-n", "10", "-")
        out, _ = self.run_ok("info")
        self.assertIn("1 channel\n", out.decode())


def decode(data, fmt, channels_n, full=False):
    """A capture as 12 bit I and Q per channel (cs16 full and cf32 scaled back)."""
    if fmt == "cs16":
        v = np.frombuffer(data, "<i2").astype(np.int64)
        v = v >> 4 if full else v
    elif fmt == "cs8":
        v = np.frombuffer(data, "i1").astype(np.int64) << 4
    elif fmt == "cu8":
        v = (np.frombuffer(data, "u1").astype(np.int64) - 128) << 4
    elif fmt == "cf32":
        v = np.rint(np.frombuffer(data, "<f4") * 2048).astype(np.int64)
    elif fmt == "cs12":
        b = np.frombuffer(data, "u1").astype(np.int64).reshape(-1, 3)
        i = b[:, 0] | ((b[:, 1] & 0xF) << 8)
        q = (b[:, 1] >> 4) | (b[:, 2] << 4)
        v = np.empty(2 * len(i), dtype=np.int64)
        v[0::2], v[1::2] = (i ^ 0x800) - 0x800, (q ^ 0x800) - 0x800
    else:
        raise ValueError(fmt)
    frames = v.reshape(-1, channels_n, 2)
    return [(frames[:, ch, 0], frames[:, ch, 1]) for ch in range(channels_n)]


SAMPLE_BYTES = {"cs16": 4, "cs8": 2, "cu8": 2, "cf32": 8, "cs12": 3}


class Rx(BoardTest):
    log = True  # test_jumbo reads the START line

    def check_saw(self, data, fmt, channels, n, full=False):
        channels_n = 2 if channels == "AB" else 1
        self.assertEqual(n * SAMPLE_BYTES[fmt] * channels_n, len(data))
        i_saw, q_saw = saw(n)
        if fmt in ("cs8", "cu8"):  # 12 to 8 bit: the low 4 bits are gone
            i_saw, q_saw = (i_saw >> 4) << 4, (q_saw >> 4) << 4
        for ch, (i, q) in enumerate(decode(data, fmt, channels_n, full)):
            # the fake board swaps I and Q in the second channel of the stream
            want_i, want_q = (i_saw, q_saw) if 0 == ch else (q_saw, i_saw)
            self.assertTrue(np.array_equal(want_i, i), f"{fmt} {channels} channel {ch}: I")
            self.assertTrue(np.array_equal(want_q, q), f"{fmt} {channels} channel {ch}: Q")

    def test_formats_and_channels(self):
        n = 50000
        for fmt in SAMPLE_BYTES:
            for channels in ("A", "AB", "B"):
                path = self.board.path(f"capture.{fmt}")  # the extension tells the format
                self.run_ok("rx", "-u", "0", "-r", "1M", "-c", channels, "-n", str(n), path)
                with open(path, "rb") as f:
                    self.check_saw(f.read(), fmt, channels, n)
                os.remove(path)

    def test_stdout(self):
        for fmt in ("cs16", "cf32", "cs8"):
            out, err = self.run_ok(
                "rx", "-u", "0", "-r", "1M", "-F", fmt, "-c", "AB", "-n", "100k", "-"
            )
            self.check_saw(out, fmt, "AB", 100000)
            self.assertIn("to stdout", err)

    def test_cs16_full(self):
        out, _ = self.run_ok("rx", "-u", "0", "-r", "1M", "--cs16-full", "-n", "10000", "-")
        self.assertEqual(0, int(np.count_nonzero(np.frombuffer(out, "<i2") & 0xF)))
        self.check_saw(out, "cs16", "A", 10000, full=True)

    def test_duration(self):
        out, err = self.run_ok("rx", "-u", "0", "-r", "1M", "-d", "250ms", "-q", "-")
        self.assertEqual(250000 * 4, len(out))
        self.assertEqual("", err)  # -q
        out, _ = self.run_ok("rx", "-u", "0", "-r", "1M", "-d", "10", "-n", "1000", "-q", "-")
        self.assertEqual(4000, len(out))

    def test_wire_formats(self):
        out, _ = self.run_ok(
            "rx", "-u", "0", "-r", "1M", "-w", "cs8", "-F", "cs8", "-n", "5000", "-"
        )
        v = np.frombuffer(out, "i1").astype(np.int64)
        want = (np.arange(5000) % 256) - 128  # the 8 bit saw of the fake board
        self.assertTrue(np.array_equal(want, v[0::2]))
        self.assertTrue(np.array_equal(~want, v[1::2]))
        _, err = self.run_ok(
            "rx", "-u", "0", "-r", "1M", "-w", "cs12", "-n", "100000", self.board.path("x.cs16")
        )
        self.assertIn("wire cs12", err)
        self.assertEqual(400000, os.path.getsize(self.board.path("x.cs16")))
        # small numbers, which the codecs keep exactly
        for wire, period in (("ad8-b32", 128), ("ad6-b32", 32)):
            out, err = self.run_ok(
                "rx", "-u", "0", "-r", "1M", "-w", wire, "-c", "AB", "-n", "50000", "-"
            )
            self.assertIn(f"wire {wire}", err)
            v = np.frombuffer(out, "<i2").reshape(-1, 2, 2)
            want = (np.arange(50000) % period) - period // 2
            self.assertTrue(np.array_equal(np.stack((want, ~want), 1), v[:, 0]))
            self.assertTrue(np.array_equal(v[:, 0], v[:, 1, ::-1]))

    def test_payload_and_port(self):
        out, _ = self.run_ok(
            "rx", "-u", str(free_port()), "-p", "8952", "-r", "1M", "-n", "20000", "-"
        )
        self.check_saw(out, "cs16", "A", 20000)

    def test_jumbo(self):
        """--jumbo asks the board for 8952 bytes per datagram, as many as the format allows."""
        for wire, channels, payload in (
            ("cs16", "A", 8952),
            ("cs12", "AB", 8928),
            ("ad6-b32", "A", 8400),
        ):
            path = self.board.path("jumbo.cs16")
            _, err = self.run_ok(
                "rx",
                "-u",
                "0",
                "-r",
                "1M",
                "-w",
                wire,
                "-c",
                channels,
                "--jumbo",
                "-n",
                "20000",
                path,
            )
            if wire != "ad6-b32":  # its numbers are others, see test_wire_formats
                with open(path, "rb") as f:
                    self.check_saw(f.read(), "cs16", channels, 20000)
            with open(self.board.log) as f:
                start = [line for line in f if line.startswith("START")][-1]
            self.assertIn(f"payload={payload}", start)

    def test_sigmf(self):
        path = self.board.path("capture.sigmf-data")
        self.run_ok(
            "rx",
            "-u",
            "0",
            "-r",
            "1M",
            "-f",
            "100M",
            "-c",
            "AB",
            "-F",
            "cs8",
            "--sigmf",
            "-n",
            "1000",
            path,
        )
        with open(self.board.path("capture.sigmf-meta")) as f:
            meta = json.load(f)
        self.assertEqual("ci8", meta["global"]["core:datatype"])
        self.assertEqual(1e6, meta["global"]["core:sample_rate"])
        self.assertEqual(2, meta["global"]["core:num_channels"])
        self.assertEqual(100e6, meta["captures"][0]["core:frequency"])
        self.assertRegex(
            meta["captures"][0]["core:datetime"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z$"
        )
        self.assertEqual([], meta["annotations"])
        self.assertNotIn("core:dataset", meta["global"])
        self.run_ok("rx", "-u", "0", "--sigmf", "-n", "1000", self.board.path("x.cf32"))
        with open(self.board.path("x.cf32.sigmf-meta")) as f:
            meta = json.load(f)
        self.assertEqual("cf32_le", meta["global"]["core:datatype"])
        # readers look for x.cf32.sigmf-data unless the metadata names the data file
        self.assertEqual("x.cf32", meta["global"]["core:dataset"])

    def test_data_stops(self):
        """-d ends by the clock when the board stops sending, with an error."""
        board = Board("--rx-samples", "100000")
        try:
            path = board.path("stall.cs16")
            p = subprocess.Popen(
                board.argv(["rx", "-u", "0", "-r", "1M", "-d", "2", path]),
                env=board.env(),
                stderr=subprocess.PIPE,
            )
            begin = time.monotonic()
            rc, err = finish(p, 15)
            self.assertEqual(1, rc, err)
            self.assertLess(time.monotonic() - begin, 10)
            self.assertIn("no data from the board for 3 s", err)
            # the board stops after whole datagrams
            n = int(re.search(r"the board has stopped sending: (\d+) of 2000000 samples", err)[1])
            self.assertGreater(n, 90000)
            self.assertEqual(4 * n, os.path.getsize(path))
        finally:
            board.close()

    def test_settings_applied(self):
        self.run_ok("rx", "-u", "0", "-f", "868M", "-g", "20", "-r", "2M", "-n", "1000", "-")
        s = self.board.settings()
        self.assertEqual("868000000", s["ad9361-phy|altvoltage0|out|frequency"])
        self.assertEqual("20", s["ad9361-phy|voltage0|in|hardwaregain"])
        self.assertEqual("manual", s["ad9361-phy|voltage0|in|gain_control_mode"])
        self.assertEqual("2000000", s["ad9361-phy|voltage0|in|rf_bandwidth"])

    def test_agc_named(self):
        """With the AGC on, the gain is only that of the moment: the line says so."""
        _, err = self.run_ok("rx", "-u", "0", "-a", "slow", "-r", "1M", "-n", "1000", "-")
        self.assertRegex(err, r"gain \S+ dB by AGC slow, channel A")
        _, err = self.run_ok("rx", "-u", "0", "-g", "20", "-r", "1M", "-n", "1000", "-")
        self.assertIn("gain 20 dB, channel A", err)

    def test_rate_from_the_start(self):
        """The summary counts the time from the start of the stream, so the rate is not higher
        than that of the board, even when the start of the output takes long."""
        path = self.board.path("old.cs16")
        with open(path, "wb") as f:  # an old capture: cutting it takes a while
            for _ in range(64):
                f.write(bytes(4 << 20))
        _, err = self.run_ok("rx", "-u", "0", "-r", "1M", "-n", "500k", path)
        m = re.search(r"in [0-9.]+ s \(([0-9.]+) (k|M)SPS\)", err)
        self.assertIsNotNone(m, err)
        rate = float(m.group(1)) * (1e3 if "k" == m.group(2) else 1e6)
        self.assertLessEqual(rate, 1e6, err)


class RxLoss(BoardTest):
    board_options = ("--rx-gap", "100:2")

    def test_loss(self):
        err = self.run_fails(
            3, "LOST", "rx", "-u", "0", "-r", "1M", "-n", "200k", self.board.path("x.cs16")
        )
        self.assertRegex(err, r"LOST \d+ samples in \d+ gaps")
        self.run_ok(
            "rx",
            "-u",
            "0",
            "-r",
            "1M",
            "-n",
            "200k",
            "--ignore-loss",
            "-q",
            self.board.path("x.cs16"),
        )

    def test_fill_gaps(self):
        n = 200000
        path = self.board.path("x.sigmf-data")
        self.run_fails(
            3,
            "replaced by zeros",
            "rx",
            "-u",
            "0",
            "-r",
            "1M",
            "-n",
            str(n),
            "--fill-gaps",
            "--sigmf",
            path,
        )
        v = np.fromfile(path, "<i2").astype(np.int64)
        self.assertEqual(2 * n, len(v))
        i, q = v[0::2], v[1::2]
        kept = (i != 0) | (q != 0)
        self.assertLess(int(np.count_nonzero(kept)), n)  # there were gaps
        # the time stays right: every sample that came is at its own place in the saw
        want_i, _ = saw(n)
        self.assertTrue(np.array_equal(want_i[kept], i[kept]))
        with open(self.board.path("x.sigmf-meta")) as f:
            meta = json.load(f)
        self.assertIn("lost", meta["annotations"][0]["core:comment"])


class Tx(BoardTest):
    tx_file = True
    log = True

    def last_end(self):
        with open(self.board.log) as f:
            return [line for line in f if line.startswith("TXEND")][-1]

    def write(self, name, data):
        path = self.board.path(name)
        with open(path, "wb") as f:
            f.write(data)
        return path

    def test_file_cs16(self):
        rng = np.random.default_rng(1)
        v = rng.integers(-32768, 32768, 2 * 100000).astype("<i2")
        path = self.write("x.cs16", v.tobytes())
        _, err = self.run_ok("tx", "-r", "1M", path)
        self.assertTrue(np.array_equal(v, self.board.played()[: len(v)]))
        self.assertIn("0 underflows", err)
        self.assertIn("100000 played", err)
        end = self.last_end()
        self.assertIn("underflows=0", end)
        self.assertIn("bursts=1", end)

    def test_jumbo(self):
        v = np.arange(2 * 100000, dtype="<i2")
        path = self.write("x.cs16", v.tobytes())
        self.run_ok("tx", "-r", "1M", "--jumbo", path)
        self.assertTrue(np.array_equal(v, self.board.played()[: len(v)]))

    def test_stdin_two_channels(self):
        rng = np.random.default_rng(2)
        v = (rng.integers(-2048, 2048, 4 * 50000) * 16).astype("<i2")  # A, B alternate
        self.run_ok("tx", "-r", "1M", "-c", "AB", "-w", "cs12", "-", data=v.tobytes())
        self.assertTrue(np.array_equal(v, self.board.played()[: len(v)]))

    def test_sigmf(self):
        """A SigMF recording plays in the format its metadata gives."""
        s8 = np.random.default_rng(4).integers(-127, 128, 2 * 20000)
        path = self.write("rec.sigmf-data", s8.astype("i1").tobytes())
        meta = self.board.path("rec.sigmf-meta")
        self.run_fails(2, "give --format", "tx", "-r", "1M", path)
        for datatype, status, text in (
            ("ri16_le", 2, "SigMF data type 'ri16_le' cannot be played"),
            ("ci8", 0, None),
        ):
            with open(meta, "w") as f:
                json.dump({"global": {"core:datatype": datatype, "core:num_channels": 1}}, f)
            if text:
                self.run_fails(status, text, "tx", "-r", "1M", path)
        self.run_ok("tx", "-r", "1M", "-w", "cs16", path)
        got = self.board.played()[: len(s8)]
        self.assertTrue(np.array_equal(s8 * 256, got))
        with open(meta, "w") as f:
            json.dump({"global": {"core:datatype": "ci8", "core:num_channels": 2}}, f)
        self.run_fails(2, "give --channels AB", "tx", "-r", "1M", path)
        # the name rx gives the metadata of a data file of any other name
        os.remove(meta)
        with open(path + ".sigmf-meta", "w") as f:
            json.dump({"global": {"core:datatype": "cu8"}}, f)
        self.run_ok("tx", "-r", "1M", "-w", "cs16", path)
        got = self.board.played()[: len(s8)]
        self.assertTrue(np.array_equal(((s8 & 0xFF) - 128) * 256, got))

    def test_board_stops_taking(self):
        """A board that stops playing and reporting ends tx with an error, and the losses
        that only the final report of the board has are counted."""
        p = self.board.start(
            "tx", "-r", "1M", "--wave", "tone", "-d", "60", stderr=subprocess.PIPE
        )
        time.sleep(1.0)
        self.board.fake("MUTE 1")
        rc, err = finish(p, 20)
        self.assertEqual(1, rc, err)
        self.assertIn("the board has stopped taking data", err)
        self.assertRegex(err, r"[1-9]\d* without room")

    @unittest.skipIf(
        os.name != "nt" and TOOL.endswith(".exe"),
        "wine cannot cancel a read of a Linux pipe; Windows itself can",
    )
    def test_stdin_stays_open(self):
        """-n ends tx although the writer of stdin goes on, also within a block."""
        for n in (500000, 100000):
            p = self.board.start(
                "tx", "-r", "1M", "-n", str(n), "-", stdin=subprocess.PIPE, stderr=subprocess.PIPE
            )
            begin = time.monotonic()
            p.stdin.write(np.zeros(2 * n, "<i2").tobytes())
            p.stdin.flush()
            try:
                p.wait(10)
            except subprocess.TimeoutExpired:
                pass
            elapsed = time.monotonic() - begin
            p.stdin.close()
            rc, err = finish(p, 10)
            self.assertEqual(0, rc, err)
            self.assertLess(elapsed, 5, err)
            self.assertIn(f"{n} samples per channel from stdin", err)

    def test_formats(self):
        rng = np.random.default_rng(3)
        s8 = rng.integers(-127, 128, 2 * 20000)
        cases = {
            "cs8": (s8.astype("i1").tobytes(), s8 * 256),
            "cu8": ((s8 + 128).astype("u1").tobytes(), s8 * 256),
            "cf32": ((s8 / 127.0).astype("<f4").tobytes(), np.rint(s8 * 32767 / 127)),
        }
        for fmt, (data, want) in cases.items():
            self.run_ok("tx", "-r", "1M", "-w", "cs16", "-F", fmt, "-", data=data)
            got = self.board.played()[: len(want)]
            self.assertLessEqual(int(np.max(np.abs(got - want))), 1, fmt)

    def test_repeat_and_loop(self):
        v = (np.arange(2 * 30000) % 2000 * 16).astype("<i2")
        path = self.write("x.cs16", v.tobytes())
        self.run_ok("tx", "-r", "1M", "--repeat", "3", path)
        self.assertTrue(np.array_equal(np.tile(v, 3), self.board.played()[: 3 * len(v)]))
        self.run_ok("tx", "-r", "1M", "--loop", "-n", "75000", path)
        played = self.board.played()
        self.assertTrue(np.array_equal(np.tile(v, 3)[: 2 * 75000], played[: 2 * 75000]))
        self.assertFalse(np.any(played[2 * 75000 :]))

    def test_tone(self):
        n = 70000
        self.run_ok("tx", "-r", "1M", "--wave", "tone", "-n", str(n))
        i, q = tone(n, 1 / 64, 32767)
        played = self.board.played()
        self.assertTrue(np.array_equal(i, played[0 : 2 * n : 2]))
        self.assertTrue(np.array_equal(q, played[1 : 2 * n : 2]))
        # in Hz from the centre, both channels (B the negative of A), 12 bit, full amplitude
        self.run_ok(
            "tx",
            "-r",
            "1M",
            "--wave",
            "tone",
            "--tone",
            "100k",
            "-A",
            "1",
            "-c",
            "AB",
            "-w",
            "cs12",
            "-n",
            str(n),
        )
        played = self.board.played()
        for ch, cycles in enumerate((0.1, -0.1)):
            i, q = tone(n, cycles, 2047, 1.0)
            self.assertTrue(np.array_equal(i * 16, played[2 * ch : 4 * n : 4]), ch)
            self.assertTrue(np.array_equal(q * 16, played[2 * ch + 1 : 4 * n : 4]), ch)

    def test_compressed_tone(self):
        n = 70000
        for wire, least in (("ad8-b32", 45), ("ad6-b32", 33)):
            _, err = self.run_ok(
                "tx", "-r", "1M", "--wave", "tone", "-c", "AB", "-w", wire, "-n", str(n)
            )
            self.assertIn(f"wire {wire}", err)
            self.assertIn(f"{n} samples per channel from tone", err)
            self.assertIn(f", {n} played", err)
            played = self.board.played().reshape(-1, 2, 2)[:n].astype(np.float64)
            for ch, cycles in enumerate((1 / 64, -1 / 64)):
                want = np.stack(tone(n, cycles, 32767), 1).astype(np.float64)
                noise = np.sum((played[:, ch] - want) ** 2)
                self.assertGreater(10 * np.log10(np.sum(want**2) / noise), least, wire)

    def test_gain_safe_default(self):
        self.run_ok("set", "tx", "-g", "40")
        self.run_ok("tx", "--wave", "tone", "-n", "1000", "-g", "keep")
        self.assertEqual("-49", self.board.settings()["ad9361-phy|voltage0|out|hardwaregain"])
        self.run_ok("tx", "--wave", "tone", "-n", "1000")
        self.assertEqual("-89", self.board.settings()["ad9361-phy|voltage0|out|hardwaregain"])
        self.run_ok("tx", "--wave", "tone", "-n", "1000", "-g", "60")
        self.assertEqual("-29", self.board.settings()["ad9361-phy|voltage0|out|hardwaregain"])

    def test_underflow(self):
        chunk = np.zeros(2 * 400000, "<i2").tobytes()
        for extra, status in (([], 3), (["--ignore-loss"], 0)):
            p = self.board.start(
                "tx", "-r", "1M", *extra, "-", stdin=subprocess.PIPE, stderr=subprocess.PIPE
            )
            p.stdin.write(chunk)
            p.stdin.flush()
            time.sleep(1.5)  # the board plays what it has and runs dry
            p.stdin.write(chunk)
            p.stdin.close()
            err = p.stderr.read().decode()
            p.stderr.close()
            self.assertEqual(status, p.wait(TIMEOUT), err)
            self.assertRegex(err, r"board: [1-9]\d* underflows")


class TxPattern(BoardTest):
    """The pattern bit for bit, as the board plays it, and through iqcmp.py check."""

    tx_file = True

    def iqcmp_check(self, played, iqcmp_channels, wire):
        # iqcmp.py takes RX captures: 12 bit values in the low end
        path = self.board.path("loopback.cs16")
        (played >> 4).astype("<i2").tofile(path)
        p = subprocess.run(
            [
                sys.executable,
                IQCMP,
                "check",
                path,
                "--mode",
                "cs16",
                "--channels",
                str(iqcmp_channels),
                "--tx-mode",
                wire,
            ],
            capture_output=True,
            check=False,
            text=True,
            timeout=TIMEOUT,
        )
        self.assertEqual(0, p.returncode, p.stdout + p.stderr)
        self.assertIn("result: MATCH", p.stdout)

    def test_pattern(self):
        if not os.path.exists(IQCMP):
            self.skipTest("no iqcmp.py")
        n = 150000
        for wire, bits, shift in (("cs16", 12, 4), ("cs12", 12, 4), ("cs8", 8, 8)):
            for channels, iqcmp_channels in (("A", 1), ("B", 2), ("AB", 3)):
                channels_n = 2 if channels == "AB" else 1
                self.run_ok(
                    "tx", "-r", "2M", "--wave", "pattern", "-w", wire, "-c", channels, "-n", str(n)
                )
                played = self.board.played()
                frames = played[: 2 * channels_n * n].reshape(n, channels_n, 2)
                for ch in range(channels_n):
                    i, q = pattern(n, ch, bits)
                    self.assertTrue(
                        np.array_equal(i << shift, frames[:, ch, 0]), f"{wire} {channels} {ch}"
                    )
                    self.assertTrue(np.array_equal(q << shift, frames[:, ch, 1]))
                self.iqcmp_check(played, iqcmp_channels, wire)


@unittest.skipIf(os.name == "nt", "Ctrl+C cannot be sent to one program alone on Windows")
class Interrupt(BoardTest):
    """Ctrl+C ends a transfer cleanly, and so does a reader that goes away."""

    def test_rx_ctrl_c(self):
        path = self.board.path("x.cs16")
        p = self.board.start("rx", "-u", "0", "-r", "1M", path, stderr=subprocess.PIPE)
        time.sleep(1.5)
        p.send_signal(signal.SIGINT)
        err = p.stderr.read().decode()
        p.stderr.close()
        self.assertEqual(0, p.wait(TIMEOUT), err)
        size = os.path.getsize(path)
        self.assertGreater(size, 400000)
        self.assertEqual(0, size % 4)
        self.assertIn(f"{size // 4} samples per channel", err)

    def test_tx_ctrl_c(self):
        p = self.board.start("tx", "-r", "1M", "--wave", "tone", stderr=subprocess.PIPE)
        time.sleep(1.5)
        p.send_signal(signal.SIGINT)
        err = p.stderr.read().decode()
        p.stderr.close()
        self.assertEqual(0, p.wait(TIMEOUT), err)
        self.assertIn("samples per channel from tone", err)

    def test_tx_stdin_ctrl_c(self):
        """Ctrl+C ends tx at once while stdin is open and empty."""
        r, w = os.pipe()  # the writer stays: no end of the input
        p = self.board.start("tx", "-r", "1M", "-F", "cs16", "-", stdin=r, stderr=subprocess.PIPE)
        os.close(r)
        time.sleep(1.5)
        p.send_signal(signal.SIGINT)
        rc, err = finish(p, 10)
        os.close(w)
        self.assertEqual(0, rc, err)
        self.assertIn("samples per channel from stdin", err)

    def test_rx_drain(self):
        """After Ctrl+C what is buffered for a slow reader is written, and that is said."""
        p = self.board.start(
            "rx", "-u", "0", "-r", "4M", "-", stdout=subprocess.PIPE, stderr=subprocess.PIPE
        )
        time.sleep(2.5)  # nothing is read: the buffer fills
        p.send_signal(signal.SIGINT)
        time.sleep(0.5)
        data = p.stdout.read()
        p.stdout.close()
        err = p.stderr.read().decode()
        p.stderr.close()
        self.assertEqual(0, p.wait(TIMEOUT), err)
        self.assertRegex(err, r"writing \d+ MiB still buffered \(Ctrl\+C again to drop it\)")
        self.assertIn(f"{len(data) // 4} samples per channel", err)

    def test_reader_goes_away(self):
        for quiet in (["-q"], []):
            p = self.board.start(
                "rx",
                "-u",
                "0",
                "-r",
                "1M",
                *quiet,
                "-",
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            self.assertEqual(100000, len(p.stdout.read(100000)))
            p.stdout.close()
            err = p.stderr.read().decode()
            p.stderr.close()
            self.assertEqual(0, p.wait(TIMEOUT), err)
        # what reached the pipe, not what came from the board
        self.assertRegex(err, r"the reader of stdout went away after \d+ samples per channel")


if __name__ == "__main__":
    for name in ("IQNET_TOOL", "FAKE_BOARD_SERVER", "FAKE_IIO"):
        if not os.environ.get(name):
            print(f"{name} is not set; run the tests with ctest", file=sys.stderr)
            sys.exit(77)
    unittest.main()
