# SPDX-License-Identifier: BSD-2-Clause
"""The device class of URH.

URH starts a new process for every stream. It imports this module by name, so nothing here may
depend on register.py. device_receive() and device_send() run in that process, the rest in URH.
"""

import queue
import re
import signal
import threading
import time
from collections import OrderedDict, deque
from multiprocessing import Array

import numpy as np

from urh import settings
from urh.dev.native.Device import Device
from urh.util.Formatter import Formatter
from urh.util.Logger import logger

from .board import Board, IqnetError

BLOCK_SECONDS = 0.05
MIN_BLOCK = 1024  # samples, as all sizes below
MAX_RX_BLOCK = 65536
MAX_TX_BLOCK = 1 << 20
MAX_WAITING = (64 << 20) // (4 * MAX_RX_BLOCK)  # blocks: 64 MiB
MAX_ZEROS = 1 << 24  # for one loss
TIMEOUT_MS = 100  # how long a command, above all STOP, may have to wait
# A longer pause of URH ends the burst, so that it is not an underflow. The board waits for more
# data too, for 8 ms at its highest rate, and then plays what it has.
IDLE_SECONDS = 0.003
STALL_SECONDS = 1.0


def block_size(rate, limit):
    return int(min(max(rate * BLOCK_SECONDS, MIN_BLOCK), limit))


class _Link:
    """The board, and the connection to URH that brings commands and takes messages."""

    def __init__(self, connection, is_tx):
        self._connection = connection
        self._is_tx = is_tx
        self._warnings = deque()  # they come from any thread, the connection is for one
        self.board = None
        self.rate = 0.0

    def say(self, text):
        # URH takes a number after the last colon for a return code, e.g. the port in "host:port"
        if re.search(r":\s*[-+]?\d+\s*$", text):
            text += "."
        self._send(text)

    def _send(self, text):
        try:
            self._connection.send(text)
        except OSError:
            pass  # URH is gone, poll() will tell

    def warn(self, text):
        logger.warning(text)  # urh_cli does not show the messages
        self.say(text)

    def start(self, parameters):
        """Connect, apply all settings and start. Tells URH the reason if it fails."""
        try:
            self.board = Board(parameters["address"], self._is_tx, self._warnings.append)
            for tag, value in parameters.items():
                self._set(tag, value)
            self.board.start()
        except Exception as e:  # whatever it is: URH does not notice if this process ends
            self._flush_warnings()
            # URH shows the text from "failed to start" on as a fatal error
            self.say("failed to start: {}".format(e))
            self.close()
            return False
        self._flush_warnings()
        self.say("successfully started {} mode".format("tx" if self._is_tx else "rx"))
        return True

    def close(self, now=True):
        self.release(now)
        self._connection.close()

    def release(self, now=True):
        """Give the board back, and stay connected with URH."""
        board, self.board = self.board, None
        if board is not None:
            board.close(now)
        self._flush_warnings()

    def stop_requested(self):
        """Carry out the commands that have come; True after STOP or if URH is gone."""
        self._flush_warnings()
        try:
            while self._connection.poll():
                command = self._connection.recv()
                if command == Device.Command.STOP.name:
                    return True
                try:
                    self._set(*command)
                except (IqnetError, ValueError) as e:
                    self.warn("{} to {} failed: {}".format(*command, e))
        except (EOFError, OSError):
            return True
        return False

    def _set(self, tag, value):
        board, command = self.board, Device.Command
        if board is None:
            return
        setter = {
            command.SET_CHANNEL_INDEX.name: board.set_channel,
            command.SET_SAMPLE_RATE.name: board.set_rate,
            command.SET_BANDWIDTH.name: board.set_bandwidth,
            command.SET_FREQUENCY.name: board.set_frequency,
            command.SET_RF_GAIN.name: board.set_gain,
        }.get(tag)
        if setter is None:
            return  # URH sends all settings it has
        setter(value)
        if tag == command.SET_SAMPLE_RATE.name:
            self.rate = value
        self._send("{} to {}:0".format(tag, Formatter.big_value_with_suffix(value)))

    def _flush_warnings(self):
        while self._warnings:
            self.warn(self._warnings.popleft())


