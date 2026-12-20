# SPDX-License-Identifier: BSD-2-Clause
"""The device as URH uses it: VirtualDevice in this process, the stream in a new one."""

import multiprocessing
import time

import numpy as np
import pytest
from conftest import wait_until
from PyQt6.QtCore import QCoreApplication
from urh import settings
from urh.dev.BackendHandler import BackendHandler
from urh.dev.EndlessSender import EndlessSender
from urh.dev.VirtualDevice import Mode, VirtualDevice
from urh.signalprocessing.IQArray import IQArray
from urh.util.RingBuffer import RingBuffer

from urh_pluto_direct.device import PlutoDirect
from urh_pluto_direct.register import NAME, register

multiprocessing.set_start_method("spawn", force=True)  # as URH does on every system
register()
register()  # must do nothing
application = QCoreApplication.instance() or QCoreApplication([])


@pytest.fixture(autouse=True)
def small_recordings(monkeypatch):
    monkeypatch.setattr(settings, "OVERWRITE_RECEIVE_BUFFER_SIZE", 30 * 10**6)


class Stream:
    """A VirtualDevice with the messages it gives to the dialogs of URH"""

    def __init__(self, mode, address, **more):
        self.device = VirtualDevice(BackendHandler(), NAME, mode, **more)
        self.native = self.device._VirtualDevice__dev
        self.device.ip = address
        self.messages = ""
        self.fatal = []
        self.device.fatal_error_occurred.connect(self.fatal.append)

    def read_messages(self):
        self.messages += self.device.read_messages()
        return self.messages

    def wait_for(self, text):
        wait_until(lambda: text in self.read_messages())

    def stop(self):
        self.device.stop("test")
        process = getattr(self.native, "receive_process", None) or self.native.transmit_process
        assert process.exitcode == 0, "the process had to be killed"
        self.read_messages()

    def samples(self):
        return np.array(self.device.data[: self.device.current_index])


def counter(samples):
    """The number of every sample modulo 4096 in the pattern of the fake board"""
    i, q = samples[:, 0] // 16, samples[:, 1] // 16
    assert (samples % 16 == 0).all() and (q == -1 - i).all()
    return i + 2048


def test_receive(board):
    rx = Stream(Mode.receive, board.address, freq=868.3e6, sample_rate=2e6, bandwidth=1e6, gain=33)
    rx.device.channel_index = 1
    assert board.log() == []
    rx.device.start()
    wait_until(lambda: rx.device.current_index > 500000)
    rx.device.gain = 12
    rx.device.frequency = 915e6
    rx.wait_for("SET_FREQUENCY to 915")
    assert board.radio("altvoltage0|out|powerdown") == "0"
    rx.stop()

    samples = rx.samples()
    assert samples.dtype == np.int16 and samples.min() == -32768 and samples.max() == 32752
    assert (counter(samples) == np.arange(len(samples)) % 4096).all()
    assert "successfully started rx" in rx.messages and not rx.fatal
    assert "SET_RF_GAIN to 33" in rx.messages and "rror" not in rx.messages
    start = board.starts()[0].split()
    assert "cs16" in start and "channels=2" in start  # a mask
    for name, value in (
        ("phy_rate", "2000000"),
        ("altvoltage0|out|frequency", "915000000"),
        ("altvoltage0|out|powerdown", "1"),
        ("voltage0|in|rf_bandwidth", "1000000"),
        ("voltage1|in|hardwaregain", "12"),
        ("voltage1|in|gain_control_mode", "manual"),
        ("voltage0|in|gain_control_mode", "slow_attack"),  # the other channel is left alone
    ):
        assert board.radio(name) == value, name


def test_change_of_rate_and_channel(board, monkeypatch):
    """The spectrum analyzer allows every change while it runs"""
    monkeypatch.setattr(settings, "OVERWRITE_RECEIVE_BUFFER_SIZE", None)
    rx = Stream(Mode.spectrum, board.address, sample_rate=100e3, bandwidth=100e3)
    rx.device.start()
    wait_until(lambda: rx.device.current_index > 0)
    assert board.radio("phy_rate") == "800000"  # decimation 8
    assert board.radio("voltage0|in|rf_bandwidth") == "200000"  # the least the AD9361 has
    rx.device.sample_rate = 50e6
    rx.device.bandwidth = 50e6
    rx.wait_for("SET_BANDWIDTH to 50")
    assert board.radio("phy_rate") == "50000000"
    rx.device.channel_index = 1
    rx.wait_for("SET_CHANNEL_INDEX to 1")
    rx.device.sample_rate = 100e6
    rx.wait_for("SET_SAMPLE_RATE to 100000000 failed")
    rx.native.receive_buffer.data[:] = 0
    wait_until(lambda: (rx.samples()[-100:] != 0).any())
    frequencies, _ = rx.device.spectrum
    assert len(frequencies) == settings.SPECTRUM_BUFFER_SIZE
    rx.stop()
    starts = [line.split()[2:] for line in board.starts()]
    assert "decim=8" in starts[0] and starts[0][0] == "cs16"
    assert starts[1][0] == starts[2][0] == starts[3][0] == "cs8"
    assert "channels=2" in starts[3] and "channels=2" not in starts[1]


