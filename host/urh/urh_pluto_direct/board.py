# SPDX-License-Identifier: BSD-2-Clause
"""The board as URH needs it: one direction, one channel. Used only in the process that streams."""

import ctypes

from . import iqnet
from .iqnet import IqnetError

# bytes of 16 samples
_WIRE_BYTES = {
    iqnet.WIRE_CS16: 64,
    iqnet.WIRE_CS12: 48,
    iqnet.WIRE_CS8: 32,
    iqnet.WIRE_AD8: 33,
    iqnet.WIRE_AD6: 25,
}
_FULL_GAIN = 89  # iqnet counts the TX gain up from the largest attenuation, URH down from 0 dB


class Board:
    """Not for several threads at once.

    Samples are int16 pairs with the full scale 32767, the gain of TX is 0 dB at full power.
    """

    def __init__(self, address, is_tx, log):
        """
        :param address: "host" or "host:port", the port of the control service
        :param log: called with every warning of the library, from any thread
        """
        host, _, port = address.partition(":")
        if not host:
            raise ValueError("enter the address of the board")
        if port and not port.isdigit():
            raise ValueError("invalid address " + address)
        self._dir = iqnet.TX if is_tx else iqnet.RX
        self._channel = 0
        self._gain = None
        self._running = False
        iqnet.set_log(iqnet.LOG_WARNING, lambda level, text: log(text))
        # any port: two dialogs must not fight for one
        self._device = iqnet.Device(
            host=host.encode(), ctrl_port=int(port or 0), flags=iqnet.OPEN_RX_ANY_PORT
        )

    def close(self, now=True):
        """
        :param now: False = first let the board play the burst that has been written
        """
        try:
            self._stop(now)
        except IqnetError:
            pass  # closing stops it as well
        finally:
            self._device.close()
            # a thread of the library must not call into an interpreter that is shutting down
            iqnet.set_log(iqnet.LOG_WARNING)

    # ---- radio ----

    def set_channel(self, index):
        def change():
            self._channel = index
            if self._dir == iqnet.RX:
                self._device.call("set_agc", index, iqnet.AGC_OFF)
            if self._gain is not None:
                self.set_gain(self._gain)

        self._between_streams(change)

    def set_rate(self, rate):
        """RX starts again, as the decimation and the wire format are chosen at the start."""
        self._between_streams(lambda: self._device.call("set_rate_auto", self._dir, rate))

    def set_bandwidth(self, hz):
        self._device.call("set_bandwidth", self._dir, hz)

    def set_frequency(self, hz):
        self._device.call("set_frequency", self._dir, hz)

    def set_gain(self, db):
        self._gain = db
        if self._dir == iqnet.TX:
            if db > 0:  # not limited to 0 dB: full power is not what a mistake should give
                raise ValueError("the TX gain is 0 dB at full power and negative below it")
            db += _FULL_GAIN
        self._device.call("set_gain", self._dir, self._channel, max(0, db))

    # ---- stream ----

    def start(self):
        self._device.start(
            self._dir,
            format=iqnet.FORMAT_CS16,
            wire=iqnet.WIRE_AUTO,
            channels=1 << self._channel,
            flags=iqnet.STREAM_CS16_FULL,
        )
        self._running = True
        if self._dir == iqnet.TX:
            self._wire_bytes = _WIRE_BYTES[self.tx_stats().wire]

    def _stop(self, now):
        if self._running:
            self._running = False
            self._device.stop(self._dir, iqnet.TX_STOP_NOW if now else 0)

    def _between_streams(self, change):
        running = self._running and self._dir == iqnet.RX
        if running:
            self._stop(True)
        try:
            change()
        finally:
            if running:
                self.start()

    def read(self, samples, count, timeout_ms):
        """
        :param samples: int16 array, gets count samples or what there is after the timeout
        :return: samples read, samples lost before the next ones (0 = none, None = unknown)
        """
        pointer = ctypes.c_void_p(samples.ctypes.data)
        n = self._device.rx_read(ctypes.byref(pointer), count, count, timeout_ms)
        if n == iqnet.ERR_OVERFLOW:
            return 0, self._device.rx_stats().last_gap or None
        if n == iqnet.ERR_TIMEOUT:
            return 0, 0
        return self._device.check(n), 0

    def write(self, samples, count, end_burst, timeout_ms):
        """
        :param samples: int16 array; may be None to end the burst with count = 0
        :return: samples taken; None = nothing, not even the end of the burst
        """
        pointer = ctypes.c_void_p(None if samples is None else samples.ctypes.data)
        flags = iqnet.TX_END_BURST if end_burst else 0
        n = self._device.tx_write(ctypes.byref(pointer), count, flags, timeout_ms)
        return None if n == iqnet.ERR_TIMEOUT else self._device.check(n)

    def wait(self, timeout_ms):
        """Let the library take the reports of the board while nothing is written."""
        n = self._device.tx_wait_event(timeout_ms)
        if n == iqnet.ERR_STREAM:
            self._device.check(n)

    def tx_stats(self):
        return self._device.tx_stats()

    def played(self):
        """Samples since the start that the board has played; the last datagram is padded."""
        return self.tx_stats().consumed * 16 // self._wire_bytes