class _Pipe(threading.Thread):
    """Passes received samples on to URH.

    The pipe to URH holds 64 KiB, and URH may be busy with its windows for a long time. So the
    blocks wait here meanwhile, and the thread that reads from the network never does.
    """

    def __init__(self, connection):
        super().__init__(daemon=True)
        self._connection = connection
        self._waiting = queue.SimpleQueue()
        self._free = queue.SimpleQueue()
        self._blocks = 0

    def block(self):
        """An array for samples, or None if all are waiting for URH"""
        try:
            return self._free.get_nowait()
        except queue.Empty:
            pass
        if self._blocks < MAX_WAITING:
            self._blocks += 1
            return np.empty((MAX_RX_BLOCK, 2), np.int16)
        try:
            return self._free.get(timeout=TIMEOUT_MS / 1000)
        except queue.Empty:
            return None

    def put(self, block, samples):
        self._waiting.put((block, samples))

    def put_zeros(self, samples):
        self._waiting.put((None, samples))

    def reuse(self, block):
        self._free.put(block)

    def run(self):
        zeros = bytes(4 * MAX_RX_BLOCK)
        try:
            for block, samples in iter(self._waiting.get, None):
                if block is not None:
                    self._connection.send_bytes(memoryview(block).cast("B"), 0, 4 * samples)
                    self._free.put(block)
                    continue
                while samples > 0:
                    n = min(samples, MAX_RX_BLOCK)
                    self._connection.send_bytes(zeros, 0, 4 * n)
                    samples -= n
        except OSError:
            pass  # URH is gone

    def finish(self):
        self._waiting.put(None)
        self.join(1.0)


class _Losses:
    """Reports lost data, at most once per second"""

    def __init__(self, link):
        self._link = link
        self._gaps = self._samples = 0
        self._next = 0.0

    def add(self, samples):
        self._gaps += 1
        self._samples += samples

    def report(self, now=False):
        if self._gaps and (now or time.monotonic() >= self._next):
            self._link.warn(
                "Lost samples: {} in {} gaps, zeros replace them".format(
                    self._samples, self._gaps
                )
            )
            self._gaps = self._samples = 0
            self._next = time.monotonic() + 1.0


def _receive(link, pipe, limit):
    board, losses = link.board, _Losses(link)
    try:
        while not link.stop_requested():
            losses.report()
            block = pipe.block()
            if block is None:
                continue
            n, lost = board.read(block, block_size(link.rate, limit), TIMEOUT_MS)
            if n > 0:
                pipe.put(block, n)
            else:
                pipe.reuse(block)
            if lost != 0:
                zeros = min(lost or 0, MAX_ZEROS)  # the time scale of the recording stays right
                pipe.put_zeros(zeros)
                losses.add(zeros)
    finally:
        losses.report(now=True)