def test_loss_keeps_the_time(board):
    rx = Stream(Mode.receive, board.address, sample_rate=2e6)
    rx.device.start()
    wait_until(lambda: rx.device.current_index > 100000)
    board.fault("GAP 3")
    rx.wait_for("Lost samples: 1080 in 1 gaps")
    wait_until(lambda: rx.device.current_index > 600000)
    rx.stop()
    samples = rx.samples()
    number = np.arange(len(samples))
    lost = (samples == 0).all(axis=1)
    assert lost.sum() == 1080
    assert (counter(samples[~lost]) == number[~lost] % 4096).all()


def test_urh_is_busy(board, monkeypatch):
    """URH does not take samples for a second: they wait in the other process"""
    convert = PlutoDirect.bytes_to_iq
    pauses = [1.0]

    def slow(data):
        if pauses:
            time.sleep(pauses.pop())
        return convert(data)

    monkeypatch.setattr(PlutoDirect, "bytes_to_iq", staticmethod(slow))
    rx = Stream(Mode.receive, board.address, sample_rate=8e6)
    rx.device.start()
    wait_until(lambda: rx.device.current_index > 12e6)
    rx.stop()
    samples = rx.samples()
    assert "lost" not in rx.messages
    assert (counter(samples) == np.arange(len(samples)) % 4096).all()


def test_recording_is_full(board, monkeypatch):
    monkeypatch.setattr(settings, "OVERWRITE_RECEIVE_BUFFER_SIZE", 10**6)
    rx = Stream(Mode.receive, board.address, sample_rate=10e6)
    rx.device.start()
    wait_until(lambda: not rx.native.is_receiving)
    assert rx.native.receive_process.exitcode == 0
    samples = rx.samples()
    assert 900000 < len(samples) <= 10**6
    assert (counter(samples) == np.arange(len(samples)) % 4096).all()


def test_failed_start(board):
    for address, settings_, text in (
        ("", {}, "enter the address"),
        ("127.0.0.1:1", {}, "127.0.0.1"),
        (board.address, {"sample_rate": 70e6}, "70 MSPS"),
        (board.address, {"mode": Mode.send, "gain": 20}, "TX gain"),
    ):
        stream = Stream(settings_.pop("mode", Mode.receive), address, **settings_)
        stream.device.start()
        wait_until(lambda: stream.read_messages() and stream.fatal)
        assert stream.fatal[0].startswith("failed to start: ") and text in stream.fatal[0]
        stream.device.stop("test")
    assert board.starts() == []


def test_board_ends_the_stream(board):
    rx = Stream(Mode.receive, board.address, sample_rate=1e6)
    rx.device.start()
    wait_until(lambda: rx.device.current_index > 0)
    board.fault("HANGUP")
    rx.wait_for("Receiving has ended: ")
    rx.device.frequency = 1e9  # without effect, but no fault
    rx.stop()

    tx = Stream(Mode.send, board.address, sample_rate=1e6)
    tx.device.samples_to_send = np.zeros(10**6, np.complex64)
    tx.device.start()
    wait_until(lambda: tx.device.current_index > 0)
    board.fault("HANGUP")
    wait_until(lambda: tx.read_messages() and tx.fatal)
    assert tx.fatal[0].startswith("failed to start or continue: ")
    assert not tx.device.sending_finished
    tx.stop()


def noise(samples):
    return np.random.default_rng(1).integers(-32768, 32768, (samples, 2), np.int16)


def played(board, samples):
    """What the board has played, without the zeros that fill up the last datagram"""
    data = np.fromfile(board.played, "<i2").reshape(-1, 2)
    assert len(data) >= samples and (data[samples:] == 0).all() and len(data) - samples < 360
    return data[:samples]


def end_of_tx(board):
    return dict(x.split("=") for x in board.log()[-1].split() if "=" in x)