def _send_recording(link, cfg):
    """
    Progress is what the board has played, so "finished" means that it is, and a transmission
    that was paused goes on about where it was.
    :return: True if everything was sent, False if URH has stopped it
    """
    board = link.board
    total = min(cfg.total_samples, len(cfg.send_buffer)) // 2
    # positions count from the begin of the first repetition; None = repeat for ever
    end = cfg.sending_repeats * total if cfg.sending_repeats else None
    begin = cfg.current_sending_repeat.value * total + cfg.current_sent_index.value // 2
    if total == 0 or (end is not None and begin >= end):
        return True
    size = block_size(link.rate, MAX_TX_BLOCK)
    data = np.frombuffer(cfg.send_buffer, np.int16)[: 2 * total].reshape(-1, 2)
    if total < size:
        data = np.tile(data, (-(-size // total), 1))  # or a short one would take a call each time

    position, played = begin, begin
    moved = time.monotonic()
    while end is None or played < end:
        if link.stop_requested():
            return False
        if end is None or position < end:
            at = position % len(data)
            n = min(size, len(data) - at)
            if end is not None:
                n = min(n, end - position)
            position += board.write(data[at:], n, position + n == end, TIMEOUT_MS) or 0
            moved = time.monotonic()
        else:
            board.wait(10)
        now = begin + board.played()
        if now != played:
            played, moved = now, time.monotonic()
        elif time.monotonic() - moved > STALL_SECONDS:
            link.warn("The board has not confirmed the end of the transmission")
            break
        if end is None or played < end:
            cfg.current_sending_repeat.value = played // total
            cfg.current_sent_index.value = 2 * (played % total)
    cfg.current_sending_repeat.value = cfg.sending_repeats
    cfg.current_sent_index.value = 2 * total  # this is "finished" for URH
    return True


def _send_stream(link, cfg):
    """
    Send what URH puts into the ring buffer (continuous sending, simulator).
    :return: True if everything was sent, False if URH has stopped it
    """
    board, ring = link.board, cfg.continuous_send_ring_buffer
    size = block_size(link.rate, MAX_TX_BLOCK)
    samples, position = None, 0
    burst, last = False, 0.0
    while not cfg.sending_is_finished():
        if link.stop_requested():
            return False
        if samples is None:
            left = (cfg.total_samples - cfg.current_sent_index.value) // 2
            popped = ring.pop(min(size, left) if left > 0 else size)
            if len(popped):
                samples, position = np.ascontiguousarray(popped, np.int16), 0
                burst = True
        if samples is not None:
            n = board.write(samples[position:], len(samples) - position, False, TIMEOUT_MS) or 0
            position += n
            if n:
                cfg.progress_send_status(2 * n)
            if position == len(samples):
                samples, last = None, time.monotonic()
        elif not burst:
            board.wait(2)
        elif time.monotonic() - last < IDLE_SECONDS:
            time.sleep(0.001)
        elif board.write(None, 0, True, TIMEOUT_MS) is not None:
            burst = False
    while burst and not link.stop_requested():
        burst = board.write(None, 0, True, TIMEOUT_MS) is None
    return not burst


def _report_tx(link):
    stats = link.board.tx_stats()
    lost = stats.gaps + stats.late + stats.drops + stats.bad
    if stats.underflows or lost:
        link.warn("{} underflows and {} lost datagrams".format(stats.underflows, lost))


class PlutoDirect(Device):
    DATA_TYPE = np.int16
    JOIN_TIMEOUT = 3.0  # before URH kills the process; the board needs a moment to stop

    @classmethod
    def device_receive(cls, data_connection, ctrl_connection, dev_parameters):
        # Ctrl+C in a terminal goes to URH too, which then stops this process in good order
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        link = _Link(ctrl_connection, is_tx=False)
        if not link.start(dev_parameters):
            return
        pipe = _Pipe(data_connection)
        pipe.start()
        try:
            _receive(link, pipe, dev_parameters["block"])
        except IqnetError as e:
            link.warn("Receiving has ended: {}".format(e))
            link.release()
            while not link.stop_requested():  # URH does not notice if this process ends
                time.sleep(TIMEOUT_MS / 1000)
        finally:
            link.close()
            pipe.finish()

    @classmethod
    def device_send(cls, ctrl_connection, send_config, dev_parameters):
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        link = _Link(ctrl_connection, is_tx=True)
        if not link.start(dev_parameters):
            return
        complete = False
        try:
            send = _send_stream if send_config.continuous else _send_recording
            complete = send(link, send_config)
            _report_tx(link)
        except IqnetError as e:
            # the words make it a fatal error, without which urh_cli would wait for ever
            link.say("failed to start or continue: {}".format(e))
        finally:
            link.close(now=not complete)

    # ---- in the process of URH ----

    @property
    def device_parameters(self):
        # The channel comes first, as the gain is per channel, and the bandwidth after the rate.
        command = self.Command
        # The analyzer takes a block only if it is shorter than its buffer. One block that fills
        # it gives a spectrum without a step in the signal.
        limit = settings.SPECTRUM_BUFFER_SIZE - 1 if self.is_in_spectrum_mode else MAX_RX_BLOCK
        return OrderedDict(
            [
                # device_serial is the option --device-identifier of urh_cli
                ("address", self.device_serial or self.device_ip or ""),
                ("block", min(limit, MAX_RX_BLOCK)),
                (command.SET_CHANNEL_INDEX.name, max(0, self.channel_index)),
                (command.SET_SAMPLE_RATE.name, self.sample_rate),
                (command.SET_BANDWIDTH.name, self.bandwidth),
                (command.SET_FREQUENCY.name, self.frequency),
                (command.SET_RF_GAIN.name, self.gain),
            ]
        )

    def stop_rx_mode(self, msg):
        # If the recording is full, the thread that empties the pipe is the one that comes here.
        # It has to go on reading, or the other process could not end.
        if threading.current_thread() is getattr(self, "read_recv_buffer_thread", None):
            try:
                self.parent_ctrl_conn.send(self.Command.STOP.name)
                end = time.monotonic() + self.JOIN_TIMEOUT
                while self.receive_process.is_alive() and time.monotonic() < end:
                    if self.parent_data_conn.poll(0.01):
                        self.parent_data_conn.recv_bytes()
            except (EOFError, OSError):
                pass
        super().stop_rx_mode(msg)

    @staticmethod
    def bytes_to_iq(buffer):
        return np.frombuffer(buffer, np.int16).reshape(-1, 2)

    @staticmethod
    def iq_to_bytes(samples):
        buffer = Array("h", 2 * len(samples), lock=False)  # shared with the other process
        if len(samples):
            np.frombuffer(buffer, np.int16)[:] = samples.reshape(-1)
        return buffer