@pytest.mark.parametrize("length, repeats", [(150000, 3), (10, 30000)])
def test_send(board, length, repeats):
    iq = noise(length)
    tx = Stream(Mode.send, board.address, freq=433.92e6, sample_rate=2e6, gain=-30)
    tx.device.samples_to_send = IQArray(iq)
    tx.device.num_sending_repeats = repeats
    tx.device.start()
    wait_until(lambda: tx.device.current_index > 0)
    begin = time.monotonic()
    wait_until(lambda: tx.device.sending_finished)
    assert time.monotonic() - begin > 0.8 * length * repeats / 2e6 - 0.1  # it has been played
    assert tx.device.current_iteration == repeats
    tx.stop()
    assert (played(board, length * repeats) == np.tile(iq, (repeats, 1))).all()
    assert "successfully started tx" in tx.messages and "underflow" not in tx.messages
    assert end_of_tx(board)["underflows"] == "0" and end_of_tx(board)["bursts"] == "1"
    assert board.radio("altvoltage1|out|frequency") == "433920000"
    assert board.radio("altvoltage1|out|powerdown") == "1"
    assert board.radio("voltage0|out|hardwaregain") == "-30"


def test_pause(board):
    iq = noise(400000)
    tx = Stream(Mode.send, board.address, sample_rate=2e6)
    tx.device.samples_to_send = IQArray(iq)
    tx.device.num_sending_repeats = 2
    tx.device.start()
    wait_until(lambda: tx.device.current_iteration == 1 and tx.device.current_index > 100000)
    tx.stop()
    position = 400000 + tx.device.current_index
    assert 500000 < position < 800000
    first = np.fromfile(board.played, "<i2").reshape(-1, 2)
    both = np.tile(iq, (2, 1))
    # the board went on a little after the last report
    assert 0 <= len(first) - position < 200000 and (first == both[: len(first)]).all()
    tx.device.start()
    wait_until(lambda: tx.device.sending_finished)
    tx.stop()
    assert (played(board, 800000 - position) == both[position:]).all()
    assert board.radio("voltage0|out|hardwaregain") == "-60"  # the default is not loud


def test_end_is_not_confirmed(board):
    tx = Stream(Mode.send, board.address, sample_rate=100e3)
    tx.device.samples_to_send = IQArray(noise(50000))
    tx.device.start()
    wait_until(lambda: tx.device.current_index > 0)
    board.fault("MUTE 1")
    wait_until(lambda: tx.device.sending_finished)
    tx.wait_for("has not confirmed the end")
    board.fault("MUTE 0")
    tx.stop()


def test_send_continuously(board):
    """Two messages with a pause between them are two bursts and no underflow"""
    tx = Stream(Mode.send, board.address, sample_rate=1e6)
    ring = RingBuffer(10**6, tx.device.data_type)
    tx.device.continuous_send_ring_buffer = ring
    tx.device.is_send_continuous = True
    tx.device.num_samples_to_send = 250000
    iq = noise(250000)
    tx.device.start()
    tx.wait_for("successfully started")
    ring.push(IQArray(iq[:1000]))  # less than starts the playback by itself
    wait_until(lambda: tx.device.current_index == 1000)
    time.sleep(0.2)
    ring.push(IQArray(iq[1000:]))
    wait_until(lambda: not tx.native.transmit_process.is_alive())  # it ends by itself
    tx.stop()
    data = np.fromfile(board.played, "<i2").reshape(-1, 2)
    assert (data[:1000] == iq[:1000]).all() and (data[1000:1080] == 0).all()
    assert (data[1080:250080] == iq[1000:]).all()
    assert end_of_tx(board)["bursts"] == "2" and end_of_tx(board)["underflows"] == "0"


def test_simulator(board):
    """EndlessSender sends a message now and then, without an end"""
    sender = EndlessSender(BackendHandler(), NAME)
    sender.device.ip = board.address
    sender.start()
    iq = noise(20000)
    for count in (1, 2):
        sender.push_data(IQArray(iq))
        wait_until(lambda: len(sender.ringbuffer) == 0)
        time.sleep(0.2)
    sender.stop()
    data = np.fromfile(board.played, "<i2").reshape(-1, 2)
    assert len(data) == 2 * 20160 and (data[20160:40160] == iq).all()
    assert end_of_tx(board)["bursts"] == "2" and end_of_tx(board)["underflows"] == "0"


def test_other_devices_are_unchanged():
    device = VirtualDevice(BackendHandler(), "test", Mode.receive, device_ip="1.2.3.4")
    assert type(device._VirtualDevice__dev).__name__ != "PlutoDirect"
